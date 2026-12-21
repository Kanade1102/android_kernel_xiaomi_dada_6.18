#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Compile-only: use ACK-generated versions, never the vendor CRC compatibility tools.
set -eo pipefail
project=$PWD
cd "${1:-sources}/port"
root=$PWD/../recovered
p=$root/ported
sed -Ei '/^(ssize_t extra_free_kbytes_(show|store)|int __init mi_wmark_init|void __exit mi_wmark_exit)\(/s/^/static /' "$p/mi_wmark/mi_wmark.c"
find "$root/ported" "$root/reconstructed" -type f \( -name '*.c' -o -name '*.h' \) -exec sed -i 's/\r$//' {} +
sed -i 's/strlcpy(/strscpy(/g' "$p/millet_core/millet_core.c"
sed -i 's/process_exit_probe(void \*data, struct task_struct \*p)/process_exit_probe(void *data, struct task_struct *p, bool group_dead)/' "$p/rss_monitor/rss_monitor.c"
# Build native symbol versions from the real one-argument callbacks.
sed -i '/^\/\* Typedef names come/,/^#else$/d; /typedef int (\*XR_FBT_FUNC)(void \*);/{n; /^#endif$/d;}' "$p/perf_actuator/perf_actuator.h"
sed -i '/^\/\* ThinLTO promoted/d; s/^struct miscdevice xr_fbt_device __asm__.* = {/static struct miscdevice xr_fbt_device = {/' "$p/perf_actuator/xr_fbt.c"
if grep -Eq 'fcrc|__GENKSYMS__|\.llvm\.' "$p"/perf_actuator/*.[ch]; then exit 1; fi
grep -Fq 'int pfx##_hash_add(uid_t uid);' "$p/millet_core/millet_core.c" || sed -i '/^#define MILLET_UID_HASH(pfx)/a\
int pfx##_hash_add(uid_t uid); \\\nint pfx##_hash_del(uid_t uid); \\\nint pfx##_hash_find(uid_t uid); \\\nint pfx##_hash_find_and_clear(uid_t uid); \\\nvoid pfx##_hash_clear(void); \\\nvoid pfx##_hash_show(struct seq_file *m, char *sep); \\' "$p/millet_core/millet_core.c"
# Derive symbol versions from the actual dada signatures, not stock 6.6 CRC pads.
plat=$p/plat_common
sed -i '/^#include <linux\/sched.h>/a #include <linux/plist.h>' "$plat/plat_common.h"
sed -i '/^\/\* GENKSYMS-ONLY pad/,/^#endif/d' "$plat/plat_common.h"
sed -Ei 's/[[:space:]]*GKPAD\(fcrc[[:alnum:]_]+\)//g' "$plat"/{plat_common.c,plat_wrappers.h}
if grep -Eq 'GKPAD|__GENKSYMS__|fcrc' "$plat"/*.[ch]; then exit 1; fi
sed -Ei '/^[a-z].* (plat_[a-zA-Z0-9_]+|register_plat_func|unregister_plat_func)\(.*\)$/ {h;s/$/;/p;x;}' "$plat"/{plat_common.c,plat_wrappers.h}
sed -i 's/^int millet_can_attach(/static int millet_can_attach(/' "$root/reconstructed/millet_oem_cgroup/millet_oem_cgroup.c"
# Keep the Millet providers and consumers in one modpost pass.
cat > "$root/Kbuild" <<'EOF'
obj-m += ported/bootinfo/bootinfo.o ported/dynamic_readahead/dynamic_readahead.o
obj-m += ported/plat_common/plat_common.o reconstructed/millet_oem_cgroup/millet_oem_cgroup.o
obj-m += ported/mi_wmark/mi_wmark.o perf_actuator.o
perf_actuator-y := ported/perf_actuator/pa_main.o ported/perf_actuator/xr_fbt.o
obj-m += ported/millet_core/millet_core.o ported/millet_pkg/millet_pkg.o
obj-m += ported/millet_hs/millet_hs.o ported/millet_sig/millet_sig.o
obj-m += ported/rss_monitor/rss_monitor.o
obj-m += reconstructed/scene_swappiness/scene_swappiness.o
obj-m += reconstructed/cameralog/cameralog.o
obj-m += miicmpfilter.o
miicmpfilter-y := ported/miicmpfilter/miicmpfilter_core.o ported/miicmpfilter/miicmpfilter_nl.o
EOF
# Replace the stock fixed-offset ICMP parser, which reads beyond truncated skbs.
sed -i '/^static char unreached_ip\[/,/^}/d' "$p/miicmpfilter/miicmpfilter_core.c"
grep -q '#include "dada_icmp.h"' "$p/miicmpfilter/miicmpfilter_core.c" || sed -i '/^static bool net_registered/a #include "dada_icmp.h"' "$p/miicmpfilter/miicmpfilter_core.c"
cp "$project/dada_icmp.h" "$p/miicmpfilter/"
bash "$project/prototypes.sh" "$p"/{millet_*,bootinfo,mi_wmark,rss_monitor,perf_actuator,miicmpfilter,dynamic_readahead}/*.c "$root"/reconstructed/{cameralog,scene_swappiness}/*.c
if [[ $2 == prepare ]]; then exit 0; fi
source scripts/env.sh
"${KMAKE[@]}" -k -j"$J" M="$root" modules
for name in plat_common millet_oem_cgroup bootinfo dynamic_readahead millet_core millet_pkg millet_hs millet_sig rss_monitor scene_swappiness cameralog miicmpfilter mi_wmark perf_actuator; do
    ko=$(find "$root" -type f -name "$name.ko")
    modinfo -F vermagic "$ko" | grep '^6\.18\.'
    cp "$ko" out/dada/
done
