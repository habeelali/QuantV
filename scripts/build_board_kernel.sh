#!/usr/bin/env bash
# Board kernel: rv32_zynq_defconfig + rv32_zynq_board.config -> build/board/Image.
set -euo pipefail
cd "$(dirname "$0")/.."
cache_dir="${RV32_LINUX_CACHE:-$HOME/.cache/quantv}"
source_dir="$cache_dir/linux-6.12"
output_dir="$cache_dir/build-linux-6.12-board"
mkdir -p "$output_dir" build/board
cat software/linux/rv32_zynq_defconfig software/linux/rv32_zynq_board.config > "$output_dir/.config"
make -C "$source_dir" O="$output_dir" ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu- olddefconfig > reports/board_kernel_configure.log 2>&1
missing=0
while read -r line; do
  case "$line" in CONFIG_*=y)
    grep -qx "$line" "$output_dir/.config" || { echo "BOARD_KERNEL_CONFIG_MISSING $line"; missing=1; } ;;
  esac
done < software/linux/rv32_zynq_board.config
[[ $missing == 0 ]]
cp "$output_dir/.config" build/board/kernel.config
make -C "$source_dir" O="$output_dir" ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu- -j "${JOBS:-4}" Image > reports/board_kernel_build.log 2>&1
cp "$output_dir/arch/riscv/boot/Image" build/board/Image
ls -l build/board/Image
echo BOARD_KERNEL_BUILD_PASS
