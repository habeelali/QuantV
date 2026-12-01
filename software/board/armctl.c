/* armctl: board controller on ARM core 0, bare metal, MMU and caches off.
 *
 * scripts/board_boot_linux.tcl loads it after the RISC-V images are in DDR,
 * instead of releasing the RISC-V reset itself. It then:
 *   - copies the RISC-V DDR window (images included) to the ARM's half of DDR,
 *     and releases the RISC-V reset;
 *   - reads the XADC (die temperature, PL and PS supply rails) through the
 *     PS-XADC interface and the PS clock configuration from the SLCR;
 *   - measures the RISC-V clock: Linux on the RISC-V writes its
 *     CLOCK_MONOTONIC_RAW time each second, and that clock counts mtime, which
 *     the CLINT derives as core clock / 50; the ARM times the same interval
 *     with its global timer;
 *   - blinks the green LED (PS GPIO 54, EMIO) on each RISC-V heartbeat;
 *   - runs commands from the RISC-V: reboot the RISC-V (reset held, DDR window
 *     restored from the copy, reset released), clear temperature min/max,
 *     watchdog on/off. With the watchdog on, a RISC-V that misses heartbeats
 *     for WATCHDOG_S seconds is rebooted the same way.
 * Results go to the mailbox (software/board/mailbox.h).
 * Build: arm-none-eabi-gcc (scripts/build_board_apps.sh). */
#include <stdint.h>
#include "mailbox.h"

#define REG(a) (*(volatile uint32_t *)(uintptr_t)(a))

/* SLCR */
#define SLCR_LOCK 0xF8000004u
#define SLCR_UNLOCK 0xF8000008u
#define ARM_PLL_CTRL 0xF8000100u
#define DDR_PLL_CTRL 0xF8000104u
#define IO_PLL_CTRL 0xF8000108u
#define ARM_CLK_CTRL 0xF8000120u
#define DDR_CLK_CTRL 0xF8000124u
#define FPGA0_CLK_CTRL 0xF8000170u
#define FPGA3_CLK_CTRL 0xF80001A0u
#define FPGA_RST_CTRL 0xF8000240u
/* PS-XADC interface (devcfg) */
#define XADC_CFG 0xF8007100u
#define XADC_MSTS 0xF800710Cu
#define XADC_CMD 0xF8007110u
#define XADC_RD 0xF8007114u
#define XADC_MCTL 0xF8007118u
#define MSTS_CFIFOE (1u << 10)
#define MSTS_DFIFOE (1u << 8)
/* Global timer (CPU_3x2x clock) */
#define GT_LO 0xF8F00200u
#define GT_HI 0xF8F00204u
#define GT_CTRL 0xF8F00208u
/* GPIO bank 2 = EMIO 54.. */
#define GPIO_MASK_DATA_2_LSW 0xE000A010u
#define GPIO_DIRM_2 0xE000A284u
#define GPIO_OEN_2 0xE000A288u

#define PS_CLK_HZ 33333333u           /* 100 MHz / 3; PLL math uses the exact ratio */
#define RV_WINDOW_LO 0x08000000u      /* RISC-V DDR window restored on reboot */
#define RV_WINDOW_HI 0x0E100000u      /* (OpenSBI, kernel, initramfs, DTB) */
#define SNAPSHOT 0x01000000u          /* copy in the ARM's half of DDR */
#define WATCHDOG_S 60u
#define ALIVE_S 5u

static volatile struct arm_block *const arm = (struct arm_block *)MBOX_PHYS;
static volatile struct rv_block *const rv = (struct rv_block *)(MBOX_PHYS + MBOX_RV_OFFSET);
static uint32_t timer_hz;

static uint64_t ticks(void) {
  uint32_t hi, lo;
  do { hi = REG(GT_HI); lo = REG(GT_LO); } while (hi != REG(GT_HI));
  return (uint64_t)hi << 32 | lo;
}
static uint32_t ms_since(uint64_t t0) { return (uint32_t)((ticks() - t0) / (timer_hz / 1000)); }
static void delay_ms(uint32_t ms) { uint64_t t = ticks(); while (ms_since(t) < ms) {} }

/* ---------------------------------------------------------------- clocks */

static uint32_t pll_hz(uint32_t ctrl) {
  uint32_t v = REG(ctrl);
  if (v & (1u << 4)) return PS_CLK_HZ;            /* PLL_BYPASS_FORCE */
  return (uint32_t)(100000000ull * ((v >> 12) & 0x7f) / 3);
}
/* SRCSEL: 0x IO PLL, 10 ARM PLL, 11 DDR PLL (FPGA and peripheral clocks). */
static uint32_t src_hz(uint32_t srcsel) {
  if ((srcsel & 2) == 0) return pll_hz(IO_PLL_CTRL);
  return (srcsel & 1) ? pll_hz(DDR_PLL_CTRL) : pll_hz(ARM_PLL_CTRL);
}
static uint32_t fclk_hz(uint32_t ctrl) {
  uint32_t v = REG(ctrl), d0 = (v >> 8) & 0x3f, d1 = (v >> 20) & 0x3f;
  if (!d0) d0 = 1;
  if (!d1) d1 = 1;
  return src_hz((v >> 4) & 3) / d0 / d1;
}
static void read_clocks(void) {
  uint32_t a = REG(ARM_CLK_CTRL), sel = (a >> 4) & 3, div = (a >> 8) & 0x3f;
  /* ARM_CLK_CTRL SRCSEL: 0x ARM PLL, 10 DDR PLL, 11 IO PLL. */
  uint32_t src = (sel & 2) == 0 ? pll_hz(ARM_PLL_CTRL) : (sel & 1) ? pll_hz(IO_PLL_CTRL) : pll_hz(DDR_PLL_CTRL);
  uint32_t cpu = src / (div ? div : 1);
  uint32_t d3x = (REG(DDR_CLK_CTRL) >> 20) & 0x3f;
  arm->cpu_hz = cpu;
  arm->timer_hz = cpu / 2;                         /* CPU_3x2x */
  arm->ddr_hz = pll_hz(DDR_PLL_CTRL) / (d3x ? d3x : 1);   /* DDR_3x clock: 533 MHz, DDR3-1066 */
  arm->fclk0_hz = fclk_hz(FPGA0_CLK_CTRL);
  arm->fclk3_hz = fclk_hz(FPGA3_CLK_CTRL);
}

/* ------------------------------------------------------------------ XADC */

static int wait_bit(uint32_t mask, int set) {
  for (uint32_t i = 0; i < 100000; i++)
    if (((REG(XADC_MSTS) & mask) != 0) == set) return 1;
  return 0;
}
static void xadc_init(void) {
  REG(XADC_MCTL) = 0x10;                 /* reset the serial channel */
  REG(XADC_MCTL) = 0;
  REG(XADC_CFG) = 0x80001114u;            /* enable, defaults from UG585 30.4 */
  for (int i = 0; i < 15; i++) REG(XADC_CMD) = 0;   /* flush with NOPs */
  wait_bit(MSTS_CFIFOE, 1);
  delay_ms(1);
  while (!(REG(XADC_MSTS) & MSTS_DFIFOE)) (void)REG(XADC_RD);
}
/* DRP read: the data comes back one command later (UG585 30.4.1). Reading an
 * empty data FIFO is a bus error, so every read waits for data first. */
static int xadc_read(uint32_t reg, uint32_t *code) {
  REG(XADC_CMD) = (1u << 26) | (reg << 16);
  if (!wait_bit(MSTS_CFIFOE, 1) || !wait_bit(MSTS_DFIFOE, 0)) return 0;
  (void)REG(XADC_RD);
  REG(XADC_CMD) = 0;
  if (!wait_bit(MSTS_CFIFOE, 1) || !wait_bit(MSTS_DFIFOE, 0)) return 0;
  *code = (REG(XADC_RD) & 0xffff) >> 4;   /* 12-bit result */
  return 1;
}
static uint32_t supply_mv(uint32_t reg) {
  uint32_t c;
  return xadc_read(reg, &c) ? c * 3000u / 4096u : 0;
}
/* On this EBAZ4205 the XADC answers every read with zero, through the PS
 * interface and through JTAG alike (its analog supply or reference is not
 * fitted). Configuration register 1 is never zero on a working XADC, so it
 * is probed at start-up; a dead XADC is not polled afterwards (its FIFO
 * traffic then only risks a bus error on an empty read). */
static int xadc_probe(void) {
  for (int i = 0; i < 3; i++) {
    uint32_t c;
    if (xadc_read(0x41, &c) && c != 0) return 1;
    delay_ms(10);
  }
  return 0;
}
static void read_xadc(void) {
  uint32_t c;
  if (!arm->xadc_ok) return;
  if (xadc_read(0x00, &c)) {
    int32_t t = (int32_t)((uint64_t)c * 503975u / 4096u) - 273150;
    arm->temp_mc = t;
    if (t > arm->temp_max_mc) arm->temp_max_mc = t;
    if (t < arm->temp_min_mc) arm->temp_min_mc = t;
  }
  arm->vccint_mv = supply_mv(0x01);
  arm->vccaux_mv = supply_mv(0x02);
  arm->vccbram_mv = supply_mv(0x06);
  arm->vccpint_mv = supply_mv(0x0D);
  arm->vccpaux_mv = supply_mv(0x0E);
  arm->vccoddr_mv = supply_mv(0x0F);
}

/* ------------------------------------------------------------- the RISC-V */

static void copy_words(uint32_t dst, uint32_t src, uint32_t bytes) {
  volatile uint32_t *d = (uint32_t *)(uintptr_t)dst;
  const volatile uint32_t *s = (const uint32_t *)(uintptr_t)src;
  for (uint32_t n = bytes / 32; n; n--, d += 8, s += 8) {
    uint32_t a = s[0], b = s[1], c = s[2], e = s[3], f = s[4], g = s[5], h = s[6], i = s[7];
    d[0] = a; d[1] = b; d[2] = c; d[3] = e; d[4] = f; d[5] = g; d[6] = h; d[7] = i;
  }
}
static void pl_reset(int hold) {
  REG(SLCR_UNLOCK) = 0xDF0D;
  REG(FPGA_RST_CTRL) = hold ? 0xF : 0x0;
  REG(SLCR_LOCK) = 0x767B;
}
static void led(int on) {
  REG(GPIO_MASK_DATA_2_LSW) = (0xFFFEu << 16) | (on ? 1u : 0u);
  arm->led = on;
}

static uint64_t hb_t0, hb_last;
static uint64_t us0;
static uint32_t last_seq, have_base, primed;

static void reboot_rv(void) {
  uint64_t t = ticks();
  arm->state = ARM_REBOOTING;
  arm->rv_alive = 0;
  pl_reset(1);
  delay_ms(2);
  copy_words(RV_WINDOW_LO, SNAPSHOT, RV_WINDOW_HI - RV_WINDOW_LO);
  rv->magic = 0; rv->seq = 0;
  have_base = 0; last_seq = 0; primed = 1;   /* seq 0 now; the new daemon counts from it */
  arm->rv_restarts++;
  arm->last_reboot_ms = ms_since(t);
  pl_reset(0);
  arm->state = ARM_RUNNING;
}

/* Called from armctl_vectors.S. */
void armctl_fault(uint32_t addr, uint32_t status, uint32_t pc) {
  arm->faults++;
  arm->fault_addr = addr;
  arm->fault_status = status;
  arm->fault_pc = pc;
}

extern char armctl_vectors[];

static void install_vectors(void) {
  /* Own vector table, and stacks for the abort and undefined modes. */
  __asm__ volatile(
      "mcr p15, 0, %0, c12, c0, 0\n"   /* VBAR */
      "mrc p15, 0, r0, c1, c0, 0\n"
      "bic r0, r0, #0x2000\n"           /* SCTLR.V = 0: vectors at VBAR */
      "mcr p15, 0, r0, c1, c0, 0\n"
      "mrs r1, cpsr\n"
      "cps #0x17\n ldr sp, =0x001F8000\n"
      "cps #0x1b\n ldr sp, =0x001F0000\n"
      "msr cpsr_c, r1\n"
      "isb\n"
      : : "r"(armctl_vectors) : "r0", "r1", "memory");
}

int main(void) {
  install_vectors();
  hb_t0 = hb_last = us0 = 0;              /* start.S does not clear .bss */
  last_seq = have_base = primed = 0;
  REG(GT_CTRL) = 1;                       /* global timer on */
  arm->magic = ARM_MAGIC;
  arm->version = MBOX_VERSION;
  arm->state = ARM_SNAPSHOT;
  read_clocks();
  timer_hz = arm->timer_hz;
  arm->seq = 0;
  arm->rv_hz = 0; arm->rv_window_s = 0; arm->rv_heartbeats = 0; arm->rv_alive = 0;
  arm->rv_restarts = 0; arm->cmd_result = 0; arm->watchdog = 0;
  arm->temp_min_mc = 1000000; arm->temp_max_mc = -1000000;
  arm->last_reboot_ms = 0; arm->xadc_ok = 0;
  arm->faults = arm->fault_addr = arm->fault_status = arm->fault_pc = 0;
  arm->cmd_ack = rv->cmd_seq;             /* do not replay an old command */

  /* Copy the freshly loaded images once. A restart of this firmware alone
   * (RISC-V already running) finds SNAP_INFO set and keeps the copy. */
  volatile uint32_t *info = (uint32_t *)SNAP_INFO;
  if (info[0] != SNAP_MAGIC) {
    rv->magic = 0; rv->seq = 0;
    uint64_t t = ticks();
    copy_words(SNAPSHOT, RV_WINDOW_LO, RV_WINDOW_HI - RV_WINDOW_LO);
    info[1] = RV_WINDOW_HI - RV_WINDOW_LO;
    info[2] = ms_since(t);
    info[0] = SNAP_MAGIC;
  }
  arm->snapshot_bytes = info[1];
  arm->snapshot_ms = info[2];

  REG(GPIO_DIRM_2) |= 1;
  REG(GPIO_OEN_2) |= 1;
  led(0);
  xadc_init();
  arm->xadc_ok = xadc_probe();
  read_xadc();
  pl_reset(0);                            /* RISC-V runs */
  arm->state = ARM_RUNNING;

  uint64_t start = ticks(), slow = 0;
  for (;;) {
    uint64_t now = ticks();
    /* Heartbeat: sample the RISC-V time with the ARM timer within ~1 ms. */
    uint32_t s1 = rv->seq;
    /* The first value seen may be a heartbeat written up to a second ago:
     * only a change observed here starts the measurement. */
    if (!primed) { last_seq = s1; primed = 1; }
    else if (rv->magic == RV_MAGIC && s1 != last_seq) {
      uint64_t us = (uint64_t)rv->time_us_hi << 32 | rv->time_us_lo;
      if (rv->seq == s1) {
        last_seq = s1;
        hb_last = now;
        arm->rv_heartbeats++;
        led(!arm->led);
        if (!have_base) { hb_t0 = now; us0 = us; have_base = 1; }
        else {
          uint64_t dt = now - hb_t0, dus = us - us0;
          if (dt >= (uint64_t)timer_hz * 10) {
            /* core clock = 50 x mtime rate; mtime counts the RISC-V's us. */
            arm->rv_hz = (uint32_t)(50u * dus * timer_hz / dt);
            arm->rv_window_s = (uint32_t)(dt / timer_hz);
          }
          if (dt >= (uint64_t)timer_hz * 300) { hb_t0 = now; us0 = us; }
        }
      }
    }
    int alive = have_base && now - hb_last < (uint64_t)timer_hz * ALIVE_S;
    if (!alive && arm->led) led(0);
    arm->rv_alive = alive;

    /* Commands. */
    uint32_t cs = rv->cmd_seq;
    if (rv->magic == RV_MAGIC && cs != arm->cmd_ack) {
      uint32_t cmd = rv->cmd, a = rv->cmd_arg;
      arm->cmd_ack = cs;
      arm->cmd_result = 1;
      if (cmd == CMD_REBOOT) reboot_rv();
      else if (cmd == CMD_CLEAR_MINMAX) { arm->temp_min_mc = arm->temp_mc; arm->temp_max_mc = arm->temp_mc; }
      else if (cmd == CMD_WATCHDOG) arm->watchdog = a != 0;
      else arm->cmd_result = 0;
    }
    if (arm->watchdog && have_base && now - hb_last > (uint64_t)timer_hz * WATCHDOG_S) reboot_rv();

    /* Once a second: sensors, clocks, uptime. */
    if (now - slow >= timer_hz) {
      slow = now;
      read_xadc();
      read_clocks();
      arm->uptime_s = (uint32_t)((now - start) / timer_hz);
      arm->seq++;
    }
    delay_ms(1);
  }
}
