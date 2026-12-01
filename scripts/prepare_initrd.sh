#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/build_dtb.sh
cp build/software/rv32-zynq.dtb build/software/rv32-zynq-initrd.dtb
size=$(stat -c %s build/rootfs/initramfs.cpio)
end=$(printf '%x' "$((0x0d000000+size))")
fdtput -t x build/software/rv32-zynq-initrd.dtb /chosen linux,initrd-start 0d000000
fdtput -t x build/software/rv32-zynq-initrd.dtb /chosen linux,initrd-end "$end"
cp build/software/rv32-zynq-initrd.dtb build/fast_boot/rv32-zynq-initrd.dtb
cp build/rootfs/initramfs.cpio build/fast_boot/initramfs.cpio
cp build/linux/Image build/fast_boot/Image
echo INITRD_PREPARED
