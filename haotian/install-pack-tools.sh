#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Install Android image repacking tools into ~/host-tools/bin for CI caching.
set -euo pipefail

T=$HOME/host-tools
mkdir -p "$T/bin"

sudo apt-get install -y -qq autoconf automake libtool pkg-config \
  libselinux1-dev liblz4-dev libzstd-dev uuid-dev

# erofs-utils with --file-contexts (Ubuntu's stock mkfs.erofs may omit it)
if [ ! -x "$T/bin/mkfs.erofs" ] || ! "$T/bin/mkfs.erofs" --help 2>&1 | grep -q -- '--file-contexts'; then
  rm -rf /tmp/erofs-utils
  git clone -q --depth 1 --branch v1.8.5 \
    https://git.kernel.org/pub/scm/linux/kernel/git/xiang/erofs-utils.git /tmp/erofs-utils
  (
    cd /tmp/erofs-utils
    ./autogen.sh
    ./configure --prefix="$T" --with-selinux --enable-lz4 --enable-zstd
    make -j"$(nproc)"
    make install
  )
  rm -rf /tmp/erofs-utils
fi

# mkbootimg / unpack_bootimg / avbtool from LineageOS mirrors (fast on GitHub Actions)
if [ ! -x "$T/bin/mkbootimg" ]; then
  curl -fsSL https://raw.githubusercontent.com/LineageOS/android_system_tools_mkbootimg/lineage-22.2/mkbootimg.py \
    -o "$T/bin/mkbootimg"
  chmod +x "$T/bin/mkbootimg"
fi
if [ ! -x "$T/bin/unpack_bootimg" ]; then
  curl -fsSL https://raw.githubusercontent.com/LineageOS/android_system_tools_mkbootimg/lineage-22.2/unpack_bootimg.py \
    -o "$T/bin/unpack_bootimg"
  chmod +x "$T/bin/unpack_bootimg"
fi
if [ ! -x "$T/bin/avbtool" ]; then
  curl -fsSL https://raw.githubusercontent.com/LineageOS/android_external_avb/lineage-22.2/avbtool.py \
    -o "$T/bin/avbtool"
  chmod +x "$T/bin/avbtool"
fi

if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$T/bin" >> "$GITHUB_PATH"
fi
export PATH="$T/bin:$PATH"

mkfs.erofs --help 2>&1 | grep -q -- '--file-contexts'
mkbootimg --help > /dev/null
unpack_bootimg --help > /dev/null
avbtool version
