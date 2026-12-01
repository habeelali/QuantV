#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/boot
for name in reset payload; do
  address=0x10000
  if [[ "$name" == payload ]]; then address=0x08400000; fi
  riscv64-unknown-elf-gcc -march=rv32ima -mabi=ilp32 -nostdlib -nostartfiles \
    -Wl,--no-relax -Wl,-Ttext="$address" software/tests/opensbi_$name.S -o build/boot/$name.elf
  riscv64-unknown-elf-objcopy -O binary -j .text build/boot/$name.elf build/boot/$name.bin
  riscv64-unknown-elf-objdump -d build/boot/$name.elf > reports/opensbi_${name}_disassembly.txt
done
