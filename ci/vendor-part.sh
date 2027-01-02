#!/usr/bin/env bash
# Run build_vendor.sh through op13 prepare + vendor_kbuild.py, then compile one weighted shard into ccache.
set -euo pipefail
shard=${1:?vendor-part: shard index required}
total=${2:?vendor-part: total shard count required}
cd /k/port
cp "$GITHUB_WORKSPACE/ci/fast_vendor_fix.py" scripts/
grep -Fxq oplus_chg_v2 device/op13/mods-drop.txt || echo oplus_chg_v2 >> device/op13/mods-drop.txt
sed -i 's|#define WLAN_INI_FILE              "wlan/WCNSS_qcom_cfg.ini"|#define WLAN_INI_FILE              "wlan/qca_cld/" PREFIX "WCNSS_qcom_cfg.ini"|' \
  src/mods8850/vendor/qcom/opensource/wlan/qcacld-3.0/core/hdd/inc/wlan_hdd_misc.h
! grep -Fq '"wlan/WCNSS_qcom_cfg.ini"' src/mods8850/vendor/qcom/opensource/wlan/qcacld-3.0/core/hdd/inc/wlan_hdd_misc.h
python3 - <<'PY'
from pathlib import Path

src = Path('scripts/build_vendor.sh').read_text(encoding='utf-8')
src = src.replace('scripts/vendor_fix618.py', 'scripts/fast_vendor_fix.py')
anchor = 'python3 -I "$ROOT/scripts/vendor_kbuild.py" "$P/modules.json" "$T" "$WANT" "$HAVE:$OUTM" "$P/plan.txt"\n'
assert anchor in src, 'vendor_kbuild anchor not found in build_vendor.sh'
hook = (
    '\tpython3 "$GITHUB_WORKSPACE/ci/vendor_part.py" --plan "$P/plan.txt" --tree "$T" '
    '--pass-dir "$P" --work "$W" --common "$C" --soc "$S" --out-gki "$O" --conf "$CONF" '
    '--shard "$VENDOR_SHARD" --total "$VENDOR_SHARDS" --jobs "$J" --jobserver "$JOBSERVER"\n'
    '\tccache --show-stats | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"\n'
    '\texit 0\n'
)
Path('scripts/build_vendor_seed.sh').write_text(src.replace(anchor, anchor + hook, 1), encoding='utf-8')
PY
ccache -z
VENDOR_SHARD="$shard" VENDOR_SHARDS="$total" JOBS="$(nproc)" bash scripts/build_vendor_seed.sh
