"""Boot BRAM image for the Zynq-7010 board variant (RV32_HW_BRINGUP=1).

The RISC-V leaves reset at 0x00010000 and jumps to OpenSBI fw_jump at
0x08000000 with a0 = hart 0 and a1 = the DTB at 0x0E000000, the handoff the
simulation uses (build/fast_boot*/reset.bin). The images are loaded into DDR
over JTAG while the PL is held in reset (scripts/board_boot_linux.tcl).
"""
import pathlib

root = pathlib.Path(__file__).resolve().parents[1]
words = [
    0x00000513,  # addi a0, zero, 0
    0x0E0005B7,  # lui  a1, 0x0e000
    0x080002B7,  # lui  t0, 0x08000
    0x00028067,  # jalr zero, 0(t0)
]
out = root / 'build' / 'board' / 'linux_boot.coe'
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text('memory_initialization_radix=16;\nmemory_initialization_vector=\n' +
               ',\n'.join(f'{w:08x}' for w in words) + ';\n')
print(f'BOARD_BOOT_COE {out}')
