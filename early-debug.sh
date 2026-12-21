#!/bin/bash
set -eu
config=$2/.config
cmdline=$(sed -n 's/^CONFIG_CMDLINE="\(.*\)"$/\1/p' "$config")
flags='earlycon ignore_loglevel initcall_debug panic=15 printk.always_kmsg_dump=1'
case "$cmdline" in
    *"$flags") ;;
    *bootconfig*) cmdline="$cmdline $flags" ;;
    *) echo 'Missing GKI bootconfig' >&2; exit 1 ;;
esac
bash "$1/scripts/config" --file "$config" --set-str CMDLINE "$cmdline" \
    --set-val PSTORE_DEFAULT_KMSG_BYTES 131072 --set-val PANIC_TIMEOUT 15
