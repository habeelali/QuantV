/* Self-checking M/S/U pipeline firmware. */
.section .text.init
.globl _start
.option norvc
.option norelax
_start:
  li s11, 0x21000
  li t0, 0x1fffffff           /* NAPOT: all 32-bit physical addresses */
  csrw pmpaddr0, t0
  li t0, 0x1f
  csrw pmpcfg0, t0
  li gp, 2
  la t0, m_handler
  csrw mtvec, t0
  la t0, s_handler
  csrw stvec, t0
  li t0, 0x104                 /* illegal instruction + U ECALL -> S */
  csrw medeleg, t0
  li t0, 0x222
  csrw mideleg, t0
  li t0, 0x7f
  csrw mcounteren, t0
  csrw scounteren, t0
  li t0, 0x12345678
  csrrw t1, mscratch, t0
  bnez t1, fail
  li t0, 15
  csrrs t1, mscratch, t0
  li t2, 0x12345678
  bne t1, t2, fail
  csrrci t1, mscratch, 7
  li t2, 0x1234567f
  bne t1, t2, fail
  li s10, 1
  la t0, u_start
  csrw mepc, t0
  li t0, 0x82                 /* MPIE=1, SIE=1, MPP=U */
  csrw mstatus, t0
  mret

u_start:
  li gp, 3
  csrr t0, cycle              /* gates enabled for U */
u_illegal:
  csrr t0, mstatus
  li gp, 4
  li t0, 2
  bne s10, t0, fail
u_ecall:
  ecall
  j fail

s_start:
  li gp, 5
  sfence.vma x0, x0           /* legal in Bare with TVM=0 */
  li t0, 0x80000000
  csrw satp, t0               /* unsupported Sv32 mode must not silently run */
  csrr t0, satp
  bnez t0, fail
s_illegal:
  csrr t0, mstatus
  li gp, 6
  li t0, 4
  bne s10, t0, fail
  ecall                      /* S ECALL -> M, not delegated */
  j fail

m_resume:
  li gp, 7
  csrw minstret, zero
  csrr t0, minstret           /* explicit write replaces its own increment */
  bnez t0, fail
  li t0, 5
  csrw mcountinhibit, t0
  li t0, -1
  csrw mcycle, t0
  li t0, 1
  csrw mcycleh, t0
  csrr t1, cycle
  li t2, -1
  bne t1, t2, fail
  csrr t1, cycleh
  bne t1, t0, fail
  csrw mhpmevent3, t0         /* event 1 = stall cycles */
  csrw mcountinhibit, zero
  li t1, 0x80000000
  li t2, -1
  div t3, t1, t2
  bne t1, t3, fail
  csrr t1, mhpmcounter3
  beqz t1, fail
  li gp, 8
  li t0, 1
  sw t0, 4(s11)              /* fixture's CLINT-like software IRQ request */
  li t0, 8
  csrw mie, t0
  csrsi mstatus, 8
  li s0, 1000
irq_wait:
  li t0, 6
  beq s10, t0, irq_done
  addi s0, s0, -1
  bnez s0, irq_wait
  j fail
irq_done:
  lw t0, 8(s11)
  li t1, 1
  bne t0, t1, fail
  csrci mstatus, 8
  sw t1, 4(s11)
  li s0, 10
masked_wait:
  addi s0, s0, -1
  bnez s0, masked_wait
  wfi                        /* legal hint; global masking must prevent trap */
  li t0, 6
  bne s10, t0, fail
  sw zero, 4(s11)
  csrw mie, zero
  li t0, 1
  sw t0, 0(s11)
1: j 1b

.balign 4
s_handler:
  csrr t0, scause
  li t1, 2
  beq t0, t1, s_illegal_handler
  li t1, 8
  bne t0, t1, fail
  li t1, 2
  bne s10, t1, fail
  csrr t0, sepc
  la t1, u_ecall
  bne t0, t1, fail
  la t0, s_start
  csrw sepc, t0
  li t0, 0x100
  csrs sstatus, t0
  li s10, 3
  sret
s_illegal_handler:
  csrr t0, sepc
  li t1, 1
  beq s10, t1, from_u
  li t1, 3
  bne s10, t1, fail
  la t1, s_illegal
  bne t0, t1, fail
  csrr t1, sstatus
  andi t1, t1, 0x100
  beqz t1, fail
  li s10, 4
  j illegal_resume
from_u:
  la t1, u_illegal
  bne t0, t1, fail
  csrr t1, sstatus
  andi t1, t1, 0x100
  bnez t1, fail
  li s10, 2
illegal_resume:
  lw t1, 0(t0)
  csrr t2, stval
  bne t1, t2, fail
  addi t0, t0, 4
  csrw sepc, t0
  sret

.balign 4
m_handler:
  csrr t0, mcause
  li t1, 0x80000003
  beq t0, t1, software_irq
  li t1, 9
  bne t0, t1, fail
  li t1, 4
  bne s10, t1, fail
  csrr t0, mstatus
  li t1, 0x1800
  and t0, t0, t1
  li t1, 0x800
  bne t0, t1, fail
  la t0, m_resume
  csrw mepc, t0
  li t0, 0x1800
  csrs mstatus, t0
  li s10, 5
  mret
software_irq:
  li t1, 5
  bne s10, t1, fail
  sw zero, 4(s11)
  lw t0, 8(s11)
  addi t0, t0, 1
  sw t0, 8(s11)
  li s10, 6
  mret
fail:
  li t0, 0x80000000
  or t0, t0, gp
  sw t0, 0(s11)
1: j 1b
.section .data
.word 0
