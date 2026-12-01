# Running on the EBAZ4205

The EBAZ4205 is a Zynq-7010 board (XC7Z010-1CLG400) with 256 MiB of DDR3, an
IP101GA Ethernet PHY wired to PL pins, a micro-SD slot and a UART header. It
was sold as a mining controller and is cheap second hand. `ebaz4205-io.html`
in this folder lists every pin used here, with the PS settings and memory map.

## What the design uses

- PS DDR3, through S_AXI_HP0. The PS7 preset (DDR3 at 533 MHz with MT41K128M16
  JT-125 timings) comes from the KeitetsuWorks EBAZ4205 project, in
  `third_party/ebaz4205-keitetsu`. `scripts/compare_ps7_init.py` checks that
  the generated `ps7_init.tcl` matches it.
- PS UART1 on J7 (MIO24/25) as the console, at 115200 8N1. The RISC-V reaches
  it through S_AXI_GP0, and its interrupt goes to PLIC source 3.
- the Ethernet PHY over MII on PL bank 34 (`constraints/ethernet.xdc`). Boards
  without the 25 MHz crystal Y3 get the PHY clock from PS FCLK3 on pin U18.
- a 16550 UART on the DATA1 header (TX A20, RX H16) and the red LED (W14),
  which lights when the core halts (`constraints/console.xdc`)
- the RISC-V clock (FCLK0, 50 MHz) on DATA1 pin 7 (B19), for a scope or
  frequency counter, and the green LED (W13) on PS GPIO 54 through EMIO
  (`constraints/monitor.xdc`)

## ARM board controller and dashboard

ARM core 0 runs `software/board/armctl.c`, a bare-metal program with the MMU
and caches off. It talks to the RISC-V through a mailbox at 0x0F10_0000
(`software/board/mailbox.h`), which the device tree reserves so Linux leaves
it alone. The controller:

- copies the RISC-V's DDR window, with all the boot images, into the ARM's
  half of DDR before it releases the RISC-V, so it can reboot the RISC-V later
  without JTAG (hold reset, copy the images back, release; about 4.5 s)
- measures the RISC-V clock: `boardd` on the RISC-V writes its
  CLOCK_MONOTONIC_RAW time to the mailbox each second, and the ARM times the
  same interval with its 333 MHz global timer. After a few minutes the result
  is within a few ppm of 50 MHz.
- blinks the green LED on each of those heartbeats, and turns it off when they
  stop
- runs an optional watchdog that reboots the RISC-V after 60 s without a
  heartbeat
- reports the PS clock setup read from the SLCR, and the die temperature and
  supply rails from the XADC (see below)
- records data aborts, prefetch aborts and undefined instructions in the
  mailbox instead of hanging silently

`software/boardd/boardd.c` runs on the RISC-V under Linux. It writes the
heartbeat and serves a dashboard on port 80
(`software/buildroot/overlay/usr/share/boardd/index.html`): clocks, Linux
load and memory, network, the controller's state, the kernel log, and buttons
to run `rvbench`, reboot the RISC-V and switch the watchdog. Each request is
answered by the same process; at 50 MHz a fork costs about half a second.

`scripts/build_board_apps.sh` builds `armctl.elf`, `boardd`, `rvbench` and
CoreMark. Without `build/board/armctl.elf` (or with `RV32_NO_ARMCTL` set) the
boot script releases the RISC-V itself and ARM core 0 stays halted.

## Boot

1. Build the bitstream with `RV32_HW_BRINGUP=1` (see the README), or use
   copy the two files in `bitstream/` (out-of-order core) to `build/board/`.
   Either way, extract `ps7_init.tcl` from `riscv_soc.xsa` (a zip file) into
   `build/board/`.
2. Build the kernel, the Buildroot image and the device tree:
   `scripts/build_board_kernel.sh`, `scripts/build_userland.sh`,
   `scripts/build_board_dtb.sh`, then `python scripts/prepare_board_images.py`.
3. Build `build/board/ddr_clear.elf` from `software/board` with an ARM
   bare-metal compiler (`-mno-unaligned-access`), and run
   `scripts/build_board_apps.sh` for the board controller and the programs
   that go into the root filesystem. It uses the Buildroot toolchain, so on
   a fresh checkout run `build_userland.sh` once first, then
   `build_board_apps.sh`, then `build_userland.sh` again to pack them.
4. Run `xsdb scripts/board_boot_linux.tcl`. It initializes the PS, programs
   the FPGA, clears DDR, writes OpenSBI, the kernel, the initramfs and the
   device tree, reads them back and starts the ARM board controller, which
   releases the RISC-V reset. The script
   expects an XVC server at 127.0.0.1:2543; set `RV32_XVC_URL` for another
   cable. The header of the script lists the files it needs.

Linux prints to J7. Log in as `root` with password `rv32`. The board takes
the address 10.10.10.2 on a direct cable (`S41directip`) or a DHCP lease, and
runs Dropbear SSH. The dashboard is at http://10.10.10.2/.

## Things that went wrong

`ps7_post_config` has to run, minus the write to 0xF800_0240 that releases
the PL reset. Skipping all of it also skips the AFI writes that put HP0 in
32-bit mode, and then RISC-V stores land on the wrong byte lanes.

OpenSBI's Cadence UART driver reprograms the baud divisors if the device tree
gives a `clock-frequency`, and gets about 990 kbaud. The board device tree
leaves it out so the divisors from `ps7_init` stay.

The SBI console polls for input, and the PS UART has a 64-byte receive FIFO.
Pasting quickly into the console drops characters until Linux's own driver
takes over.

Bare-metal ARM code with the MMU off needs `-mno-unaligned-access`.

xsdb refuses to read the AFI registers at 0xF800_8000 unless
`configparams force-mem-accesses 1` is set.

With a direct cable to a laptop, the PHY sometimes comes up at 10 Mbit/s after
a reload. Forcing 100 Mbit/s full duplex on the laptop side fixes it.

After an FPGA reload the Ethernet link sometimes does not come back at all.
The PHY gets its clock from FCLK3, so stopping that clock resets it without
touching the cable: over xsdb, unlock the SLCR (write 0xDF0D to 0xF800_0008),
set both FCLK3 divisors to 63 in FPGA3_CLK_CTRL (0xF800_01A0), wait 3 s,
write back 0x0070_0800 and lock the SLCR again (0x767B to 0xF800_0004).

The XADC on this board reads zero, through the PS-XADC interface and over
JTAG alike. The board controller probes it once at start; when it finds it
dead it stops polling and the dashboard shows the readings as unavailable.

The first version of the board controller stopped after about two minutes
with no output. It had no exception vectors, so the first data abort (in the
XADC code) sent it to a vector table that was not there. It now installs its own vectors
(`software/board/armctl_vectors.S`).

The board's boot mode straps read as SD (mode 5), not NAND.
