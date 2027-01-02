#!/usr/bin/env bash
# Stage OOT modules, fetch stock dada images, and repack boot/vendor_boot/system_dlkm/vendor_dlkm.
set -euo pipefail
IMAGE=sources/port/out/gki/arch/arm64/boot/Image
test -s "$IMAGE"
test -s sources/port/out/gki/.config.gki-defconfig-base
for mod in hwid xiaomi_touch mca_common mca_smart_charge; do test -s "sources/port/out/dada/$mod.ko"; done
for mod in oplus_hans horae_shell_temp oplus_healthinfo oplus_binder_ux; do test -s "sources/port/out/dada-oplus/$mod.ko"; done
test -s sources/port/out/tpmods/msm_kgsl.ko
mkdir -p out-oot-repack/symvers stock-dada out-images/packed
# Remove stale .ko files left in out/gki from prefix-restored incremental caches when =m -> =n.
python3 - <<'PY'
from pathlib import Path
gki = Path('sources/port/out/gki')
staging = Path('sources/port/out/gki-staging')
keep = {p.name for p in staging.rglob('*.ko')}
assert keep, 'out/gki-staging has no .ko files'
removed = 0
for ko in gki.rglob('*.ko'):
    if ko.name not in keep:
        print(f'Removing stale GKI module not in gki-staging: {ko}')
        ko.unlink()
        removed += 1
print(f'Stale GKI .ko cleanup: kept={len(keep)} removed={removed}')
PY
# The kit also contains stripped GKI copies. Stage only unique OOT modules.
python3 - <<'PY'
from pathlib import Path
from shutil import copy2

port = Path('sources/port')
out = port / 'out'
stage = Path('out-oot-repack')
seen = {p.name.replace('-', '_'): p for p in (out / 'gki').rglob('*.ko')}
for root in [out / 'dada-hw', out / 'dada-oplus', out / 'dada', *sorted(out.glob('*mods')), port / 'src/soc']:
    for ko in sorted(root.rglob('*.ko')):
        # Exclude CoreSight core, QCOM reference touch-drivers (qts/st_fts/focaltech_fts/goodix_ts;
        # dada synaptics_tcm2 embeds qts_core), and unused sia91xx (dada uses cs35l43_dlkm; sia91xx
        # duplicated 16 sipa_* symbols and blocked oplus_audio_sipa + machine_dlkm -> no soundcards).
        if ko.name.startswith('coresight') or ko.name in (
            'qts.ko', 'st_fts.ko', 'focaltech_fts.ko', 'goodix_ts.ko',
            'sia91xx_dlkm.ko', 'sia91xx_tuning_dlkm.ko',
        ):
            continue
        norm_name = ko.name.replace('-', '_')
        if norm_name in seen:
            print(f'Skipping {ko}; using {seen[norm_name]}')
            continue
        copy2(ko, stage / ko.name)
        seen[norm_name] = ko
PY
find sources -type f -name Module.symvers -exec cp --parents -t out-oot-repack/symvers/ {} +

curl -fSL --retry 3 -o stock-dada.tar.gz \
  "https://github.com/${GITHUB_REPOSITORY}/releases/download/stock-dada/stock-dada.tar.gz"
tar -xzf stock-dada.tar.gz -C stock-dada
find stock-dada -mindepth 2 -type f \( -name '*.img' -o -name '*.load' -o -name 'modules.blocklist' \) \
  -exec mv -n -t stock-dada/ {} +
stock_image() {
  local img
  for img in "stock-dada/${1}_a.img" "stock-dada/${1}.img"; do
    if [[ -s "$img" ]]; then echo "$img"; return 0; fi
  done
  echo "::error::Missing stock $1 image" >&2
  return 1
}
STOCK_VB=$(stock_image vendor_boot)
STOCK_SD=$(stock_image system_dlkm)
STOCK_VD=$(stock_image vendor_dlkm)
# The stock release omits boot. Recreate the dada v4 header and AVB properties.
STOCK_BOOT=stock-dada/boot_a.img
mkbootimg --header_version 4 --kernel "$IMAGE" -o "$STOCK_BOOT"
avbtool add_hash_footer --image "$STOCK_BOOT" --partition_name boot --partition_size 100663296 \
  --prop com.android.build.boot.os_version:15 \
  --prop com.android.build.boot.fingerprint:Xiaomi/dada_eea/dada:15/AQ3A.250226.002/OS4.0.4.1.XOCEU:user/release-keys \
  --prop com.android.build.boot.security_patch:2026-10-01

if [[ ! -s stock-dada/vendor_boot.modules.load ]]; then
  unpack_bootimg --boot_img "$STOCK_VB" --out stock-dada/vb >/dev/null
  lz4 -dc stock-dada/vb/vendor_ramdisk00 > stock-dada/ramdisk.cpio
  cpio -i --to-stdout lib/modules/modules.load < stock-dada/ramdisk.cpio > stock-dada/vendor_boot.modules.load
fi
if [[ ! -s stock-dada/system_dlkm.modules.load ]]; then
  fsck.erofs --extract=stock-dada/sd "$STOCK_SD"
  cp "$(find stock-dada/sd -name modules.load -print -quit)" stock-dada/system_dlkm.modules.load
fi
if [[ ! -s stock-dada/vendor_dlkm.modules.load ]]; then
  fsck.erofs --extract=stock-dada/vd "$STOCK_VD"
  cp stock-dada/vd/lib/modules/modules.load stock-dada/vendor_dlkm.modules.load
  if [[ -f stock-dada/vd/lib/modules/modules.blocklist ]]; then
    cp stock-dada/vd/lib/modules/modules.blocklist stock-dada/
  fi
fi
for part in vendor_boot system_dlkm vendor_dlkm; do test -s "stock-dada/$part.modules.load"; done
python3 haotian/gen-modules-load-dada.py \
  --out sources/port/out/gki --oot-dir out-oot-repack --src sources/port/src/common \
  --golden stock-dada --stock-dir stock-dada --staging out-images/staging
python3 -I sources/port/ref_8550/kernel-6.18/k618_stage_crc.py \
  sources/port/out/gki/Module.symvers \
  out-images/staging/vendor_ramdisk/lib/modules \
  out-images/staging/system_dlkm/lib/modules \
  out-images/staging/vendor_dlkm/lib/modules
python3 - <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, 'sources/port/ref_8550/kernel-6.18')
import k618_stage_crc as crc

seen = {}
dups = []
for part in ('vendor_ramdisk', 'system_dlkm', 'vendor_dlkm'):
    mdir = Path('out-images/staging') / part / 'lib/modules'
    mload = mdir / 'modules.load'
    loaded = [mdir / l.strip() for l in mload.read_text().splitlines() if l.strip()] if mload.is_file() else sorted(mdir.glob('*.ko'))
    for ko in loaded:
        if not ko.is_file():
            continue
        b = ko.read_bytes()
        smap, secs = crc.sections(b)
        for sym in crc.exports(b, smap, secs):
            prev = seen.get(sym)
            if prev and prev[0] != ko.name:
                dups.append((sym, prev, (ko.name, part)))
            else:
                seen[sym] = (ko.name, part)
if dups:
    boot_dups = [d for d in dups if d[1][1] != 'vendor_dlkm' or d[2][1] != 'vendor_dlkm']
    for sym, a, b in dups[:40]:
        tag = 'DUPLICATE EXPORT' if (a[1] != 'vendor_dlkm' or b[1] != 'vendor_dlkm') else 'WARN vendor_dlkm duplicate'
        print(f'{tag}: {sym}: {a[0]} ({a[1]}) vs {b[0]} ({b[1]})', file=sys.stderr)
    if boot_dups:
        raise SystemExit(f'Refusing to pack images: {len(boot_dups)} duplicate exports in boot/system_dlkm')
print(f'Duplicate-export gate: PASS ({len(seen)} unique exported symbols; vendor_dlkm warnings={len(dups)})')
PY
python3 haotian/pack-images-dada.py \
  --kernel "$IMAGE" --out-gki sources/port/out/gki --oot-dir out-oot-repack \
  --staging out-images/staging --stock-boot "$STOCK_BOOT" \
  --stock-vendor-boot "$STOCK_VB" --out-dir out-images/packed --verify
cd out-images/packed
for part in boot vendor_boot system_dlkm vendor_dlkm; do test -s "$part.img"; done
sha256sum -c SHA256SUMS
