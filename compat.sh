#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -eo pipefail
project=$PWD
cd "${1:-sources}/port"
mi=$PWD/../yupei/drivers
codecs=$PWD/../codecs/asoc/codecs
lz=$mi/xiaomi/lz4asm
find "$mi/rsmc" "$mi/staging/miev" "$lz" "$codecs/fs19xx" "$codecs/sia91xx" -name '*.c' -exec sed -i 's/\r$//' {} +
if [[ $2 == prepare ]]; then
    freezer=src/common/kernel/cgroup/legacy_freezer.c
    if ! grep -Fq 'EXPORT_SYMBOL_GPL(freezer_cgrp_subsys);' "$freezer"; then
        grep -q '^struct cgroup_subsys freezer_cgrp_subsys = {' "$freezer"
        printf '\nEXPORT_SYMBOL_GPL(freezer_cgrp_subsys);\n' >> "$freezer"
    fi
    # Xiaomi registers the accelerator only on EROFS, not generic LZ4 callers.
    hooks=src/common/drivers/android/vendor_hooks.c
    erofs=src/common/fs/erofs/decompressor.c
    cp "$lz/lz4armv8/lz4_decompress.h" src/common/include/trace/hooks/
    if ! grep -q android_vh_lz4_decompress_bypass "$hooks"; then
        sed -i '/^#include <trace\/hooks\/vendor_hooks.h>/a #include <trace/hooks/lz4_decompress.h>\nEXPORT_TRACEPOINT_SYMBOL_GPL(android_vh_lz4_decompress_bypass);' "$hooks"
    fi
    if ! grep -q android_vh_lz4_decompress_bypass "$erofs"; then
        sed -i '/^#include <linux\/lz4.h>/a #include <trace/hooks/lz4_decompress.h>
        /bool support_0padding = false, may_inplace = false;/a\
\tbool accelerated = false;
        /if (rq->partial_decoding || !support_0padding)/,/^[[:space:]]*else$/c\
\tif (rq->partial_decoding || !support_0padding) {\n\t\ttrace_android_vh_lz4_decompress_bypass(src + inputmargin, out,\n\t\t\trq->inputsize, rq->outputsize, rq->inplace_io, \&ret, \&accelerated);\n\t\tif (!accelerated)\n\t\t\tret = LZ4_decompress_safe_partial(src + inputmargin, out,\n\t\t\t\trq->inputsize, rq->outputsize, rq->outputsize);\n\t} else' "$erofs"
    fi
    grep -q 'trace_android_vh_lz4_decompress_bypass' "$erofs"
    exit 0
fi
sed -Ei 's/^(int get_integer_size|int write_buf_inner|bool check_work)\(/static \1(/' "$mi"/staging/miev/*.c
sed -i 's/^int lz4_decompress_asm_select(/static int lz4_decompress_asm_select(/' "$lz/lz4armv8/lz4accel.c"
sed -i 's/GPIOF_DIR_IN/GPIOF_IN/g;s/SND_SOC_DAIFMT_CBS_CFS/SND_SOC_DAIFMT_CBC_CFC/g' "$codecs"/sia91xx/*.c
sed -i '/^#define MIN(a, b)/d' "$codecs/fs19xx/fsm-dev.h"
sed -i 's|<asm/unaligned.h>|<linux/unaligned.h>|' "$lz/lz4.c"
sed -i 's/kernel_neon_begin();/struct user_fpsimd_state state;\n\tkernel_neon_begin(\&state);/;s/kernel_neon_end();/kernel_neon_end(\&state);/' "$lz/lz4armv8/lz4accel.h"
sed -Ei 's/del_timer_sync\(/timer_delete_sync(/g;s/MODULE_IMPORT_NS\((VFS_[A-Za-z_]+)\)/MODULE_IMPORT_NS("\1")/' "$mi"/rsmc/x801/*.c
sed -Ei '/^static int sipa_remove\(struct platform_device/,/^}/ {s/^static int /static void /;s/return (0|-ENODEV);/return;/;}' "$codecs/sia91xx/sipa.c"
sed -i 's/snd_soc_component_get_dapm(/snd_soc_component_to_dapm(/g;s/strlcpy(/strscpy(/g' "$codecs"/{sia91xx/sipa_91xx,fs19xx/fsm_codec}.c
sed -Ei '/\.llseek[[:space:]]*= no_llseek,/d' "$codecs/fs19xx/fsm_misc.c"
# The released Kbuild omits three features enabled by fsm-dev.h.
grep -q 'fsm_firmware.o' "$codecs/fs19xx/Kbuild" || printf '\nfs19xx_dlkm-y += fsm_codec.o fsm_misc.o fsm_firmware.o\n' >> "$codecs/fs19xx/Kbuild"
bash "$project/prototypes.sh" "$mi"/rsmc/*.c "$mi"/rsmc/x801/*.c "$codecs"/{fs19xx,sia91xx}/*.c
if [[ $2 == adapt ]]; then exit 0; fi
source scripts/env.sh
failed=0
build() {
    local dir=$1
    shift
    "${KMAKE[@]}" -k -j"$J" M="$dir" "$@" modules || failed=1
    find "$dir" -name '*.ko' -exec cp -t out/dada/ {} +
}
build "$mi/staging/miev" CONFIG_MIEV=m KCFLAGS="-I$mi/../include -DCONFIG_MIEV_MODULE=1"
build "$mi/rsmc" CONFIG_CETC_RSMC=m KBUILD_EXTRA_SYMBOLS="$S/Module.symvers" \
    KCFLAGS="-include linux/vmalloc.h -I$S/include -I$S/include/uapi"
build "$lz" CONFIG_LZ4ASM=m
# The auxiliary codecs use shared Xiaomi PA selection, absent in the OP13 machine driver.
pa=$ROOT/out/smartpa
mkdir -p "$pa"
cat > "$pa/Kbuild" <<'EOF'
obj-m += dada_smartpa.o
EOF
{
    head -5 "$codecs/../sun.c"
    echo '#include <linux/module.h>'
    echo '#include <sound/soc.h>'
    echo 'enum { SMARTPA_NONE, SMARTPA_FS19XX, SMARTPA_SIA91XX, SMARTPA_MAX };'
    echo 'bool check_smartpa_type(const char *name); int get_smartpa_type(void);'
    echo 'int set_smartpa_type(const char *name, unsigned int size);'
    echo 'void set_smartpa_codec(struct device *dev, const char *dai_name);'
    sed -n '73,74p;76,77p;96,100p;123,124p;2518,2624p' "$codecs/../sun.c" | sed 's/strlcpy(/strscpy(/g'
    echo 'MODULE_LICENSE("GPL");'
} > "$pa/dada_smartpa.c"
build "$pa"
for codec in sia91xx fs19xx; do
    build "$codecs/$codec" "CONFIG_SND_SOC_${codec^^}=m" AUDIO_ROOT="$codecs/../.." KBUILD_EXTRA_SYMBOLS="$pa/Module.symvers"
done
for mod in miev rsmc_driver lz4asm sia91xx_dlkm sia91xx_tuning_dlkm fs19xx_dlkm; do
    modinfo -F vermagic "out/dada/$mod.ko" | grep '^6\.18\.' || failed=1
done
exit "$failed"
