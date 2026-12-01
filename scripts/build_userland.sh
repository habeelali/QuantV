#!/usr/bin/env bash
# Buildroot userland (musl, BusyBox, Dropbear, X, fbvnc, rvstream) for the
# board: build/board/rootfs.cpio.gz. Uses software/buildroot as BR2_EXTERNAL.
set -euo pipefail
# WSL appends the Windows PATH (with spaces), which Buildroot rejects.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
# The build cache lives under /root, so it runs as root.
export FORCE_UNSAFE_CONFIGURE=1
cd "$(dirname "$0")/.."
root_dir="$PWD"
cache_dir="${RV32_LINUX_CACHE:-$HOME/.cache/quantv}"
br="$cache_dir/buildroot-2026.02.3"
out="$cache_dir/buildroot-out"
if [[ ! -d "$br" ]]; then
  (cd "$cache_dir" && wget -q https://buildroot.org/downloads/buildroot-2026.02.3.tar.xz)
  echo "5a59e7501b0b4ec52c41f4bfa79412320e0b37eae5f719605a258e8d0c6fc7fb  $cache_dir/buildroot-2026.02.3.tar.xz" | sha256sum -c
  tar -xJf "$cache_dir/buildroot-2026.02.3.tar.xz" -C "$cache_dir"
fi
mkdir -p "$out" build/board
make -C "$br" O="$out" BR2_EXTERNAL="$root_dir/software/buildroot" \
  BR2_DEFCONFIG="$root_dir/software/buildroot/rv32_zynq7010_defconfig" defconfig
# Local packages are copied once; force a fresh copy of them each build.
# target/ keeps files dropped from the overlay: remove retired init scripts.
make -C "$out" fbvnc-dirclean rvstream-dirclean > /dev/null
rm -f "$out/target/etc/init.d/S60fbvnc" "$out/target/etc/init.d/S70xdesktop"
if ! make -C "$out" > reports/userland_build.log 2>&1; then
  tail -40 reports/userland_build.log; exit 1
fi
cp "$out/images/rootfs.cpio.gz" build/board/rootfs.cpio.gz
ls -l build/board/rootfs.cpio.gz
echo USERLAND_BUILD_PASS
