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
if [[ ${2:-} == power ]]; then
    power=$ROOT/../power
    "${KMAKE[@]}" -k -j"$J" M="$power/drivers" CONFIG_XM_POWER_SUPPLY=m \
        KBUILD_EXTRA_SYMBOLS="$syms $mi/drivers/misc/hwid/Module.symvers" \
        NOSTDINC_FLAGS="-nostdinc -I$mi/include -I$power/include -I$S/include -I$S/include/uapi" \
        KCFLAGS="-include $ROOT/out/dada/sun.h -include linux/platform_device.h" modules
    find "$power/drivers" -name '*.ko' -exec cp -t out/dada/ {} +
    for mod in mi_thermal_interface gpio-mi-t1 hl7603 mca_common mca_smart_charge bq27z561 sc8581 nuvolta_1652 mca_pwm_fan; do
        modinfo -F vermagic "out/dada/$mod.ko" | grep '^6\.18\.'
    done
    exit 0
fi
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
# Synaptics reports press/release through xiaomi_touch_sys.c.
if ! grep -q '^ccflags-y += -DTOUCH_FOD_SUPPORT$' "$touch/xiaomi/Kbuild"; then
    printf '\nccflags-y += -DTOUCH_FOD_SUPPORT\n' >> "$touch/xiaomi/Kbuild"
fi
# Synaptics uses THP callbacks unconditionally. Keep its struct layout consistent.
syna=$touch/o2
if ! grep -q '^ccflags-y += -DTOUCH_THP_SUPPORT$' "$syna/Kbuild"; then
    printf '\nccflags-y += -DTOUCH_THP_SUPPORT\n' >> "$syna/Kbuild"
fi
sed -i '1{/^#if defined(TOUCH_PLATFORM_XRING)/i #include <linux/vmalloc.h>\n#include <linux/spi/spi.h>
}' "$syna/syna_xiaomi_driver.c"
sed -i 's/spi->master->/spi->controller->/g' "$syna/syna_tcm2_platform_spi.c" "$syna/qts/qts_core.c"
# Managed GPIO requests set direction at acquisition and release on detach.
sed -i '
    s/SPI_MASTER_HALF_DUPLEX/SPI_CONTROLLER_HALF_DUPLEX/g
    /static int syna_spi_request_gpio(/,/^}/ { /#ifdef DEV_MANAGED_API/{
        n
        s/retval = devm_gpio_request(dev, gpio, label);/return devm_gpio_request_one(dev, gpio,\n\t\t\t!dir ? GPIOF_IN : (state ? GPIOF_OUT_INIT_HIGH : GPIOF_OUT_INIT_LOW), label);/
        s/gpio_free(gpio);/return 0;/
    } }
' "$syna/syna_tcm2_platform_spi.c"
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
    if [[ $dir == "$touch/xiaomi" ]]; then
        grep -w update_fod_press_status "$dir/Module.symvers"
    fi
    cp "$dir"/*.ko out/dada/
    syms="$syms $dir/Module.symvers"
done
for mod in hwid xiaomi_wifi_gpio mi_fp xiaomi_touch synaptics_tcm2; do
    modinfo -F vermagic "out/dada/$mod.ko" | grep '^6\.18\.'
done
