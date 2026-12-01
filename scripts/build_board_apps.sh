#!/usr/bin/env bash
# Programs for the board, built into build/board/apps (copied into the root
# filesystem by software/buildroot/post-build.sh) and build/board/armctl.elf:
#   rvbench   benchmark suite (software/bench/rvbench.c)
#   coremark  EEMBC CoreMark (Apache-2.0), fetched at a fixed tag and built
#             with its stock Linux port; its source is not in this repository
#   boardd    board daemon and dashboard server (software/boardd)
#   armctl    ARM board controller firmware (software/board/armctl.c)
# Needs the Buildroot musl toolchain (scripts/build_userland.sh once) and
# arm-none-eabi-gcc.
#   bash scripts/build_board_apps.sh
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
cd "$(dirname "$0")/.."
cache_dir="${RV32_LINUX_CACHE:-$HOME/.cache/quantv}"
cc="$cache_dir/buildroot-out/host/bin/riscv32-buildroot-linux-musl-gcc"
out=build/board/apps
mkdir -p "$out"

"$cc" -O2 -Wall -Wextra -o "$out/rvbench" software/bench/rvbench.c -lm
"$cc" -O2 -Wall -Wextra -o "$out/boardd" software/boardd/boardd.c

coremark="$cache_dir/coremark-v1.01"
if [[ ! -d "$coremark" ]]; then
  git -c advice.detachedHead=false clone -q --depth 1 --branch v1.01 https://github.com/eembc/coremark.git "$coremark"
fi
make -s -C "$coremark" PORT_DIR=linux CC="$cc" XCFLAGS="-O2" clean > /dev/null 2>&1 || true
make -s -C "$coremark" PORT_DIR=linux CC="$cc" XCFLAGS="-O2" compile > /dev/null
cp "$coremark/coremark.exe" "$out/coremark"
cp "$coremark/LICENSE.md" "$out/coremark-LICENSE.md"

arm-none-eabi-gcc -O2 -Wall -Wextra -mcpu=cortex-a9 -marm -mno-unaligned-access -ffreestanding -nostdlib \
  -T software/board/link.ld -o build/board/armctl.elf software/board/start.S software/board/armctl_vectors.S software/board/armctl.c -lgcc
ls -l "$out" build/board/armctl.elf
echo BOARD_APPS_PASS
