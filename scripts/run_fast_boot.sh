#!/usr/bin/env bash
# Usage: run_fast_boot.sh [payload|kernel|shell|net]. RV32_BOOT_TOP=axi selects the
# AXI assembly (arbiter, AXI4-Lite bridge, AXI CLINT/PLIC) exported by
# `RV32_BOOT_TOP=axi python scripts/export_boot_rtl.py`; logs get an axi_ prefix.
set -euo pipefail
cd "$(dirname "$0")/.."
root_dir="$PWD"
mode="${1:-payload}"
top=rv32_native_soc;work=build/fast_boot;defines=();tag=""
if [[ "${RV32_BOOT_TOP:-native}" == axi ]]; then
  top=rv32_axi_soc;work=build/fast_boot_axi;defines=(-CFLAGS -DAXI_SOC);tag=axi_
fi
mkdir -p "$work"
cd "$work"
verilator --language 1364-2005 --cc --exe --build -j 2 -Wno-fatal --top-module "$top" \
  -CFLAGS '-O3 -march=native' "${defines[@]}" -MAKEFLAGS OPT_FAST=-O3 soc_generated.v "$root_dir/sim/boot_main.cpp" > "$root_dir/reports/${tag}fast_boot_build.log" 2>&1
prefix=${tag}fast_boot
sim_args=()
if [[ "$mode" == kernel ]]; then
  prefix=${tag}linux_boot;sim_args=(--kernel)
  cp "$root_dir/build/linux/Image" Image
elif [[ "$mode" == shell || "$mode" == net ]]; then
  prefix=${tag}linux_shell_boot;sim_args=(--shell)
  if [[ "$mode" == net ]]; then prefix=${tag}linux_net_boot;sim_args=(--net);fi
  cp "$root_dir/build/linux/Image" Image
  cp "$root_dir/build/software/rv32-zynq-initrd.dtb" rv32-zynq-initrd.dtb
  cp "$root_dir/build/rootfs/initramfs.cpio" initramfs.cpio
fi
set +e
"./obj_dir/V$top" "${sim_args[@]}" > "$root_dir/reports/$prefix.log" 2>&1
result=$?
cp console.log "$root_dir/reports/${prefix}_console.log"
tail -30 "$root_dir/reports/$prefix.log"
exit "$result"
