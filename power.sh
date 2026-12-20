#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -eo pipefail
cd "${1:-sources}/port"
ack=src/common
# The Xiaomi amplifier loads its calibration separately from the DSP firmware.
dsp=$ack/drivers/firmware/cirrus/cs_dsp.c
if grep -q '^static int cs_dsp_load_coeff(' "$dsp"; then
    sed -i '/^static int cs_dsp_load_coeff(/,/^}/ {s/^static int /int /; /^}/a EXPORT_SYMBOL_NS_GPL(cs_dsp_load_coeff, "FW_CS_DSP");
    }' "$dsp"
    sed -i '/^int cs_dsp_power_up(/i int cs_dsp_load_coeff(struct cs_dsp *dsp, const struct firmware *firmware, const char *file);' "$ack/include/linux/firmware/cirrus/cs_dsp.h"
fi
panel=src/soc/include/linux/soc/qcom/panel_event_notifier.h
power=../power/drivers
mca=$power/power/supply/mca
monitor=$mca/mca_hardware_monitor
cp ../fan/drivers/power/supply/mca/mca_hardware_monitor/mca_pwm_fan.c "$monitor/"
sed -i 's/struct mca_hwid \*/struct mca_hwid_info */;s/pwm_apply_state(/pwm_apply_might_sleep(/
s/devm_gpio_request(ctx->dev, ctx->shifter_en_gpio,/devm_gpio_request_one(ctx->dev, ctx->shifter_en_gpio, GPIOF_OUT_INIT_LOW,/
/ret = gpio_direction_output(ctx->shifter_en_gpio, 0);/,/^\s*}/d' "$monitor/mca_pwm_fan.c"
grep -q 'mca_pwm_fan.o' "$monitor/Kbuild" || printf '\nobj-$(CONFIG_XM_POWER_SUPPLY) += mca_pwm_fan.o\n' >> "$monitor/Kbuild"
# Give the thermal listener its own slot before building the notifier provider.
if ! grep -q PANEL_EVENT_NOTIFIER_CLIENT_THERMAL "$panel"; then
    sed -i '/PANEL_EVENT_NOTIFIER_CLIENT_MAX$/i\	PANEL_EVENT_NOTIFIER_CLIENT_THERMAL,' "$panel"
fi
grep -q PANEL_EVENT_NOTIFIER_CLIENT_THERMAL "$panel"
# build_soc restores tracked sources before compiling the notifier provider.
sed -i '/^git -C "\$S" checkout -q -- \.$/s|$| ":(exclude)include/linux/soc/qcom/panel_event_notifier.h"|' scripts/build_soc.sh
grep -Fq ':(exclude)include/linux/soc/qcom/panel_event_notifier.h' scripts/build_soc.sh
sed -i '/case DRM_PANEL_EVENT_HBM_ON:/,/notification->notif_type == DRM_PANEL_EVENT_HBM_ON;/c\
\tcase DRM_PANEL_EVENT_HBM_STATE:\n\t\tmp->hbm_state = !!notification->notif_data.data;' "$mca/mca_common/mca_qcom_panel.c"
voter=$mca/mca_business/business_misc/mca_business_votable.c
if ! grep -q 'inc/mca_business_misc.h' "$voter"; then
    sed -i '/^#include <linux\/module.h>/a #include "inc/mca_business_misc.h"' "$voter"
fi
for file in "$power/thermal/mi_thermal_interface.c" "$mca/mca_protocol/mca_protocol_class.c"; do
    grep -q '^#undef pr_fmt' "$file" || sed -i '/^#define pr_fmt/i #undef pr_fmt' "$file"
done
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
s|<asm/unaligned.h>|<linux/unaligned.h>|
s/([a-z]+_cfg)\.of_node = info->dev->of_node;/\1.fwnode = dev_fwnode(info->dev);/
/^static int [a-zA-Z0-9_]+_remove\(struct platform_device/,/^}/ {s/^static int /static void /;s/return 0;/return;/;}
s/devm_gpio_request\(chip->dev, chip->nlpm_gpio,/devm_gpio_request_one(chip->dev, chip->nlpm_gpio, GPIOF_OUT_INIT_HIGH,/
s/devm_gpio_request\(chip->dev, chip->irq_gpio,/devm_gpio_request_one(chip->dev, chip->irq_gpio, GPIOF_IN,/
s/devm_gpio_request\(bq->dev, bq->ctl_co_gpio,/devm_gpio_request_one(bq->dev, bq->ctl_co_gpio, GPIOF_OUT_INIT_LOW,/
' {} +
cat > "$power/Kbuild" <<'EOF'
obj-m += gpio/gpio-mi-t1.o misc/hl7603.o thermal/mi_thermal_interface.o power/supply/mca/
subdir-ccflags-y += -DCONFIG_MI_THERMAL_INTERFACE_MCA=1 -DCONFIG_XM_POWER_SUPPLY_MODULE=1
EOF
