# Verification

Everything here runs in GHDL except the unit benches, which use Vivado's
simulator. The scripts write logs and JSON
summaries to `reports/`; the copies in `results/` are from the final runs.

## Instruction regression (`scripts/run_tests.py`)

`sim/tb_core.vhd` runs a program on the QuantV core and checks its stores and final
register state against `scripts/reference.py`, a small RV32IMA model written
for this project. The programs come from three places:

- directed tests and fixed-seed random programs from `scripts/gen_tests.py`,
  covering the ALU, branches, loads and stores, M, A, traps, self-modifying
  code with FENCE.I and a case that once broke the background load slot
- riscv-tests RV32UI/UM/UA bodies, built by `scripts/build_upstream.sh` with
  the environment in `verification/upstream`
- fault cases: misaligned and access-faulting fetches, loads, stores and AMOs,
  illegal encodings, ECALL

That is 91 programs. Each runs on the native bus and on AXI, so a full run is
182 cases, and with `--cache` (caches in front of the bus) another 182.
`--no-predict` turns the branch predictor off. The bench also checks the order
in which instructions retire against the reference.

## Privileged firmware (`scripts/run_privilege.py`)

Four bare-metal programs in `software/tests/`, built by
`scripts/build_privilege.sh`:

- `privilege.S`: M/S/U trap entry and return, delegation, CSR access rules,
  WFI and the counters
- `pmp.S`: TOR, NA4 and NAPOT regions, execute deny, MPRV and locked entries
- `atomic_trap.S`: faulting LR, SC and AMO accesses
- `sv32.S`: page walks, megapages, permission checks, A/D updates, SUM, MXR
  and SFENCE.VMA

Each case runs in four GHDL configurations (native/AXI, with and without the
cache). `--mmu` enables Sv32.
Without `--no-xsim` the script repeats the cached AXI case in Vivado's
simulator.

## Unit benches (`scripts/run_units.py`, Vivado simulator)

`sim/tb_predictor.vhd`, `tb_cache.vhd`, `tb_muldiv.vhd`, `tb_atomic.vhd`,
`tb_csr.vhd`, `tb_pmp.vhd`, `tb_mmu.vhd`, `tb_eth.vhd` and `tb_fb_stream.vhd`
test single blocks against models written into the benches. The cache bench,
for example, does 981 random transactions against a memory model, and the PMP
bench checks 40,349 address and permission combinations.
`scripts/run_interrupts.py` covers the CLINT and PLIC registers and interrupt
delivery into the core, in GHDL and then in Vivado's simulator.

`scripts/check_fence_mutation.py` disconnects the FENCE.I invalidate and
checks that the self-modifying code test then fails, to make sure that test
can catch the bug it is meant for.

## Linux in simulation

`scripts/export_boot_rtl.py` converts the SoC to Verilog with GHDL's synthesis
front end, and `scripts/run_fast_boot.sh` builds it with Verilator and
`sim/boot_main.cpp`, which models DDR, the UART and the Ethernet peer. Modes:

- `payload`: OpenSBI hands off to a small S-mode payload
- `shell`: Linux with an initramfs reaches BusyBox and runs a command typed
  into the UART
- `net`: as `shell`, then brings up eth0 and pings the modeled peer

`RV32_BOOT_TOP=axi` builds the AXI SoC instead of the native one. A shell run
takes about 42 million instructions. `results/linux/` has the console output
of an AXI run (made before the store buffer was added).

## On the board

`software/bench/rvbench.c` is the benchmark behind the tables in the README
and the datasheet. `scripts/build_board_apps.sh` builds it with CoreMark and
the board software, and the Buildroot post-build step installs them, so
`rvbench` is on the board's path. The CoreMark logs are in `results/coremark/`. The interrupt bug described in
`architecture.md` was found on the board by reading the kernel's memory over
JTAG while it was stuck: the init task's saved stack showed it waiting in
`down_write()`, and the semaphore had its writer bit set with no owner.
