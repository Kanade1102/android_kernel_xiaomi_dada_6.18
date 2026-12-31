#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Adapted from aricluto/haotian-ack-6.18 meta/scripts/build-oot-618.sh
# with all host paths parameterized for dada (SM8750) local/CI builds.
#
# Usage: build-oot-dada.sh [module-key ...]
set -euo pipefail

ROOT=${ROOT:-$PWD}
KSRC=${KSRC:-$ROOT/kernel-6.18}
KOUT=${KOUT:-$ROOT/out-gki-618}
OOT=${OOT:-$ROOT/sm8750-modules/qcom/opensource}
META=${META:-$ROOT/meta}
MODULES_ROOT=${MODULES_ROOT:-$ROOT/sm8750-modules}
STAGE=${STAGE:-$ROOT/out-oot-618}
JOBS=${JOBS:-$(nproc)}

if [ -n "${CLANG_BIN:-}" ]; then
  export PATH="$CLANG_BIN:$PATH"
fi
export CCACHE_DIR=${CCACHE_DIR:-$ROOT/.ccache}
mkdir -p "$STAGE"

CC_ARG="clang"
if command -v ccache >/dev/null 2>&1; then
  CC_ARG="ccache clang"
fi

COMMON_ARGS=(
  ARCH=arm64 LLVM=1 LLVM_IAS=1 CC="$CC_ARG"
  O="$KOUT"
  CONFIG_ARCH_SUN=y
)

all_keys=(
  ashmem sync_fence hw_fence msm_ext_display mmrm synx securemsm spu mitee_recon
  stm_nfc stm_st54se touch display graphics dsp camera eva video audio_core smem_mailbox wlan_platform bt
  rmnet_mem dataipa rmnet_core rmnet_aps rmnet_offload rmnet_perf rmnet_perf_tether
  rmnet_sch rmnet_shs rmnet_wlan wlan
  plat_common perf_actuator vip_sched mist rtg xr_qi walt perfmgr msm_performance
  dcvs_scmi dcvs_arbi sched_penalty mi_game xr_qs mi_wq_dynamic_priority
  mi_wmark mi_mempool dynamic_readahead scene_swappiness
  millet_core binder_gki millet_pkg millet_binder millet_hs millet_sig millet_oem_cgroup
  mpam cdsprm mem_ext unfairmem mi_reclaim perf_helper thermal_pause lz4asm mi_mtmr
  oplus_shell_temp oplus_hans oplus_healthinfo oplus_sched_assist oplus_binder_ux
)

if [ "$#" -gt 0 ]; then
  keys=("$@")
else
  keys=("${all_keys[@]}")
fi

declare -A MODDIR=(
  [oplus_healthinfo]="$ROOT/haotian/oplus/oplus_healthinfo"
  [oplus_sched_assist]="$ROOT/haotian/oplus/oplus_sched_assist"
  [oplus_binder_ux]="$ROOT/haotian/oplus/oplus_binder_ux"
  [oplus_shell_temp]="$ROOT/haotian/oplus/horae_shell_temp"
  [oplus_hans]="$ROOT/haotian/oplus/oplus_hans"
  [ashmem]="$OOT/ashmem"
  [sync_fence]="$OOT/mm-drivers/sync_fence"
  [hw_fence]="$OOT/mm-drivers/hw_fence"
  [msm_ext_display]="$OOT/mm-drivers/msm_ext_display"
  [mmrm]="$OOT/mmrm-driver"
  [synx]="$OOT/synx-kernel"
  [securemsm]="$OOT/securemsm-kernel"
  [spu]="$OOT/spu-kernel"
  [mitee_recon]="$META/out-mitee-ida/recon"
  [walt]="$META/walt-618"
  [perfmgr]="$META/mihw-618/perfmgr"
  [msm_performance]="$META/mihw-618/msm_performance"
  [dcvs_scmi]="$META/mihw-618/dcvs_scmi"
  [dcvs_arbi]="$META/mihw-618/dcvs_arbi"
  [sched_penalty]="$META/mihw-618/penalty"
  [plat_common]="$META/mihw-618/plat_common"
  [perf_actuator]="$META/mihw-618/perf_actuator"
  [mist]="$META/mihw-618/mist"
  [vip_sched]="$META/mihw-618/vip_sched"
  [mi_game]="$META/mihw-618/mi_game"
  [rtg]="$META/mihw-618/rtg"
  [xr_qi]="$META/mihw-618/xr_qi"
  [xr_qs]="$META/mihw-618/xr_qs"
  [mi_wq_dynamic_priority]="$META/mihw-618/mi_wq_dynamic_priority"
  [mi_wmark]="$META/mihw-618/mi_wmark"
  [mi_mempool]="$META/mihw-618/mi_mempool"
  [dynamic_readahead]="$META/mihw-618/dynamic_readahead"
  [scene_swappiness]="$META/mihw-618/scene_swappiness"
  [millet_core]="$META/mihw-618/millet_core"
  [binder_gki]="$META/mihw-618/binder_gki"
  [millet_pkg]="$META/mihw-618/millet_pkg"
  [millet_binder]="$META/mihw-618/millet_binder"
  [millet_hs]="$META/mihw-618/millet_hs"
  [millet_sig]="$META/mihw-618/millet_sig"
  [millet_oem_cgroup]="$META/mihw-618/millet_oem_cgroup"
  [mpam]="$META/mihw-618/mpam"
  [cdsprm]="$META/mihw-618/cdsprm"
  [mem_ext]="$META/mihw-618/mem_ext"
  [unfairmem]="$META/mihw-618/unfairmem"
  [mi_reclaim]="$META/mihw-618/mi_reclaim"
  [perf_helper]="$META/mihw-618/perf_helper"
  [thermal_pause]="$META/mihw-618/thermal_pause"
  [lz4asm]="$META/mihw-618/lz4asm"
  [mi_mtmr]="$META/mihw-618/mi_mtmr"
  [stm_nfc]="$MODULES_ROOT/st/opensource/driver"
  [stm_st54se]="$MODULES_ROOT/st/opensource/eSE-driver"
  [bt]="$OOT/bt-kernel"
  [touch]="$OOT/touch-drivers"
  [display]="$OOT/display-drivers"
  [graphics]="$OOT/graphics-kernel"
  [dsp]="$OOT/dsp-kernel"
  [camera]="$OOT/camera-kernel"
  [eva]="$OOT/eva-kernel/msm"
  [video]="$OOT/video-driver/msm_video"
  [audio_core]="$OOT/audio-kernel"
  [mhi]="$OOT/mhi-host/host"
  [smem_mailbox]="$OOT/data-kernel/drivers/smem-mailbox"
  [wlan_platform]="$OOT/wlan/platform"
  [rmnet_mem]="$OOT/datarmnet-ext/mem"
  [rmnet_core]="$OOT/datarmnet/core"
  [rmnet_aps]="$OOT/datarmnet-ext/aps"
  [rmnet_offload]="$OOT/datarmnet-ext/offload"
  [rmnet_perf]="$OOT/datarmnet-ext/perf"
  [rmnet_perf_tether]="$OOT/datarmnet-ext/perf_tether"
  [rmnet_sch]="$OOT/datarmnet-ext/sch"
  [rmnet_shs]="$OOT/datarmnet-ext/shs"
  [rmnet_wlan]="$OOT/datarmnet-ext/wlan"
  [dataipa]="$OOT/dataipa/drivers/platform/msm"
  [wlan]="$OOT/wlan/qcacld-3.0"
)

extra_symvers() {
  local files=()
  while IFS= read -r f; do files+=("$f"); done < <(
    find "$STAGE" -name Module.symvers -type f 2>/dev/null | sort)
  if [ "${#files[@]}" -gt 0 ]; then
    local IFS=' '
    echo "KBUILD_EXTRA_SYMBOLS=${files[*]}"
  fi
}

EXTRA_VARS_FOR() {
  case "$1" in
    ashmem|oplus_shell_temp|oplus_hans|oplus_healthinfo|oplus_sched_assist|oplus_binder_ux) echo "" ;;
    sync_fence) echo "SYNC_FENCE_ROOT=$OOT/mm-drivers/" ;;
    hw_fence) echo "MSM_HW_FENCE_ROOT=$OOT/mm-drivers/" ;;
    msm_ext_display) echo "MSM_EXT_DISPLAY_ROOT=$OOT/mm-drivers/" ;;
    mmrm) echo "MMRM_ROOT=$OOT/mmrm-driver" ;;
    synx) echo "SYNX_ROOT=$OOT/synx-kernel" ;;
    securemsm) echo "SSG_MODULE_ROOT=$OOT/securemsm-kernel" ;;
    spu) echo "SPU_ROOT=$OOT/spu-kernel" ;;
    mitee_recon) echo "KBUILD_MODPOST_WARN=1" ;;
    walt|perfmgr|msm_performance|dcvs_scmi|dcvs_arbi|sched_penalty|plat_common|perf_actuator|mist|vip_sched|mi_game|rtg|xr_qi|xr_qs|mi_wq_dynamic_priority|mi_wmark|mi_mempool|dynamic_readahead|scene_swappiness|millet_core|binder_gki|millet_pkg|millet_binder|millet_hs|millet_sig|millet_oem_cgroup|mpam|cdsprm|mem_ext|unfairmem|mi_reclaim|perf_helper|thermal_pause|lz4asm|mi_mtmr)
      echo "" ;;
    stm_nfc) echo "NFC_ROOT=$MODULES_ROOT/st/opensource/driver CONFIG_NFC_STM_SECURE_PERIPHERAL=y" ;;
    stm_st54se) echo "" ;;
    bt) echo "BT_ROOT=$OOT/bt-kernel KERNEL_SRC=$KSRC" ;;
    touch) echo "CONFIG_XIAOMI_TOUCH_EXTERNAL=y CONFIG_XIAOMI_TOUCH_SYNA_TCM2=m" ;;
    display) echo "DISPLAY_ROOT=$OOT/display-drivers CONFIG_DRM_MSM=m MODNAME=msm_drm" ;;
    camera) echo "CAMERA_KERNEL_ROOT=$OOT/camera-kernel KERNEL_ROOT=$KSRC MODNAME=camera" ;;
    eva) echo "EVA_ROOT=$OOT/eva-kernel" ;;
    video) echo "VIDEO_ROOT=$OOT/video-driver" ;;
    audio_core) echo "AUDIO_ROOT=$OOT/audio-kernel AUDIO_CORE_ONLY=1 KERNEL_SRC=$KSRC MODNAME=audio_core" ;;
    dsp) echo "DSP_ROOT=$OOT/dsp-kernel" ;;
    graphics) echo "KGSL_PATH=$OOT/graphics-kernel KERNEL_SRC=$KSRC" ;;
    mhi) echo "CONFIG_MHI_BUS=m" ;;
    smem_mailbox) echo "SMEM_MAILBOX_ROOT=$OOT/data-kernel/drivers/smem-mailbox" ;;
    wlan_platform) echo "WLAN_PLATFORM_ROOT=$OOT/wlan/platform" ;;
    rmnet_mem) echo "" ;;
    rmnet_core) echo "DATARMNET_ROOT=$OOT" ;;
    rmnet_aps|rmnet_offload|rmnet_perf|rmnet_perf_tether|rmnet_sch|rmnet_shs|rmnet_wlan)
      echo "RMNET_CORE_INC_DIR=$OOT/datarmnet/core" ;;
    dataipa) echo "KP_MODULE_ROOT=$OOT/dataipa/drivers/platform/msm" ;;
    wlan) echo "WLAN_ROOT=$OOT/wlan/qcacld-3.0 WLAN_PROFILE=peach_v2 DYNAMIC_SINGLE_CHIP=peach_v2 MODNAME=qca_cld3_peach_v2 DEVNAME=peach_v2 CONFIG_IPA_OUT_OF_TREE=y CONFIG_QCA_CLD_WLAN_PROFILE=sun_gki_peach-v2 CONFIG_QCA_WIFI_ISOC=0 CONFIG_QCA_WIFI_2_0=1 CONFIG_QCA_CLD_WLAN=m" ;;
    *)
      echo "ERROR: unknown module key '$1'" >&2
      exit 2
      ;;
  esac
}

# Rewrite any hardcoded /home/aric/h17/gki-7.3 paths inside meta/ (e.g., TRACE_INCLUDE_PATH)
if [ -d "$META" ]; then
  grep -rl '/home/aric/h17/gki-7.3' "$META" --include='*.c' --include='*.h' --include='Makefile' --include='Kbuild' 2>/dev/null \
    | xargs -r sed -i \
      -e "s|/home/aric/h17/gki-7.3/walt-618|$META/walt-618|g" \
      -e "s|/home/aric/h17/gki-7.3/mihw-618|$META/mihw-618|g" \
      -e "s|/home/aric/h17/gki-7.3/out-mitee-ida|$META/out-mitee-ida|g" \
      -e "s|/home/aric/h17/gki-7.3/kernel-6.18|$KSRC|g" \
      -e "s|/home/aric/h17/gki-7.3/sm8750-modules|$MODULES_ROOT|g" \
      -e "s|/home/aric/h17/gki-7.3|$ROOT|g"
fi

for key in "${keys[@]}"; do
  if [[ $key == vip_sched ]]; then
    vip_patch="$ROOT/haotian/oplus/oplus_sched_assist/vip-gc.patch"
    apply=(git -C "$META" apply --directory=mihw-618/vip_sched)
    if ! "${apply[@]}" --reverse --check --quiet "$vip_patch"; then
      "${apply[@]}" "$vip_patch"
    fi
    grep -Fq 'EXPORT_SYMBOL_GPL(dada_art_gc_hint);' "${MODDIR[vip_sched]}/vip_sched.c"
  fi
  if [[ $key == graphics ]]; then
    python3 - "$OOT/graphics-kernel/adreno.c" <<'PY'
from pathlib import Path
import sys

src = Path(sys.argv[1])
text = src.read_text()
parser = 'static int adreno_of_parse_pwrlevels(struct adreno_device *adreno_dev,'
end = '''level->bus_max = level->bus_freq;
		kgsl_of_property_read_ddrtype(child,
			"qcom,bus-max", &level->bus_max);
	}
'''
param = '''static unsigned int gpu_uv_steps = 1;
module_param(gpu_uv_steps, uint, 0444);
MODULE_PARM_DESC(gpu_uv_steps, "Shift GPU RPMh voltage corners down by N steps");

'''
shift = r'''
	if (gpu_uv_steps && pwr->num_pwrlevels > 1) {
		u32 i, last = pwr->num_pwrlevels - 1;

		for (i = 0; i < last; i++) {
			u32 dst = i + min(gpu_uv_steps, last - i);
			u32 new_v = pwr->pwrlevels[dst].voltage_level;

			if (new_v && new_v < pwr->pwrlevels[i].voltage_level)
				pwr->pwrlevels[i].voltage_level = new_v;
		}
		dev_info(device->dev, "dada GPU undervolt: shifted %u corner step(s)\n",
			gpu_uv_steps);
	}
'''
if text.count(parser) != 1 or text.count(end) != 1 or text.index(end) < text.index(parser):
    raise SystemExit('Unexpected adreno.c power level parser')
if 'gpu_uv_steps' not in text:
    src.write_text(text.replace(parser, param + parser).replace(end, end + shift))
elif param + parser not in text or end + shift not in text:
    raise SystemExit('Conflicting GPU undervolt patch')
PY
    grep -Fq 'dada GPU undervolt:' "$OOT/graphics-kernel/adreno.c"
  fi
  if [[ $key == camera ]]; then
    # Dada legacy OIS defines four names in five slots. Keep AF/v2 storage intact.
    ois=$OOT/camera-kernel/drivers/cam_sensor_module/cam_ois/cam_ois_core.c
    sed -i 's/fw_num < MAX_FW_COUNT;fw_num++,j++/fw_num < MAX_FW_COUNT \&\& fw_name_exten[fw_num][0];fw_num++,j++/;
            s/for (i=0; i<MAX_FW_COUNT; i++)/for (i=0; i<MAX_FW_COUNT \&\& fw_name[i]; i++)/' "$ois"
    grep -Fq 'fw_num < MAX_FW_COUNT && fw_name_exten[fw_num][0];' "$ois"
    grep -Fq 'i<MAX_FW_COUNT && fw_name[i];' "$ois"
  fi
  if [[ $key == audio_core ]]; then
    # Dada uses PMIC haptics, not Haotian's third CS40L26 playback codec.
    links=$OOT/audio-kernel/asoc/msm_dailink.h
    # Match dada's qcom,tdm-max-slots=2 for the CS35L43 playback clock.
    amp=$OOT/audio-kernel/asoc/codecs/cs35l43/cs35l43.c
    sed -i 's/^#define TDM_MAX_SLOTS 4$/#define TDM_MAX_SLOTS 2/' "$amp"
    test "$(grep '^#define TDM_MAX_SLOTS ' "$amp" | sort -u)" = '#define TDM_MAX_SLOTS 2'
    sed -i '/COMP_CODEC("cs40l26-codec.1.auto", "cs40l26-pcm"),/d' "$links"
    # I2C adapter numbers vary across boots. Bind each RX DAI to its dada DT node.
    grep -Fq '"cs35l43-rx-0042"' "$links"
    grep -Fq '"cs35l43-rx-0040"' "$links"
    python3 - "$OOT/audio-kernel/asoc/sun.c" <<'PY'
from pathlib import Path
import sys

src = Path(sys.argv[1])
text = src.read_text()
anchor = '''				index = of_property_match_string(cdev->of_node,
						"asoc-codec-names",'''
block = r'''				if (dai_link[i].codecs[j].dai_name) {
					const char *dai = dai_link[i].codecs[j].dai_name;
					const char *path = NULL;

					if (!strcmp(dai, "cs35l43-rx-0040"))
						path = "/soc/qcom,qupv3_i2c_geni_se@9c0000/i2c@980000/cs35l43@40";
					else if (!strcmp(dai, "cs35l43-rx-0042"))
						path = "/soc/qcom,qupv3_i2c_geni_se@9c0000/i2c@980000/cs35l43@42";
					if (path) {
						np = of_find_node_by_path(path);
						if (!np || !of_device_is_available(np) ||
						    !of_device_is_compatible(np, "cirrus,cs35l43")) {
							dev_err(cdev, "Invalid speaker node: %s\n", path);
							of_node_put(np);
							ret = -ENODEV;
							goto err;
						}
						dai_link[i].codecs[j].of_node = np;
						dai_link[i].codecs[j].name = NULL;
						continue;
					}
				}

'''
if text.count(anchor) != 1:
    raise SystemExit('Unexpected sun.c codec lookup')
if block + anchor not in text:
    src.write_text(text.replace(anchor, block + anchor))
PY
    if grep -Fq 'cs40l26-pcm' "$links"; then
      echo 'Unexpected CS40L26 DAI in dada audio links' >&2
      exit 1
    fi
  fi
  if [ "$key" = "ashmem" ] && [ -f "$KOUT/Module.symvers" ] && grep -Eq '[[:space:]]is_ashmem_file[[:space:]]+vmlinux' "$KOUT/Module.symvers"; then
    echo "=== skipping OOT ashmem (already built into vmlinux) ==="
    continue
  fi
  moddir=${MODDIR[$key]:-}
  if [ -z "$moddir" ] || [ ! -d "$moddir" ]; then
    echo "ERROR: module dir for '$key' not found: $moddir" >&2
    exit 2
  fi
  rm -rf "$STAGE/$key"
  mkdir -p "$STAGE/$key"
  vars=$(EXTRA_VARS_FOR "$key")
  sym=$(extra_symvers || true)
  kcflags="-I$KSRC/include/qcom-vendor"
  if [ "$key" = "wlan" ]; then
    kcflags="$kcflags -Wno-address-of-packed-member -Wno-error=address-of-packed-member -Wno-error=unused-but-set-variable -Wno-error=default-const-init-var-unsafe"
  fi
  case "$key" in
    eva|video|rmnet_*|audio_core|spu|securemsm|stm_nfc|stm_st54se|bt)
      kcflags="$kcflags -Wno-missing-prototypes -Wno-error=missing-prototypes" ;;
  esac
  echo "=== building OOT module: $key ($moddir) ==="
  # shellcheck disable=SC2206
  args=("${COMMON_ARGS[@]}" M="$moddir" $vars KCFLAGS="$kcflags")
  [ -n "$sym" ] && args+=("$sym")
  make -C "$KSRC" "${args[@]}" -j"$JOBS" modules
  while IFS= read -r ko; do
    if [ "$key" = "mitee_recon" ] && [ "$(basename "$ko")" != "mitee_dlkm.ko" ]; then
      continue
    fi
    rel=${ko#"$moddir"/}
    mkdir -p "$STAGE/$key/$(dirname "$rel")"
    cp -f "$ko" "$STAGE/$key/$rel"
    echo "  staged: $STAGE/$key/$rel"
  done < <(find "$moddir" -name '*.ko' -type f | sort)
  if [ -f "$moddir/Module.symvers" ]; then
    cp -f "$moddir/Module.symvers" "$STAGE/$key/Module.symvers"
  fi
done

echo "=== OOT build complete: $(find "$STAGE" -name '*.ko' | wc -l) .ko staged in $STAGE ==="
