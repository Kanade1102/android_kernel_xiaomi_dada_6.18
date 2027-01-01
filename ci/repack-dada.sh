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
# The kit also contains stripped GKI copies. Stage only unique OOT modules.
python3 - <<'PY'
from pathlib import Path
from shutil import copy2

port = Path('sources/port')
out = port / 'out'
stage = Path('out-oot-repack')
seen = {p.name.replace('-', '_'): p for p in (out / 'gki').rglob('*.ko')}
for root in [out / 'dada-oplus', out / 'dada', *sorted(out.glob('*mods')), port / 'src/soc']:
    for ko in sorted(root.rglob('*.ko')):
        # The packer already excludes the CoreSight core.
        if ko.name.startswith('coresight'):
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
python3 haotian/pack-images-dada.py \
  --kernel "$IMAGE" --out-gki sources/port/out/gki --oot-dir out-oot-repack \
  --staging out-images/staging --stock-boot "$STOCK_BOOT" \
  --stock-vendor-boot "$STOCK_VB" --out-dir out-images/packed --verify
cd out-images/packed
for part in boot vendor_boot system_dlkm vendor_dlkm; do test -s "$part.img"; done
sha256sum -c SHA256SUMS
