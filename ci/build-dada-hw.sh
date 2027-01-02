#!/usr/bin/env bash
# Fast cached build of Xiaomi dada hardware driver overrides against matched GKI/SoC/vendor ABI:
#   1. qca_cld3_peach_v2.ko (fixed WLAN_INI_FILE path for dada peach_v2)
#   2. msm_drm.ko (xiaomi-dada display-drivers with mi_disp: brightness, ESD, /dev/mi_display/disp_feature)
#   3. machine_dlkm.ko (xiaomi-dada audio-kernel/asoc for cs35l43 speakers)
#   4. camera.ko (xiaomi-dada camera-kernel with qcom,csiphy-v2.3.0-o3 + cam_smmu fix)
set -euo pipefail
cd /k/port
export CCACHE_BASEDIR=/k CCACHE_NOHASHDIR=1
source scripts/env.sh

OUTD="$ROOT/out/dada-hw"
WORK="$ROOT/out/dada-hw-work"
DADA_OOT="/k/audio/qcom/opensource"
TP="$ROOT/src/mods8850/vendor/qcom/opensource"
TPCONF="$ROOT/out/tp-autoconf.h"
[ -f "$TPCONF" ] || soc_autoconf "$TPCONF" techpacks

rm -rf "$WORK"
mkdir -p "$OUTD" "$WORK"

# Collect all existing Module.symvers from SoC + techpacks + vendor + dada.
SYMS="$S/Module.symvers"
for s in $(find "$ROOT/out/vendor-symvers" "$ROOT/out/tp-log" /k/power/drivers /k/mi /k/xiaomi -name '*symvers' -type f 2>/dev/null | sort); do
  case "$s" in
    *display.symvers|*tp-display/*|*qcacld*|*camera*|*machine*) continue ;;
  esac
  SYMS="$SYMS $s"
done

# Helper: apply 6.18 mechanical fixes to a copied source dir.
fix618_tree() {
  local dir=$1
  python3 -I "$REF/k618_fix618.py" "$dir" | grep -v 'k618_fix618: 0 files changed' || true
  python3 -I "$ROOT/scripts/vendor_fix618.py" "$dir" || true
}

# 1. Rebuild qca_cld3_peach_v2.ko via build_vendor.sh's own op13 pipeline (skip if prefix-cached).
echo "=== [dada-hw] 1/4: qca_cld3_peach_v2 (fixed WLAN_INI_FILE) ==="
if [ -s "$OUTD/qca_cld3_peach_v2.ko" ] && strings "$OUTD/qca_cld3_peach_v2.ko" | grep -Fq 'wlan/qca_cld/peach_v2/WCNSS_qcom_cfg.ini'; then
  echo "  CACHED: qca_cld3_peach_v2.ko (already verified wlan/qca_cld/peach_v2/WCNSS_qcom_cfg.ini)"
else
for wh in \
  "$ROOT/src/mods8750/vendor/qcom/opensource/wlan/qcacld-3.0/core/hdd/inc/wlan_hdd_misc.h" \
  "$ROOT/src/mods8850/vendor/qcom/opensource/wlan/qcacld-3.0/core/hdd/inc/wlan_hdd_misc.h"; do
  sed -i 's|#define WLAN_INI_FILE              "wlan/WCNSS_qcom_cfg.ini"|#define WLAN_INI_FILE              "wlan/qca_cld/" PREFIX "WCNSS_qcom_cfg.ini"|' "$wh"
  ! grep -Fq '"wlan/WCNSS_qcom_cfg.ini"' "$wh"
done
python3 - <<'PY'
from pathlib import Path

src = Path('scripts/build_vendor.sh').read_text(encoding='utf-8')
# Use isolated output/work dirs so we do not clobber cached out/vendormods.
src = src.replace('OUTM=$ROOT/out/vendormods', 'OUTM=$ROOT/out/dada-hw-wlan-out')
src = src.replace('W=$ROOT/out/vendor', 'W=$ROOT/out/dada-hw-wlan-work')
src = src.replace('LOG=$ROOT/out/vendor-log', 'LOG=$ROOT/out/dada-hw-wlan-log')
# Seed SYMS from cached out/vendor-symvers so qca_cld3_peach_v2 links against cnss2/ipam/cnss_prealloc/cnss_nl.
old_syms64 = 'SYMS="$S/Module.symvers $(ls "$ROOT"/out/tp-log/*.symvers "$ROOT"/out/oplus/*/Module.symvers "$ROOT"/out/extra/*/Module.symvers 2>/dev/null | tr \'\\n\' \' \')"'
new_syms64 = 'SYMS="$S/Module.symvers $(ls "$ROOT"/out/tp-log/*.symvers "$ROOT"/out/oplus/*/Module.symvers "$ROOT"/out/extra/*/Module.symvers 2>/dev/null | tr \'\\n\' \' \') $(find "$ROOT/out/vendor-symvers" -name Module.symvers 2>/dev/null | grep -v qcacld | tr \'\\n\' \' \')"'
assert old_syms64 in src, 'SYMS line 64 anchor not found in build_vendor.sh'
src = src.replace(old_syms64, new_syms64, 1)
# Restrict wanted list to qca_cld3_peach_v2 only and treat cached vendormods as already built.
anchor = 'build "$P1" "$ST/first_stage.load:$ST/vendor_dlkm.load:$ST/system_dlkm.load" \\'
assert anchor in src, 'build pass 1 anchor not found in build_vendor.sh'
hook = (
    'printf "qca_cld3_peach_v2.ko\\n" > "$W/wlan-only.load"\n'
    'cp -n "$ROOT"/out/vendormods/*.ko "$HAVE/" 2>/dev/null || true\n'
    'rm -f "$HAVE/qca_cld3_peach_v2.ko"\n'
    'build "$P1" "$W/wlan-only.load"\n'
    'exit 0\n'
    '# ' + anchor
)
src = src.replace(anchor, hook, 1)
Path('scripts/build_wlan_only.sh').write_text(src, encoding='utf-8')
PY
JOBS="$J" bash scripts/build_wlan_only.sh
test -s "$ROOT/out/dada-hw-wlan-out/qca_cld3_peach_v2.ko"
cp -f "$ROOT/out/dada-hw-wlan-out/qca_cld3_peach_v2.ko" "$OUTD/"
strings "$OUTD/qca_cld3_peach_v2.ko" | grep -Fq 'wlan/qca_cld/peach_v2/WCNSS_qcom_cfg.ini'
echo "  OK: qca_cld3_peach_v2.ko (verified wlan/qca_cld/peach_v2/WCNSS_qcom_cfg.ini)"
fi

MMINC="$TP/synx-kernel/msm/synx $TP/synx-kernel/include $TP/synx-kernel/include/uapi \
       $TP/synx-kernel/include/uapi/synx/media $TP/mm-drivers/hw_fence/include \
       $TP/mm-drivers/hfi_core/inc $TP/mm-drivers/msm_ext_display/include \
       $TP/mm-drivers/sync_fence/include $TP/securemsm-kernel/hdcp \
       $TP/securemsm-kernel $TP/securemsm-kernel/include $TP/securemsm-kernel/include/linux \
       $TP/dsp-kernel/include"
EI=; for i in $MMINC; do EI="$EI -I$i"; done

# 2. Xiaomi dada display-drivers (msm_drm.ko with mi_disp: brightness, ESD, /dev/mi_display/disp_feature).
echo "=== [dada-hw] 2/4: xiaomi-dada display-drivers (msm_drm.ko) ==="
if [ -s "$OUTD/msm_drm.ko" ]; then
  echo "  CACHED: msm_drm.ko"
else
D_WORK="$WORK/disp"
mkdir -p "$D_WORK"
cp -a "$DADA_OOT/display-drivers" "$D_WORK/display-drivers"
for r in "$TP"/*; do
  [ "$(basename "$r")" = display-drivers ] || ln -sfn "$r" "$D_WORK/$(basename "$r")"
done
fix618_tree "$D_WORK/display-drivers"
# Linux 6.18 drm_bridge_funcs.attach takes (bridge, encoder, flags),
# drm_dp_add_payload_part2 takes (mgr, payload) without state,
# and drm_connector_helper_funcs.mode_valid takes const struct drm_display_mode *.
python3 - \
  "$D_WORK/display-drivers/msm/dp/dp_drm.c" \
  "$D_WORK/display-drivers/msm/dp/dp_mst_drm.c" \
  "$D_WORK/display-drivers/msm/sde/sde_connector.c" \
  "$D_WORK/display-drivers" <<'PY'
import re, sys
from pathlib import Path

p = Path(sys.argv[1])
t = p.read_text()
t2 = re.sub(
    r'(dp_bridge_attach\(\s*struct drm_bridge \*\w+,\s*)(enum drm_bridge_attach_flags)',
    r'\1struct drm_encoder *encoder, \2',
    t,
)
assert t2 != t, 'dp_bridge_attach not matched'
p.write_text(t2)

p2 = Path(sys.argv[2])
m = p2.read_text()
m2 = re.sub(
    r'(dp_mst_bridge_attach\(\s*struct drm_bridge \*\w+,\s*)(enum drm_bridge_attach_flags)',
    r'\1struct drm_encoder *encoder, \2',
    m,
)
assert m2 != m, 'dp_mst_bridge_attach not matched'
wrapper = (
    'static int dp_mst_add_payload_part2(struct drm_dp_mst_topology_mgr *mgr,\n'
    '\t\tstruct drm_atomic_state *state,\n'
    '\t\tstruct drm_dp_mst_atomic_payload *payload)\n'
    '{\n'
    '\treturn drm_dp_add_payload_part2(mgr, payload);\n'
    '}\n\n'
)
anchor = 'static const struct dp_drm_mst_fw_helper_ops drm_dp_mst_fw_helper_ops = {'
assert anchor in m2, 'drm_dp_mst_fw_helper_ops anchor not found'
m2 = m2.replace(anchor, wrapper + anchor, 1)
m2 = m2.replace('= drm_dp_add_payload_part2,', '= dp_mst_add_payload_part2,')
p2.write_text(m2)

p3 = Path(sys.argv[3])
c = p3.read_text()
c = c.replace('DRM_PANEL_EVENT_HBM_ON', 'DRM_PANEL_EVENT_HBM_STATE')
c = c.replace('DRM_PANEL_EVENT_HBM_OFF', 'DRM_PANEL_EVENT_HBM_STATE')
c2 = re.sub(
    r'(sde_connector_mode_valid\(\s*struct drm_connector \*connector,\s*)struct drm_display_mode \*mode\)',
    r'\1const struct drm_display_mode *mode)',
    c,
)
assert c2 != c, 'sde_connector_mode_valid not matched'
c2 = c2.replace(
    'c_conn->ops.mode_valid(connector, mode, c_conn->display,',
    'c_conn->ops.mode_valid(connector, (struct drm_display_mode *)mode, c_conn->display,',
)
p3.write_text(c2)

# Linux 6.18 of_property_for_each_u32 takes 3 args (np, propname, u) instead of 5,
# and struct drm_device removed struct_mutex (drm_gem/msm_gem free is lockless).
for cf in Path(sys.argv[4]).rglob('*.c'):
    txt = cf.read_text(errors='ignore')
    ntxt = txt
    if 'of_property_for_each_u32(' in ntxt:
        ntxt = re.sub(
            r'of_property_for_each_u32\(\s*([^,]+),\s*("(?:[^"\\]|\\.)*"|[^,]+),\s*[^,]+,\s*[^,]+,\s*([^)]+)\)',
            r'of_property_for_each_u32(\1, \2, \3)',
            ntxt,
        )
    if 'struct_mutex' in ntxt:
        ntxt = re.sub(r'[ \t]*mutex_(?:un)?lock\(&[^\n;]*->struct_mutex\);\n?', '', ntxt)
    if ntxt != txt:
        cf.write_text(ntxt)
PY
if "${KMAKE[@]}" -k -j"$J" M="$D_WORK/display-drivers" modules \
  KERNEL_SRC="$C" KERNEL_ROOT="$C" CONFIG_ARCH_SUN=y \
  DISPLAY_ROOT="$D_WORK/display-drivers" CONFIG_DRM_MSM=m MODNAME=msm_drm \
  KBUILD_EXTRA_SYMBOLS="$SYMS" \
  NOSTDINC_FLAGS="-nostdinc -I$S/include -I$S/include/uapi$EI" \
  KCFLAGS="-Wno-error -include $TPCONF" > "$WORK/display.log" 2>&1; then
  find "$D_WORK/display-drivers" -name '*.ko' -exec cp -f {} "$OUTD/" \;
  echo "  OK: xiaomi-dada display-drivers ($(find "$D_WORK/display-drivers" -name '*.ko' | wc -l) .ko)"
else
  echo "::warning::xiaomi-dada display-drivers failed (showing first 35 errors):"
  grep -E ': (fatal )?error: |^ERROR: modpost' "$WORK/display.log" | head -35 || tail -35 "$WORK/display.log"
fi
fi

# 3. Xiaomi dada audio-kernel/asoc (machine_dlkm.ko for cs35l43 speakers).
echo "=== [dada-hw] 3/4: xiaomi-dada audio-kernel/asoc (machine_dlkm.ko) ==="
if [ -s "$OUTD/machine_dlkm.ko" ]; then
  echo "  CACHED: machine_dlkm.ko"
else
A_WORK="$WORK/audio"
cp -a "$DADA_OOT/audio-kernel" "$A_WORK"
sed -i '/COMP_CODEC("cs40l26-codec.1.auto", "cs40l26-pcm"),/d' "$A_WORK/asoc/msm_dailink.h"
sed -i 's/asoc_rtd_to_codec(/snd_soc_rtd_to_codec(/g' "$A_WORK/asoc/sun.c"
python3 - "$A_WORK/asoc/sun.c" <<'PY'
from pathlib import Path
import sys
src = Path(sys.argv[1])
text = src.read_text()
anchor = '''\t\t\t\tindex = of_property_match_string(cdev->of_node,
\t\t\t\t\t\t"asoc-codec-names",'''
block = '''\t\t\t\tif (dai_link[i].codecs[j].dai_name) {
\t\t\t\t\tconst char *dai = dai_link[i].codecs[j].dai_name;
\t\t\t\t\tconst char *path = NULL;
\t\t\t\t\tif (!strcmp(dai, "cs35l43-rx-0040"))
\t\t\t\t\t\tpath = "/soc/qcom,qupv3_i2c_geni_se@9c0000/i2c@980000/cs35l43@40";
\t\t\t\t\telse if (!strcmp(dai, "cs35l43-rx-0042"))
\t\t\t\t\t\tpath = "/soc/qcom,qupv3_i2c_geni_se@9c0000/i2c@980000/cs35l43@42";
\t\t\t\t\tif (path) {
\t\t\t\t\t\tnp = of_find_node_by_path(path);
\t\t\t\t\t\tif (!np || !of_device_is_available(np) ||
\t\t\t\t\t\t    !of_device_is_compatible(np, "cirrus,cs35l43")) {
\t\t\t\t\t\t\tdev_err(cdev, "Invalid speaker node: %s\\n", path);
\t\t\t\t\t\t\tof_node_put(np);
\t\t\t\t\t\t\tret = -ENODEV;
\t\t\t\t\t\t\tgoto err;
\t\t\t\t\t\t}
\t\t\t\t\t\tdai_link[i].codecs[j].of_node = np;
\t\t\t\t\t\tdai_link[i].codecs[j].name = NULL;
\t\t\t\t\t\tcontinue;
\t\t\t\t\t}
\t\t\t\t}
'''
if text.count(anchor) == 1 and block not in text:
    src.write_text(text.replace(anchor, block + anchor, 1))
PY
fix618_tree "$A_WORK"
# Build machine_dlkm only (do not recurse into codecs/ which are already built).
sed -i '/codecs\//d' "$A_WORK/asoc/Kbuild"
if "${KMAKE[@]}" -j"$J" M="$A_WORK/asoc" modules \
  KERNEL_SRC="$C" CONFIG_ARCH_SUN=y CONFIG_SND_SOC_SUN=m AUDIO_ROOT="$A_WORK" MODNAME=machine_dlkm \
  KBUILD_EXTRA_SYMBOLS="$SYMS" \
  NOSTDINC_FLAGS="-nostdinc -I$S/include -I$S/include/uapi -I$A_WORK/include -I$A_WORK/include/uapi" \
  KCFLAGS="-Wno-error -include $TPCONF -include $A_WORK/config/sunautoconf.h" > "$WORK/audio.log" 2>&1; then
  find "$A_WORK/asoc" -maxdepth 1 -name '*.ko' -exec cp -f {} "$OUTD/" \;
  echo "  OK: xiaomi-dada audio/asoc ($(find "$A_WORK/asoc" -maxdepth 1 -name '*.ko' -printf '%f '))"
else
  echo "::warning::xiaomi-dada audio-kernel/asoc failed (showing first 35 errors):"
  grep -E ': (fatal )?error: |^ERROR: modpost' "$WORK/audio.log" | head -35 || tail -35 "$WORK/audio.log"
fi
fi

# 4. Xiaomi dada camera-kernel (camera.ko with qcom,csiphy-v2.3.0-o3 + cam_smmu fix).
echo "=== [dada-hw] 4/4: xiaomi-dada camera-kernel (camera.ko) ==="
if [ -s "$OUTD/camera.ko" ]; then
  echo "  CACHED: camera.ko"
else
C_WORK="$WORK/camera"
cp -a "$DADA_OOT/camera-kernel" "$C_WORK"
ois="$C_WORK/drivers/cam_sensor_module/cam_ois/cam_ois_core.c"
if [ -f "$ois" ]; then
  sed -i 's/fw_num < MAX_FW_COUNT;fw_num++,j++/fw_num < MAX_FW_COUNT \&\& fw_name_exten[fw_num][0];fw_num++,j++/;
          s/for (i=0; i<MAX_FW_COUNT; i++)/for (i=0; i<MAX_FW_COUNT \&\& fw_name[i]; i++)/' "$ois"
fi
# Linux 6.18 replaced debugfs_rename() with debugfs_change_name().
python3 - "$C_WORK/drivers/cam_sensor_module/cam_cci/cam_cci_debug_util.c" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
t = p.read_text()
old = '''\tdbgfileptr = debugfs_rename(cci_dbg->parent_entry, cci_dbg->entry,
\t\tcci_dbg->parent_entry, device_name);
\tif (!dbgfileptr) {'''
new = '''\t(void)dbgfileptr;
\trc = debugfs_change_name(cci_dbg->entry, "%s", device_name);
\tif (rc) {'''
assert old in t, 'debugfs_rename block not matched'
p.write_text(t.replace(old, new, 1))
PY
fix618_tree "$C_WORK"
cat > "$WORK/cam_gpio_compat.h" <<'EOF'
#ifndef _CAM_GPIO_COMPAT_H_
#define _CAM_GPIO_COMPAT_H_
#include <linux/gpio.h>
struct gpio {
	unsigned gpio;
	unsigned long flags;
	const char *label;
};
static inline int gpio_request_array(const struct gpio *array, size_t num)
{
	int i, err;
	for (i = 0; i < num; i++) {
		err = gpio_request_one(array[i].gpio, array[i].flags, array[i].label);
		if (err) {
			while (i--)
				gpio_free(array[i].gpio);
			return err;
		}
	}
	return 0;
}
static inline void gpio_free_array(const struct gpio *array, size_t num)
{
	while (num--)
		gpio_free(array[num].gpio);
}
#endif
EOF
if "${KMAKE[@]}" -j"$J" M="$C_WORK" modules \
  KERNEL_SRC="$C" KERNEL_ROOT="$C" CONFIG_ARCH_SUN=y \
  CAMERA_KERNEL_ROOT="$C_WORK" MODNAME=camera \
  KBUILD_EXTRA_SYMBOLS="$SYMS" \
  NOSTDINC_FLAGS="-nostdinc -I$S/include -I$S/include/uapi$EI" \
  KCFLAGS="-Wno-error -include $TPCONF -include $WORK/cam_gpio_compat.h" > "$WORK/camera.log" 2>&1; then
  find "$C_WORK" -name '*.ko' -exec cp -f {} "$OUTD/" \;
  echo "  OK: xiaomi-dada camera-kernel ($(find "$C_WORK" -name '*.ko' | wc -l) .ko)"
else
  echo "::warning::xiaomi-dada camera-kernel failed (showing first 35 errors):"
  grep -E ': (fatal )?error: |^ERROR: modpost' "$WORK/camera.log" | head -35 || tail -35 "$WORK/camera.log"
fi
fi

echo "=== [dada-hw] staged modules ==="
ls -lh "$OUTD"
