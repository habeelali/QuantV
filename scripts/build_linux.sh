#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
root_dir="$PWD"
cache_dir="${RV32_LINUX_CACHE:-$HOME/.cache/quantv}"
source_dir="$cache_dir/linux-6.12"
output_dir="$cache_dir/build-linux-6.12"
mkdir -p "$output_dir" build/linux
cp software/linux/rv32_zynq_defconfig "$output_dir/.config"
make -C "$source_dir" O="$output_dir" ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu- olddefconfig 2>&1 | tee reports/kernel_configure.log
grep -q '^CONFIG_ARCH_RV32I=y' "$output_dir/.config"
if grep -Eq '^CONFIG_(64BIT|RISCV_ISA_C|FPU)=y' "$output_dir/.config"; then
  echo 'Unsupported 64-bit/compressed/FPU configuration' >&2;exit 1
fi
cp "$output_dir/.config" build/linux/config
make -C "$source_dir" O="$output_dir" ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu- -j "${JOBS:-2}" Image 2>&1 | tee reports/kernel_build.log
cp "$output_dir/arch/riscv/boot/Image" build/linux/Image
cp "$output_dir/vmlinux" build/linux/vmlinux
riscv64-linux-gnu-readelf -h build/linux/vmlinux > reports/kernel_elf.txt
sha256sum build/linux/Image build/linux/config > reports/kernel_sha256.txt
echo 'KERNEL_BUILD_PASS; execution not yet verified' | tee -a reports/kernel_build.log
