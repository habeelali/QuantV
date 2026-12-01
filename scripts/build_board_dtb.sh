#!/usr/bin/env bash
# Zynq-7010 board DTB (PS UART console through OpenSBI) with the initramfs window
# used by scripts/board_boot_linux.tcl: initrd at 0x0d000000, DTB at 0x0e000000.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/board
dtc -I dts -O dtb -o build/board/rv32-zynq-board.dtb software/dts/rv32-zynq-board.dts
initrd=build/board/rootfs.cpio.gz
[[ -f $initrd ]] || initrd=build/rootfs/initramfs.cpio
size=$(stat -c %s "$initrd")
end=$(printf '%x' "$((0x0d000000+size))")
fdtput -t x build/board/rv32-zynq-board.dtb /chosen linux,initrd-start 0d000000
fdtput -t x build/board/rv32-zynq-board.dtb /chosen linux,initrd-end "$end"
echo "BOARD_DTB_PASS $initrd at 0x0d000000-0x$end"
