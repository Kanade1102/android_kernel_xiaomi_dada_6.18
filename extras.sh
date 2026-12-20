#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -eo pipefail
cd "${1:-sources}/port"
source scripts/env.sh
audio=$ROOT/../audio/qcom/opensource/audio-kernel
amp=$audio/asoc/codecs/cs35l43
tee=$ROOT/../power/drivers/misc/mitee
mi=$ROOT/../micode/drivers/xiaomi
sed -Ei 's/SND_SOC_DAIFMT_CBS_CFS/SND_SOC_DAIFMT_CBC_CFC/g; /^(unsigned )?int cs35l43_(component_write|component_read|apply_calibration)\(/s/^/static /' "$amp/cs35l43.c"
sed -i 's/asoc_rtd_to_codec(/snd_soc_rtd_to_codec(/g;s/struct snd_compr_tstamp /struct snd_compr_tstamp64 /g' "$amp"/wm_adsp.{c,h}
sed -i 's/switch (cs_dsp->fw_ver)/switch (cs_dsp->wmfw_ver)/' "$amp/wm_adsp.c"
sed -i '/exe_file = rcu_dereference(mm->exe_file);/,/exe_file = NULL;/c\
\texe_file = get_file_rcu(\&mm->exe_file);' "$tee/optee_call.c"
# Keep the file reference that owns the block device until the final flush.
bm=$mi/bootmonitor
sed -i '/netlink_cfg.cb_mutex = NULL;/d' "$bm/bm_netlink.c"
sed -Ei 's/struct block_device \*(b?dev)\b/struct file *\1/g;s/->bd_inode->i_mapping/->f_mapping/g
s/blkdev_get_by_path\(/bdev_file_open_by_path(/g;s/const fmode_t mode/const blk_mode_t mode/
s/sync_blockdev\(bdev\)/sync_blockdev(file_bdev(bdev))/g;s/blkdev_put\(bdev, NULL\);/fput(bdev);\n\t\tbdev = NULL;/' "$bm"/{boot_monitor.h,boot_monitor.c,bm_device.c}
if ! grep -q '^#include <linux/vmalloc.h>' "$bm/boot_monitor.h"; then
    sed -i '1i #include <linux/vmalloc.h>\n#include <linux/file.h>' "$bm/boot_monitor.h"
fi
sed -i 's/^int trace_snprint(/static int trace_snprint(/' "$mi/dump_display/dump_display.c"
sed -i 's/^int printk_enhance_enable_open(/static int printk_enhance_enable_open(/' "$mi/printk_enhance/printk_enhance.c"
sed -i 's/^void bootprof_initcall(/static void bootprof_initcall(/' "$mi/boottime/boottime.c"
for file in "$mi/boottime/boottime.c" "$mi/mi_ubt/mi_ubt.c"; do
    grep -Eq '^(unsigned long get_log_count|void dump_user_backtrace)\(.*\);$' "$file" && continue
    sed -Ei '/^(unsigned long get_log_count|struct log_t \*\*get_bootprof_pointer|bool mt_boot_finish|void bootprof_log_boot|void dump_user_backtrace)\(.*\)$/ {h;s/$/;/p;x;}' "$file"
done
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
