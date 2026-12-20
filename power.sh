#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -eo pipefail
cd "${1:-sources}/port"
ack=src/common
panel=src/soc/include/linux/soc/qcom/panel_event_notifier.h
power=../power/drivers
mca=$power/power/supply/mca
# Give the thermal listener its own slot before building the notifier provider.
if ! grep -q PANEL_EVENT_NOTIFIER_CLIENT_THERMAL "$panel"; then
    sed -i '/PANEL_EVENT_NOTIFIER_CLIENT_MAX$/i\	PANEL_EVENT_NOTIFIER_CLIENT_THERMAL,' "$panel"
fi
grep -q PANEL_EVENT_NOTIFIER_CLIENT_THERMAL "$panel"
# Keep Xiaomi's /sys/class/thermal interface in the existing thermal class.
if ! grep -q 'thermal_class_get(void)' "$ack/drivers/thermal/thermal_core.c"; then
    sed -i '/^static struct class \*thermal_class;$/a\
const struct class *thermal_class_get(void)\n{\n\treturn thermal_class;\n}\nEXPORT_SYMBOL_GPL(thermal_class_get);' "$ack/drivers/thermal/thermal_core.c"
    sed -i '/^#define __THERMAL_H__$/a struct class;\nconst struct class *thermal_class_get(void);' "$ack/include/linux/thermal.h"
fi
# Both options are hidden tristates. CIFS selects DNS resolver, NLS UCS2 and SMBFS.
if ! grep -q '^config DADA_MODULES$' "$ack/Kconfig"; then
    cat >> "$ack/Kconfig" <<'EOF'

config DADA_MODULES
    tristate
    default m
    depends on DRM && OF && REGMAP
    select DRM_DISPLAY_DP_AUX_BUS
    select FW_CS_DSP
EOF
fi
sed -i 's/^GKI_MODS="MTD /GKI_MODS="CIFS MTD /' tools/config_gki.sh
sed -i 's|$(srctree)/$(src)/include|$(src)/include|' "$mca/Kbuild"
find "$mca" -name '*.c' -exec sed -Ei '
/^static int [a-zA-Z0-9_]+_remove\(struct platform_device/,/^}/ {s/^static int /static void /;s/return 0;/return;/;}
s/devm_gpio_request\(chip->dev, chip->nlpm_gpio,/devm_gpio_request_one(chip->dev, chip->nlpm_gpio, GPIOF_OUT_INIT_HIGH,/
s/devm_gpio_request\(chip->dev, chip->irq_gpio,/devm_gpio_request_one(chip->dev, chip->irq_gpio, GPIOF_IN,/
s/devm_gpio_request\(bq->dev, bq->ctl_co_gpio,/devm_gpio_request_one(bq->dev, bq->ctl_co_gpio, GPIOF_OUT_INIT_LOW,/
' {} +
cat > "$power/Kbuild" <<'EOF'
obj-m += gpio/gpio-mi-t1.o misc/hl7603.o thermal/mi_thermal_interface.o power/supply/mca/
subdir-ccflags-y += -DCONFIG_MI_THERMAL_INTERFACE_MCA=1 -DCONFIG_XM_POWER_SUPPLY_MODULE=1
EOF
