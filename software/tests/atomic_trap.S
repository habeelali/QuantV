.section .text.init
.globl _start
.option norvc
.option norelax
_start:
  li s11, 0x21000
  li s0, 0x20000
  li gp, 2
  la t0, handler
  csrw mtvec, t0
  li t0, 0x2222
  sw t0, 0(s0)
  lr.w t1, (s0)
  bne t0, t1, fail
  ecall                       /* trap/return must clear the reservation */
  li t0, 0x3333
  sc.w t1, t0, (s0)
  li t2, 1
  bne t1, t2, fail
  lw t1, 0(s0)
  li t2, 0x2222
  bne t1, t2, fail
  li gp, 3
  lr.w t1, (s0)
  sc.w.aqrl t1, t0, (s0)
  bnez t1, fail
  sc.w t1, zero, (s0)
  beqz t1, fail
  lw t1, 0(s0)
  bne t0, t1, fail
  li gp, 4
  lr.w t1, (s0)
  sw zero, 4(s0)              /* conservative reservation invalidation */
  sc.w t1, zero, (s0)
  beqz t1, fail
  li gp, 5
  li t0, 7
  amoadd.w.aqrl t1, t0, (s0)
  li t2, 0x3333
  bne t1, t2, fail
  lw t1, 0(s0)
  addi t2, t2, 7
  bne t1, t2, fail
  li t0, 1
  sw t0, 0(s11)
1: j 1b
.balign 4
handler:
  csrr t0, mcause
  li t1, 11
  bne t0, t1, fail
  csrr t0, mepc
  addi t0, t0, 4
  csrw mepc, t0
  mret
fail:
  li t0, 0x80000000
  or t0, t0, gp
  sw t0, 0(s11)
1: j 1b
.section .data
.word 0
