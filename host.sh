#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Adapted from palazik/op13_kernel_6.18 .github/workflows/build.yml, ddd6fdf7.
set -e
# LLVM 22 from apt.llvm.org: the major Android built android17-6.18 with (its pinned
# clang-r584948c is 22.0.1; the LTS branch moved to r596125, build.config.constants -- the
# kernel builds with either, and every module is ours); Ubuntu 24.04 only has up to 19, and
# googlesource serves the r584948c archive too slowly for every run (a54c64a)
curl -fsSL https://apt.llvm.org/llvm-snapshot.gpg.key | sudo tee /etc/apt/trusted.gpg.d/apt.llvm.org.asc > /dev/null
echo "deb https://apt.llvm.org/noble/ llvm-toolchain-noble-22 main" | sudo tee /etc/apt/sources.list.d/llvm-22.list > /dev/null
sudo apt-get update -qq
sudo apt-get install -y -qq bc bison flex libssl-dev libelf-dev libdw-dev zlib1g-dev cmake cpio lz4 zstd \
  ccache kmod python3 libclang-22-dev clang-22 lld-22 llvm-22 zip unzip qemu-user-static
/usr/lib/llvm-22/bin/clang --version | head -1
# pahole (the kernel's BTF): Ubuntu 24.04's 1.25 stops at 4096 per-CPU variables and writes
# BTF 6.18's resolve_btfids refuses ("load BTF from vmlinux.unstripped: Invalid argument",
# run 45375007648); 1.30 from its release tag
# (pahole and bindgen are kept in ~/host-tools between runs: built once, not every time)
T=$HOME/host-tools
if [ ! -x "$T/bin/pahole" ]; then
  git clone -q --depth 1 --branch v1.30 --recurse-submodules --shallow-submodules \
    https://github.com/acmel/dwarves /tmp/dwarves
  cmake -S /tmp/dwarves -B /tmp/dwarves/build -DCMAKE_BUILD_TYPE=Release -D__LIB=lib \
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_INSTALL_PREFIX="$T" > /dev/null
  make -C /tmp/dwarves/build -j"$(nproc)" > /dev/null
  make -C /tmp/dwarves/build install > /dev/null
fi
echo "$T/bin" >> "$GITHUB_PATH"
export PATH=$T/bin:$PATH
pahole --version
# Rust (CONFIG_RUST, as gki_defconfig: Android's ashmem is a Rust driver in 6.18, and the
# Rust binder module): rustc 1.91.1 as build.config.constants pins (RUSTC_VERSION), with
# the standard library's source, and bindgen on clang 22's libclang
rustup toolchain install 1.91.1 --profile minimal --component rust-src --component rustfmt > /dev/null
rustup default 1.91.1
# bindgen 0.71+ (6.18's rust/bindgen_parameters uses --with-attribute-custom-enum; Ubuntu's
# 0.66.1 refused it, run 45406978150)
[ -x "$T/bin/bindgen" ] || cargo install -q bindgen-cli --version 0.72.1 --locked --root "$T"
echo "LIBCLANG_PATH=/usr/lib/llvm-22/lib" >> "$GITHUB_ENV"
rustc --version; bindgen --version

