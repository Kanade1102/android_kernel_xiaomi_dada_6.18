#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -eo pipefail
cd "${1:-sources}/port"
work=$PWD/out/first-stage
mkdir -p "$work"
: > "$work/Kbuild"
mods=()
add() {
    local dir=$1 name=$2 src=${3:-$2}
    cp "../power/drivers/$dir/$src.c" "$work/$name.c"
    echo "obj-m += $name.o" >> "$work/Kbuild"
    echo "CFLAGS_$name.o += -I$PWD/src/soc/drivers/$dir" >> "$work/Kbuild"
    mods+=("$name")
}
for chip in kera tuna; do
    for clk in camcc gcc gpucc; do add clk/qcom "$clk-$chip"; done
    add pinctrl/qcom "pinctrl-$chip"
    add interconnect/qcom "qnoc-$chip" "$chip"
done
for clk in cambistmclkcc dispcc tcsrcc; do add clk/qcom "$clk-tuna"; done
add phy/qualcomm phy-qcom-ufs-qmp-v4-niobe
cp ../power/drivers/phy/qualcomm/phy-qcom-ufs-qmp-v4-niobe.h "$work/"
sed -i 's/\.remove_new =/.remove =/' "$work"/pinctrl-*.c
sed -i 's/qcom_cc_really_probe(pdev,/qcom_cc_really_probe(\&pdev->dev,/' "$work"/*cc-*.c
# Xiaomi's Pongo OLE names alias ELU. ACK calls the GDSC flag SKIP_DIS.
sed -i 's/PONGO_OLE/PONGO_ELU/g; s/pongo_ole/pongo_elu/g; s/HW_CTRL_SKIP_DIS/SKIP_DIS/g' "$work/dispcc-tuna.c"
# Tuna uses Xiaomi's extended Sun clock IDs, not the four-entry ACK binding.
cp ../power/include/dt-bindings/clock/qcom,tcsrcc-sun.h "$work/tcsrcc-tuna.h"
sed -i 's|<dt-bindings/clock/qcom,tcsrcc-sun.h>|"tcsrcc-tuna.h"|' "$work/tcsrcc-tuna.c"

# Use the exported ACK accounting implementation, not Xiaomi's private copy.
cp ../recovered/ported/xm_power/xm_power.[ch] "$work/"
sed -i 's/\r$//' "$work"/xm_power.[ch]
sed -i '/^u64 div64_u64_bak/,$d; /#include <linux\/pm_wakeup.h>/c #include <linux/pm.h>\n#include <linux/sched/cputime.h>' "$work/xm_power.h"
sed -i '
    /^#ifdef CONFIG_VIRT_CPU_ACCOUNTING_GEN/,/^#endif .*CONFIG_VIRT_CPU_ACCOUNTING_NATIVE/d
    s/^void get_current_timestamp/static void get_current_timestamp/
    s/do_each_thread(g, p)/for_each_process_thread(g, p)/
    /while_each_thread(g, p);/d
    s/struct top_cpu_info task\[6\];/struct top_cpu_info task[6] = {};/
    /cpumask_t cpus_mask;/d; /task\[5\].cpus_mask=/d
    s/strcpy(\([^,]*\),\([^;]*\));/strscpy(\1,\2, sizeof(\1));/
    s/if (kstrtoul(buf, 10, \&val))/if (kstrtoul(buf, 10, \&val) || !val || val > UINT_MAX \/ 1000)/
    /^static int __init powerdet_init/,/^}/ {
        /schedule_delayed_work/d
        /^[[:space:]]*if (error)$/d
        /^[[:space:]]*return error;$/c\
    if (error) { kobject_put(xm_power_kobj); return error; }\n    schedule_delayed_work(\&power_info_dump, msecs_to_jiffies(wakelock_print_period_s * 1000));
    }
    /^static void __exit powerdet_exit/,/^}/ {
        /pr_info/d
        /cancel_delayed_work(/c\
    struct pid_entry *entry;\n    struct hlist_node *tmp;\n    int bucket;\n    cancel_delayed_work_sync(\&power_info_dump);\n    sysfs_remove_groups(xm_power_kobj, attr_groups);\n    kobject_put(xm_power_kobj);\n    hash_for_each_safe(hash_table, bucket, tmp, entry, hash) {\n        hash_del(\&entry->hash);\n        kfree(entry);\n    }
    }
' "$work/xm_power.c"
grep -q 'schedule_delayed_work(&power_info_dump, msecs_to_jiffies' "$work/xm_power.c"
echo 'obj-m += xm_power.o' >> "$work/Kbuild"
mods+=(xm_power)
if [[ ${2:-} == prepare ]]; then exit 0; fi
source scripts/env.sh
"${KMAKE[@]}" -k -j"$J" M="$work" KBUILD_EXTRA_SYMBOLS="$S/Module.symvers" \
    NOSTDINC_FLAGS="-nostdinc -I$ROOT/../power/include -I$S/include -I$S/include/uapi" \
    KCFLAGS="-include $ROOT/out/dada/sun.h -include linux/platform_device.h" modules
for mod in "${mods[@]}"; do
    modinfo -F vermagic "$work/$mod.ko" | grep '^6\.18\.'
    cp "$work/$mod.ko" out/dada/
done
