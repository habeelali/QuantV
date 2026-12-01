#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/software
dtc -I dts -O dtb -o build/software/rv32-zynq.dtb software/dts/rv32-zynq.dts 2>&1 | tee reports/dtb_build.log
dtc -I dtb -O dts -o build/software/rv32-zynq.roundtrip.dts build/software/rv32-zynq.dtb
sha256sum build/software/rv32-zynq.dtb > reports/dtb_sha256.txt
echo 'DTB_BUILD_PASS; syntax/roundtrip only, not dt-schema or boot validation' | tee -a reports/dtb_build.log
