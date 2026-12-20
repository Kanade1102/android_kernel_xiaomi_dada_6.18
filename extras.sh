#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -eo pipefail
cd "${1:-sources}/port"
source scripts/env.sh
audio=$ROOT/../audio/qcom/opensource/audio-kernel
amp=$audio/asoc/codecs/cs35l43
tee=$ROOT/../power/drivers/misc/mitee
mi=$ROOT/../micode/drivers/xiaomi
sed -i 's/MODULE_IMPORT_NS(FW_CS_DSP)/MODULE_IMPORT_NS("FW_CS_DSP")/' "$amp"/{cs35l43,wm_adsp}.c
sed -Ei '/^static int (mitee_msgq|mi_trace)_remove\(struct platform_device/,/^}/ {s/^static int /static void /;s/return 0;/return;/;}' "$tee/mitee_msgq.c" "$mi/mi_trace/mi_trace.c"
sed -i 's/strlcpy(/strscpy(/;s|drivers/xiaomi/swinfo/config_platform_data.gz|swinfo/config_platform_data.gz|' "$mi/swinfo/swinfo_func.c"
# External Kbuild executes in M, not the kernel output tree.
sed -i 's/obj-y/obj-m/' "$mi/Makefile" "$mi/mi_ubt/Makefile"
failed=0
build() {
    local dir=$1
    shift
    "${KMAKE[@]}" -k -j"$J" M="$dir" KBUILD_EXTRA_SYMBOLS="$S/Module.symvers" \
        KCFLAGS="-include $ROOT/out/dada/sun.h -I$S/include -I$S/include/uapi -I$mi/../../include" \
        "$@" modules || failed=1
    find "$dir" -name '*.ko' -exec cp -t out/dada/ {} +
}
build "$amp" CONFIG_SND_SOC_CS35L43=m AUDIO_ROOT="$audio"
if grep -Eq '^CONFIG_TEE=[ym]' "$O/.config"; then
    echo 'MiTEE owns the TEE subsystem; cannot coexist with CONFIG_TEE' >&2
    failed=1
else
    build "$tee" CONFIG_MITEE=m
fi
build "$mi" KCONFIG_CONFIG="$O/.config" EXTRA_CFLAGS=-DCONFIG_MI_UBT_MODULE=1 \
    CONFIG_MI_BOOT_TIME=m CONFIG_MI_BOOT_MONITOR=m CONFIG_MI_STACK=m CONFIG_MI_TRACE=m \
    CONFIG_MI_UBT=m CONFIG_MI_UBT_TEST=m CONFIG_MI_SOFTWARE_INFO=m CONFIG_MI_DUMP_DISPLAY=m CONFIG_PRINTK_ENHANCE=m
for mod in cs35l43_dlkm mitee_dlkm boottime bootmonitor mi_stack mi_trace mi_ubt mi_ubt_test swinfo dump_display printk_enhance; do
    modinfo -F vermagic "out/dada/$mod.ko" | grep '^6\.18\.' || failed=1
done
exit "$failed"
