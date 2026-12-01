/* ARM core 0 helper for scripts/board_boot_linux.tcl: zeroes the RISC-V DDR
 * window (0x08000000-0x0E0FFFFF) natively, so JTAG only has to write the
 * non-zero parts of the boot images, then reports completion in a mailbox. */
#include <stdint.h>
#define MAILBOX (*(volatile uint32_t *)0x00300000u)

int main(void) {
  MAILBOX = 0;
  for (volatile uint32_t *p = (uint32_t *)0x08000000u; p < (uint32_t *)0x0E100000u; p += 4) {
    p[0] = 0; p[1] = 0; p[2] = 0; p[3] = 0;
  }
  MAILBOX = 0xD0E0C1E4u;
  for (;;) {}
}
