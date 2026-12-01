@ Exception vectors for armctl (software/board/armctl.c). VBAR points here.
@ A data abort is recorded in the mailbox and the faulting instruction is
@ skipped. A prefetch abort or an undefined instruction cannot be resumed:
@ it is recorded and the core parks, with the record visible to the RISC-V.
    .section .text.vectors
    .arm
    .align 5
    .global armctl_vectors
armctl_vectors:
    b .                 @ reset
    b undefined
    b .                 @ supervisor call
    b prefetch_abort
    b data_abort
    b .                 @ reserved
    b .                 @ IRQ (masked)
    b .                 @ FIQ (masked)

data_abort:
    push {r0-r3, r12, lr}
    mrc p15, 0, r0, c6, c0, 0      @ DFAR
    mrc p15, 0, r1, c5, c0, 0      @ DFSR
    sub r2, lr, #8
    bl armctl_fault
    pop {r0-r3, r12, lr}
    subs pc, lr, #4                @ return past the faulting instruction

prefetch_abort:
    mrc p15, 0, r0, c6, c0, 2      @ IFAR
    mrc p15, 0, r1, c5, c0, 1      @ IFSR
    sub r2, lr, #4
    bl armctl_fault
    b .

undefined:
    mov r0, #0
    mov r1, #0xff
    sub r2, lr, #4
    bl armctl_fault
    b .
