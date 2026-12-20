#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -eo pipefail
cd "${1:-sources}/port"
source scripts/env.sh
mkdir -p out/dada
soc_autoconf "$ROOT/out/dada/sun.h"
# External Kbuild selects hwid.o with =m but does not regenerate ACK autoconf.h.
echo '#define CONFIG_MI_HARDWARE_ID_MODULE 1' >> "$ROOT/out/dada/sun.h"
syms="$S/Module.symvers"
mi=$ROOT/../mi
touch=$ROOT/../xiaomi/xiaomi/touch-driver
fp=$mi/drivers/input/fingerprint/mi_fp
# Both fp_platform.c and fp_driver.c dereference platform_device.
if ! grep -q '^#include <linux/platform_device.h>' "$fp/fp_driver.h"; then
    sed -i '/^#include <linux\/device.h>/a #include <linux/platform_device.h>' "$fp/fp_driver.h"
fi
# mi_fp registers on the primary panel; use the matching sun client slot.
sed -i 's/PANEL_EVENT_NOTIFIER_CLIENT_FINGERPRINT,/PANEL_EVENT_NOTIFIER_CLIENT_PRIMARY_ONSCREENFINGERPRINT,/' "$fp/fp_driver.c"
grep -q '^#include <linux/platform_device.h>' "$fp/fp_driver.h"
grep -q 'PANEL_EVENT_NOTIFIER_CLIENT_PRIMARY_ONSCREENFINGERPRINT,' "$S/include/linux/soc/qcom/panel_event_notifier.h"
# Linux 6.18 uses NULL for non-seekable files and no longer has netlink cb_mutex.
sed -i '/^[[:space:]]*\.llseek = no_llseek,$/d' "$touch/xiaomi/xiaomi_touch_operations.c"
sed -i '/^[[:space:]]*netlink_cfg\.cb_mutex = NULL;$/d' "$touch/xiaomi/xiaomi_touch_core.c"
# platform_driver.remove returns void in 6.18. Leave spi_driver.remove unchanged.
for file in "$fp/fp_driver.c" "$touch/xiaomi/xiaomi_touch_core.c" "$touch/o2/syna_tcm2.c"; do
    sed -i -E '/^static int (fp|xiaomi_touch|syna_dev)_remove\(struct platform_device/,/^}/ {s/^static int /static void /;s/return 0;/return;/;}' "$file"
    grep -Eq '^static void (fp|xiaomi_touch|syna_dev)_remove\(struct platform_device' "$file"
done
printf 'obj-m += xiaomi_wifi_gpio.o\n' > "$mi/drivers/misc/Kbuild"
for dir in "$mi/drivers/misc/hwid" "$mi/drivers/misc" "$fp" "$touch/xiaomi" "$touch/o2"; do
    "${KMAKE[@]}" -j"$J" M="$dir" CONFIG_ARCH_SUN=y CONFIG_TRUSTED_TOUCH=1 \
        CONFIG_MI_HARDWARE_ID=m CONFIG_FINGERPRINT_MI_FP=m \
        KBUILD_EXTRA_SYMBOLS="$syms" NOSTDINC_FLAGS="-nostdinc -I$mi/include -I$S/include -I$S/include/uapi" \
        KCFLAGS="-include $ROOT/out/dada/sun.h -Wno-error" modules
    cp "$dir"/*.ko out/dada/
    syms="$syms $dir/Module.symvers"
done
for mod in hwid xiaomi_wifi_gpio mi_fp xiaomi_touch synaptics_tcm2; do
    modinfo -F vermagic "out/dada/$mod.ko" | grep '^6\.18\.'
done
