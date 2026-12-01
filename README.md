# QuantV

QuantV is a 32-bit RISC-V processor core written in VHDL. It executes out of
order, implements RV32IMA with machine, supervisor and user modes, Sv32
virtual memory and PMP, and runs an unmodified Linux 6.12 kernel. This
repository has the core, a small SoC around it, the tests, and everything
needed to boot Linux on a Zynq-7010 board (the EBAZ4205), where it runs at
50 MHz in the programmable logic.

The datasheet is `docs/quantv-datasheet.pdf` (source:
`docs/datasheet.html`). `docs/ooo_datapath.html` is an interactive datapath
diagram that opens in a browser and exports SVG and PNG.

## The core

`rtl/rv32_ooo_core.vhd` fetches, renames and commits one instruction per
cycle. It renames through an 8-entry reorder buffer and issues from a 4-entry
issue queue to three units: ALU, multiply/divide and load/store. Loads run
ahead of older stores once the addresses are known not to overlap. Stores go
into a 4-entry store buffer as soon as their address and data are ready and
are written to the cache after they commit. Traps are taken at commit, so
exceptions and interrupts are precise.

The SoC (`rtl/rv32_axi_soc.vhd` and the Vivado block design built by
`scripts/create_project.tcl`) adds 8 KiB instruction and data caches with
32-byte lines, a write-combining buffer in the data cache, an AXI4 master with
8-beat bursts and posted writes, CLINT, PLIC, a 16550 UART, an Ethernet MAC
and a 64-entry branch target buffer.

On the board the Zynq's ARM core runs a small bare-metal controller next to
it. It measures the RISC-V clock, can reboot the RISC-V without JTAG, and
feeds a status dashboard that the RISC-V serves over HTTP.

## Results

CoreMark 1.0, run under Linux on the board with GCC 14.3.0 and `-O2`:

| | |
|---|---|
| CoreMark | 73.62 |
| CoreMark/MHz | 1.47 |

The performance and validation logs are in `results/coremark/`.

Measured with `software/bench/rvbench.c` (full output in
`results/benchmarks/3_rvbench.txt`):

| Test | Result |
|---|---|
| dependent add | 1.06 cycles |
| dependent mul | 4.37 cycles |
| divu, 32-bit dividend | 38.1 cycles |
| branch mispredict penalty | about 6 cycles |
| load, L1 hit | 3.1 cycles |
| load, DDR3 (4 MiB working set) | 55 cycles |
| read bandwidth, DDR3 | 30.0 MB/s |
| memset, DDR3 | 46.0 MB/s |
| memcpy, DDR3 | 12.6 MB/s |
| Linux system call | 48.9 us |

The whole board design uses 15,102 of 17,600 LUTs, 8,245 flip-flops, 11 BRAM
tiles and 4 DSPs, and meets timing at 50 MHz with 0.391 ns of setup slack.
The core alone is 11,046 LUTs and 4,704 flip-flops. Reports are in
`results/fpga/`.

Tests, all passing (`results/regression/`, `results/privilege/`,
`results/units/`):

- 91 directed, random and riscv-tests RV32 programs, each on the native bus
  and on AXI, with and without caches (364 runs)
- privilege, PMP, atomic-trap and Sv32 firmware tests
- unit benches for the predictor, caches, multiply/divide, atomics, CSR file,
  PMP, MMU and Ethernet MAC, an interrupt bench for the CLINT and PLIC, and a
  mutation check for the FENCE.I test

A Verilator model of the whole SoC boots Linux to the shell;
`results/linux/` has a console log.

## Layout

```
rtl/            VHDL for the core, caches, bus, interrupt controllers, MAC
sim/            VHDL testbenches, Verilator harness for Linux boots
verification/   environment for the riscv-tests suite
scripts/        test runners, Vivado flow, Linux/firmware builds, JTAG loader
constraints/    timing and pin constraints for the EBAZ4205
software/       device trees, kernel config, Buildroot tree, tests, benchmark,
                ARM board controller, dashboard server
bitstream/      prebuilt board bitstream and .xsa
third_party/    PS7 preset for the EBAZ4205 (MIT, see its LICENSE)
results/        saved test, benchmark and implementation results
docs/           datasheet, design notes, test notes, board notes, IO map
```

## Tools

- Vivado 2024.2 for synthesis and the block design (XC7Z010-CLG400-1)
- GHDL with VHDL-2008 support for the testbenches
- a `riscv64-unknown-elf-gcc` with rv32ima/ilp32 multilib for tests and firmware
- `riscv64-linux-gnu-gcc`, Buildroot and `dtc` for the Linux images
- `arm-none-eabi-gcc` for the ARM board controller
- Verilator for the full-system Linux simulation

The shell scripts were written for Ubuntu 22.04 under WSL. The Python scripts
run on Windows or Linux and look for `ghdl` on `PATH` or in `GHDL`.

## Running the tests

```
python scripts/run_tests.py --sim ghdl --suite all
python scripts/run_tests.py --sim ghdl --suite all --cache
python scripts/run_privilege.py --no-xsim --case privilege
python scripts/run_privilege.py --no-xsim --mmu --case sv32
python scripts/run_interrupts.py
python scripts/check_fence_mutation.py
python scripts/run_units.py
```

`run_units.py` and the second half of `run_interrupts.py` use Vivado's
simulator (`xvhdl`/`xsim`) rather than GHDL.

`bash scripts/build_upstream.sh` fetches and builds riscv-tests first, and
`bash scripts/build_privilege.sh` builds the firmware tests. Without
`--no-xsim`, the privilege runner also repeats each case in Vivado's simulator,
which is much slower. Don't run two `run_privilege.py` at once; they share a
fixture directory.

Linux in simulation (needs the kernel from `scripts/build_linux.sh`):

```
RV32_BOOT_TOP=axi python scripts/export_boot_rtl.py
RV32_BOOT_TOP=axi bash scripts/run_fast_boot.sh shell
```

## Building for the board

```
python scripts/make_bd_wrappers.py
set RV32_HW_BRINGUP=1
vivado -mode batch -source scripts/create_project.tcl
vivado -mode batch -source scripts/synth.tcl
vivado -mode batch -source scripts/implement.tcl
vivado -mode batch -source scripts/bitstream.tcl
```

The Linux images come from `scripts/build_board_kernel.sh`,
`scripts/build_userland.sh` and `scripts/build_board_dtb.sh`;
`scripts/build_board_apps.sh` builds the board programs that go into the root
filesystem (see `docs/board.md` for the order), and `scripts/prepare_board_images.py` packs
them for loading. Then `xsdb scripts/board_boot_linux.tcl` programs the FPGA,
loads everything into DDR and starts the ARM board controller, which starts
the RISC-V. Nothing is written to flash. `docs/board.md` covers the board
setup, the console, the network and the dashboard.

## Limits

There is one hart, single issue, no compressed or floating-point
instructions, and no debug module. Caches are direct mapped and the data
cache is write-through. There is no store-to-load forwarding and no
return-address stack. Loading over JTAG takes about ten minutes because of
the cable used here (an ESP32-S3 running an XVC server, about 31 KB/s); SD
card boot is not done yet.
