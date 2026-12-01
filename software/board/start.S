    .section .text.start
    .global _start
_start:
    cpsid if
    mrc p15, 0, r0, c1, c0, 0      @ SCTLR: MMU, D-cache, I-cache off
    bic r0, r0, #0x1
    bic r0, r0, #0x4
    bic r0, r0, #0x1000
    mcr p15, 0, r0, c1, c0, 0
    isb
    ldr sp, =0x00200000
    bl main
1:  b 1b
