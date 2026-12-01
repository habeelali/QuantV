#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
revision=3df703cd52d5f0d8224e3c50bf03c6cb70efff98
if [[ ! -d third_party/riscv-tests/.git ]]; then
  git clone --no-checkout https://github.com/riscv-software-src/riscv-tests.git third_party/riscv-tests
  git -C third_party/riscv-tests checkout --detach "$revision"
fi
test "$(git -C third_party/riscv-tests rev-parse HEAD)" = "$revision" || { echo 'Unexpected upstream revision'; exit 1; }
mkdir -p build/upstream
cc=${RISCV_CC:-riscv64-unknown-elf-gcc}
objcopy=${RISCV_OBJCOPY:-riscv64-unknown-elf-objcopy}
"$cc" --version > reports/upstream_toolchain.txt
for src in third_party/riscv-tests/isa/rv32ui/*.S third_party/riscv-tests/isa/rv32um/*.S third_party/riscv-tests/isa/rv32ua/*.S; do
  name=$(basename "$src" .S)
  # Misaligned-data EEI emulation is outside this development core.
  case "$name" in ma_data) continue;; esac
  "$cc" -march=rv32ima -mabi=ilp32 -nostdlib -nostartfiles -static -Wl,--no-relax \
    -Iverification/upstream -Ithird_party/riscv-tests/isa/macros/scalar \
    -Tverification/upstream/link.ld "$src" -o "build/upstream/$name.elf"
  "$objcopy" -O binary -j .text "build/upstream/$name.elf" "build/upstream/$name.text.bin"
  "$objcopy" -O binary -j .data "build/upstream/$name.elf" "build/upstream/$name.data.bin"
done
python3 scripts/import_upstream.py
