#!/usr/bin/env bash
# Build only: no RTL/hardware boot compatibility is implied by this artifact.
set -euo pipefail
cd "$(dirname "$0")/.."
root_dir="$PWD"
source_dir="$root_dir/third_party/opensbi"
output_dir="$root_dir/build/opensbi"
revision=bd613dd92113f683052acfb23d9dc8ba60029e0a
mkdir -p "$root_dir/reports" "$root_dir/third_party" "$output_dir"
rm -f "$root_dir/reports/opensbi_build.json"
if [[ ! -d "$source_dir/.git" ]]; then
  git -c core.autocrlf=false clone --depth 1 --branch v1.6 \
    https://github.com/riscv-software-src/opensbi.git "$source_dir"
fi
[[ "$(git -C "$source_dir" rev-parse HEAD)" == "$revision" ]] || {
  echo "OpenSBI checkout must match pinned revision $revision" >&2; exit 1;
}
git -C "$source_dir" diff --quiet
git -C "$source_dir" diff --cached --quiet
tool_prefix="${CROSS_COMPILE:-riscv64-linux-gnu-}"
# GCC 10's ISA 2.2 spelling includes CSR/fence.i in I; newer tools require
# explicit Zicsr/Zifencei, selected by an actual compiler/assembler probe.
isa=rv32ima_zicsr_zifencei
if ! printf 'csrr a0, mstatus\nfence.i\n' | "${tool_prefix}gcc" -march="$isa" -mabi=ilp32 -x assembler -c -o "$output_dir/isa-probe.o" - 2>"$output_dir/isa-probe.log"; then
  isa=rv32ima
  printf 'csrr a0, mstatus\nfence.i\n' | "${tool_prefix}gcc" -march="$isa" -mabi=ilp32 -x assembler -c -o "$output_dir/isa-probe.o" -
fi
printf 'OpenSBI %s ISA=%s compiler=%s\n' "$revision" "$isa" "$tool_prefix" | tee -a "$root_dir/reports/opensbi_build.log"
make -C "$source_dir" -j "${JOBS:-4}" O="$output_dir" PLATFORM=generic \
  CROSS_COMPILE="$tool_prefix" PLATFORM_RISCV_XLEN=32 PLATFORM_RISCV_ABI=ilp32 \
  PLATFORM_RISCV_ISA="$isa" FW_TEXT_START=0x08000000 \
  FW_JUMP_ADDR=0x08400000 FW_JUMP_FDT_ADDR=0x0e000000 \
  FW_DYNAMIC=n FW_PAYLOAD=n FW_JUMP=y 2>&1 | tee -a "$root_dir/reports/opensbi_build.log"
firmware="$output_dir/platform/generic/firmware/fw_jump"
"${tool_prefix}readelf" -h -A "$firmware.elf" > "$root_dir/reports/opensbi_elf.txt"
"${tool_prefix}size" "$firmware.elf" >> "$root_dir/reports/opensbi_elf.txt"
"${tool_prefix}objdump" -d "$firmware.elf" > "$root_dir/reports/opensbi_disassembly.txt"
python3 - "$root_dir" "$revision" "$isa" "$tool_prefix" <<'PY'
import hashlib,json,pathlib,struct,subprocess,sys
root=pathlib.Path(sys.argv[1]);elf=root/'build/opensbi/platform/generic/firmware/fw_jump.elf'
header=elf.read_bytes()
assert header[4:6]==bytes([1,1]), 'Firmware must be little-endian ELF32'
assert struct.unpack_from('<H',header,18)[0]==243, 'Firmware must target RISC-V'
assert struct.unpack_from('<I',header,24)[0]==0x08000000, 'Wrong firmware entry'
assert struct.unpack_from('<I',header,36)[0]&7==0, 'No RVC or hard-float ABI allowed'
assert elf.with_suffix('.bin').stat().st_size<0x400000, 'Firmware overlaps payload'
info=dict(status='BUILD_PASS_NOT_EXECUTED',source_url='https://github.com/riscv-software-src/opensbi',
          tag='v1.6',commit=sys.argv[2],isa=sys.argv[3],abi='ilp32',
          compiler=subprocess.check_output([sys.argv[4]+'gcc','--version'],text=True).splitlines()[0],
          fw_text_start='0x08000000',next_stage='0x08400000',dtb='0x0e000000',
          sha256={p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in [elf,elf.with_suffix('.bin')]},
          limits=['Not executed on RTL or hardware','CLINT/PLIC and matching DTB still required','No Linux image built'])
(root/'reports/opensbi_build.json').write_text(json.dumps(info,indent=2)+'\n')
print('OPENSBI_BUILD_PASS_NOT_EXECUTED')
PY
