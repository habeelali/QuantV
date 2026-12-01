/* Mailbox between the ARM board controller (software/board/armctl.c, bare
 * metal on Cortex-A9 core 0) and the RISC-V board daemon (software/boardd).
 *
 * It is one 64 KiB page of DDR reserved in the RISC-V device tree (no-map) at
 * MBOX_PHYS. The ARM runs with its MMU and caches off, so its accesses go
 * straight to DDR. The RISC-V D-cache is write-through but not coherent with
 * the ARM: before reading the ARM block the RISC-V reads the same cache
 * indexes 8 KiB higher (MBOX_EVICT), which evicts the stale lines of its
 * direct-mapped 8 KiB cache.
 *
 * Each side writes only its own block. Sequence numbers are written last.
 *
 * SNAP_INFO, in the ARM's half of DDR, records that the boot-image copy is
 * valid. board_boot_linux.tcl clears it before starting armctl after a fresh
 * load; a restart of armctl alone over JTAG finds it set and keeps the copy.
 */
#ifndef MAILBOX_H
#define MAILBOX_H
#include <stdint.h>

#define MBOX_PHYS 0x0F100000u
#define MBOX_SIZE 0x00010000u
#define MBOX_RV_OFFSET 0x400u     /* RISC-V block, away from the ARM's lines */
#define MBOX_EVICT 0x2000u        /* D-cache size: same index, other tag */

#define ARM_MAGIC 0x434d5241u     /* "ARMC" */
#define RV_MAGIC 0x42485652u      /* "RVHB" */
#define MBOX_VERSION 3u
#define SNAP_INFO 0x00F00000u
#define SNAP_MAGIC 0x50414e53u    /* "SNAP" */

enum arm_state { ARM_SNAPSHOT = 1, ARM_RUNNING = 2, ARM_REBOOTING = 3 };
enum rv_cmd { CMD_NONE = 0, CMD_REBOOT = 1, CMD_CLEAR_MINMAX = 2, CMD_WATCHDOG = 3 };

/* Written by the ARM. */
struct arm_block {
  uint32_t magic, version, state, seq;
  uint32_t uptime_s;
  int32_t temp_mc, temp_min_mc, temp_max_mc;      /* Zynq die, milli-degrees C */
  uint32_t vccint_mv, vccaux_mv, vccbram_mv;      /* PL rails */
  uint32_t vccpint_mv, vccpaux_mv, vccoddr_mv;    /* PS rails */
  uint32_t cpu_hz, ddr_hz, fclk0_hz, fclk3_hz, timer_hz;
  uint32_t rv_hz;                 /* RISC-V clock measured by the ARM, 0 until known */
  uint32_t rv_window_s;           /* length of the measurement window */
  uint32_t rv_heartbeats, rv_alive, rv_restarts;
  uint32_t cmd_ack, cmd_result, watchdog, led;
  uint32_t snapshot_bytes, snapshot_ms, last_reboot_ms;
  uint32_t xadc_ok;               /* 0: the XADC returns only zeros (this EBAZ4205) */
  uint32_t faults, fault_addr, fault_status, fault_pc;   /* ARM aborts caught */
};

/* Written by the RISC-V. */
struct rv_block {
  uint32_t magic;
  uint32_t time_us_lo, time_us_hi;   /* CLOCK_MONOTONIC_RAW: counts mtime */
  uint32_t cmd, cmd_arg;
  uint32_t cmd_seq;                  /* new command when != arm.cmd_ack */
  uint32_t seq;                      /* heartbeat, written last */
};

#endif
