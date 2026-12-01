"""Split the Linux boot images into the non-zero pieces JTAG has to write.

The ARM helper (software/board/ddr_clear.c) zeroes the RISC-V DDR window first,
so only non-zero 4 KB runs of each image are written. Writes build/board/load/
segment files and build/board/load/segments.tcl (a Tcl list of
{address file bytes} for scripts/board_boot_linux.tcl), using the simulation's
memory map (sim/boot_main.cpp): OpenSBI 0x08000000, Image 0x08400000,
initramfs 0x0D000000, DTB 0x0E000000.
"""
import hashlib, pathlib, zipfile

root = pathlib.Path(__file__).resolve().parents[1]
def first(*paths):
    # Board artifacts (build_board_kernel.sh, build_userland.sh) when present.
    return next((root / p for p in paths if (root / p).exists()), root / paths[-1])


images = [
    ('opensbi', 0x08000000, root / 'build/opensbi/platform/generic/firmware/fw_jump.bin'),
    ('kernel', 0x08400000, first('build/board/Image', 'build/linux/Image')),
    ('initramfs', 0x0D000000, first('build/board/rootfs.cpio.gz', 'build/rootfs/initramfs.cpio')),
    ('dtb', 0x0E000000, root / 'build/board/rv32-zynq-board.dtb'),
]
PAGE = 4096
out = root / 'build/board/load'
out.mkdir(parents=True, exist_ok=True)
for old in out.glob('*.bin'):
    old.unlink()
lines, total = [], 0
for name, base, path in images:
    data = path.read_bytes()
    data += b'\0' * (-len(data) % 4)
    pages = [i for i in range(0, len(data), PAGE) if any(data[i:i + PAGE])]
    runs = []
    for p in pages:
        if runs and runs[-1][1] == p:
            runs[-1][1] = min(p + PAGE, len(data))
        else:
            runs.append([p, min(p + PAGE, len(data))])
    for k, (a, b) in enumerate(runs):
        seg = out / f'{name}_{k:02d}.bin'
        seg.write_bytes(data[a:b])
        lines.append(f'{{0x{base + a:08x} {seg.relative_to(root).as_posix()} {b - a}}}')
        total += b - a
    print(f'{name:9s} {path.relative_to(root).as_posix()} 0x{base:08x} {len(data):9d} bytes, {len(runs)} runs, '
          f'{sum(b - a for a, b in runs)} non-zero, sha256 {hashlib.sha256(data).hexdigest()[:16]}')
(out / 'segments.tcl').write_text('set segments {\n' + '\n'.join(lines) + '\n}\n')
# ps7_init.tcl of the board build, for the PS setup in board_boot_linux.tcl.
(root / 'build/board/ps7_init.tcl').write_bytes(
    zipfile.ZipFile(root / 'build/board/riscv_soc.xsa').read('ps7_init.tcl'))
print(f'BOARD_IMAGES {len(lines)} segments, {total} bytes to write over JTAG')
