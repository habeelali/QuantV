#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/privilege
for name in privilege pmp atomic_trap sv32 interrupts; do
  riscv64-unknown-elf-gcc -march=rv32ima -mabi=ilp32 -nostdlib -nostartfiles -static -Wl,--no-relax \
    -Tverification/upstream/link.ld "software/tests/$name.S" -o "build/privilege/$name.elf"
  riscv64-unknown-elf-objcopy -O binary -j .text "build/privilege/$name.elf" "build/privilege/$name.text.bin"
  riscv64-unknown-elf-objcopy -O binary -j .data "build/privilege/$name.elf" "build/privilege/$name.data.bin"
  riscv64-unknown-elf-objdump -d "build/privilege/$name.elf" > "reports/${name}_disassembly.txt"
done

riscv64-unknown-elf-gcc -DBOARD_BD -march=rv32ima -mabi=ilp32 -nostdlib -nostartfiles -static -Wl,--no-relax \
  -Tverification/upstream/link.ld software/tests/interrupts.S -o build/privilege/interrupts_bd.elf
riscv64-unknown-elf-objcopy -O binary -j .text build/privilege/interrupts_bd.elf build/privilege/interrupts_bd.text.bin
riscv64-unknown-elf-objdump -d build/privilege/interrupts_bd.elf > reports/interrupts_bd_disassembly.txt
riscv64-unknown-elf-nm build/privilege/interrupts_bd.elf > build/privilege/interrupts_bd.symbols
