# Architecture

`docs/datasheet.html` (and its PDF) has the tables: structure sizes, measured
latencies, ports, generics and resource use. This file explains how the parts
work and why some of them are the way they are.

## ISA and privilege

QuantV implements RV32IMA, Zicsr and Zifencei, little endian, one hart.
M, S and U modes are supported with the usual trap delegation, 8 PMP entries
(TOR, NA4 and NAPOT) and Sv32. Page table walks set the A and D bits in
hardware. Misaligned loads and stores trap instead of being split. `mtime` and
`mtimecmp` live in the CLINT; OpenSBI provides the SBI timer to Linux.

The privileged features and the MMU are generics (`PRIVILEGED_ENABLE`,
`MMU_ENABLE`). With both off, the core halts on the first fault, which is what
the bare-metal regression tests expect.

## Core (`rtl/rv32_ooo_core.vhd`)

Fetch keeps a three-entry queue in front of decode and predicts with a
64-entry BTB that holds full tags, targets and 2-bit counters
(`rtl/rv32_predictor.vhd`). There is no return-address stack.

Rename and dispatch handle one instruction per cycle. A map table points each
architectural register at the reorder buffer entry that will write it, so the
ROB doubles as the rename register file (8 entries).

ALU, branch and M operations go to a 4-entry issue queue that captures operand
values. Each cycle the oldest ready entry issues to the ALU, and the oldest
ready M operation to the M unit (`rtl/rv32_muldiv.vhd`: a DSP multiplier with
a 3-cycle latency and a restoring divider that skips leading zero bits).
Three result buses wake up waiting entries: the ALU (c0), the M unit (c1) and
the load/store unit (c2). c2 is registered, which kept the cache hit path out
of wakeup and select and was needed to meet 50 MHz.

### Loads and stores

Loads and stores go to a load queue and a store queue, two entries each.

A store to RAM leaves the store queue as soon as its address and data are
ready. It is translated, checked against PMP and pushed into a 4-entry store
buffer, and its ROB entry is marked done. Before the store reaches the head of
the ROB it is translated only if the TLB hits: a miss would start a page walk
that sets the D bit, and the store might still be thrown away. Once a store
commits, the store buffer writes it to the data cache in a cycle the
load/store unit is not using. A flush drops the entries that have not
committed. Stores outside RAM, AMOs, LR/SC and FENCE wait for the head of the
ROB and an empty store buffer.

A load may run once its base register is ready and every older store, in the
store queue or the store buffer, has a known address in a different word of
the page. The check only compares address bits 11..2, which is enough because
two virtual aliases of one physical word share those bits. There is no
forwarding: a load that matches an older store waits until that store has
reached the cache. Loads outside RAM wait for the head of the ROB.

Before the store buffer, every store waited for the head of the ROB, and
back-to-back memory operations could not overlap. Adding it took memset from
30.1 to 45.9 MB/s and sequential reads from 14.0 to 23.5 MB/s
(`results/benchmarks/1_before_store_buffer.txt` and `2_store_buffer.txt`).
memcpy did not improve (10.4 to 9.7 MB/s).

### Commit

Commit retires one instruction per cycle into the architectural register file.
Exceptions are raised here, from the ROB entry, so they are precise. A branch
that mispredicted redirects fetch as soon as it executes; the younger wrong
path work is discarded when the branch commits. SYSTEM instructions, CSR
accesses and FENCE.I dispatch alone and run at the head with the store buffer
empty, then restart fetch.

Interrupts are taken only before the head instruction has done anything. An
earlier version also took them when the head had finished but not yet
committed. The head then ran a second time after the handler returned. For an
SC that had already written memory, the second try failed and the kernel's
rwsem code ended up waiting on itself. That bug only showed on the board,
after the initramfs unpack.

## Memory system

The two caches (`rtl/rv32_cache.vhd`) are 8 KiB each, direct mapped, with
32-byte lines and physical tags. Each tag word also carries the valid bit, so
tags sit in one LUT RAM with a single write port, and an invalidate clears it
one line per cycle. The core sends a hint with the address it expects to use
next; a correct hint makes a read hit complete in the cycle it is presented.
Index bit 12 lies above the 4 KiB page offset, so the core predicts it from
the last translation. The data-side hint is taken from the virtual address, so
a load hits in 3 or 5 cycles depending on where its page lands; that is not
fixed yet.

The data cache is write-through with no write allocate. Writes to RAM merge
into a one-line write-combining buffer that goes out as a single burst when
the line fills, when another line is written, before any read miss or
uncached access, or after 16 idle cycles. FENCE.I waits for the buffer to
empty.

The arbiter (`rtl/rv32_mem_arbiter.vhd`) gives the data side priority and
holds a grant until the last beat of a burst. The AXI4 master
(`rtl/rv32_axi_bridge.vhd`) does 8-beat read and write bursts and posts up to
15 writes to RAM without waiting for their responses.

## SoC

On the board, the RISC-V reaches the PS DDR through S_AXI_HP0 (32-bit) and the
PS UART1 and SD0 registers through S_AXI_GP0. The memory map:

| Address | Size | Device |
|---|---|---|
| 0x0001_0000 | 16 KiB | boot BRAM (reset vector) |
| 0x0200_0000 | 64 KiB | CLINT |
| 0x0800_0000 | 128 MiB | DDR3 (upper half of the 256 MiB on the board) |
| 0x1000_0000 | 64 KiB | 16550 UART on PL pins (registers at 0x1000_1000) |
| 0x1002_0000 | 64 KiB | Ethernet MAC (buffers from 0x1002_8000) |
| 0x4000_0000 | 64 MiB | PLIC |
| 0xE000_0000 | 4 MiB | PS peripherals through GP0; UART1 (J7 console) at 0xE000_1000 |

In DDR, OpenSBI sits at 0x0800_0000, the kernel at 0x0840_0000, the initramfs
at 0x0D00_0000, the device tree at 0x0E00_0000, a 640x480 RGB565 framebuffer
at 0x0F00_0000 and the mailbox shared with the ARM board controller at
0x0F10_0000 (64 KiB, reserved in the device tree).

The Ethernet MAC (`rtl/rv32_eth_mac.vhd`) drives the IP101GA PHY over MII and
uses the LiteEth register layout, so Linux runs it with the stock `liteeth`
driver. `rtl/rv32_fb_stream.vhd` is an optional block that sends the
framebuffer out as UDP; it is off unless `RV32_STREAM=1`.

Vivado 2024.2 cannot use a VHDL-2008 entity as a block design module
reference, so each block has a thin VHDL-93 wrapper (`*_bd.vhd`), generated
by `scripts/make_bd_wrappers.py`.
