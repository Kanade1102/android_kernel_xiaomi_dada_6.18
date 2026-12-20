#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -eo pipefail
cd port
source scripts/env.sh
mkdir -p out/dada
soc_autoconf "$ROOT/out/dada/sun.h"
syms="$S/Module.symvers"
for driver in xiaomi o2; do
    dir="$ROOT/../xiaomi/xiaomi/touch-driver/$driver"
    "${KMAKE[@]}" -j"$J" M="$dir" CONFIG_ARCH_SUN=y CONFIG_TRUSTED_TOUCH=1 \
        KBUILD_EXTRA_SYMBOLS="$syms" NOSTDINC_FLAGS="-nostdinc -I$S/include -I$S/include/uapi" \
        KCFLAGS="-include $ROOT/out/dada/sun.h -Wno-error" modules
    cp "$dir"/*.ko out/dada/
    syms="$syms $dir/Module.symvers"
done
for mod in xiaomi_touch synaptics_tcm2; do
    modinfo -F vermagic "out/dada/$mod.ko" | grep '^6\.18\.'
done
