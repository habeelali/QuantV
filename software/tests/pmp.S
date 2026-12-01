/* PMP pipeline tests: S permissions, execute deny, MPRV and locks. */
.section .text.init
.globl _start
.option norvc
.option norelax
_start:
  li s11, 0x21000
  li s0, 0x20000
  la t0, handler
  csrw mtvec, t0
  li t0, 0x8000
  csrw pmpaddr0, t0
  li t0, 0x1fffffff
  csrw pmpaddr1, t0
  li t0, 0x1f11             /* entry 0 NA4 R; entry 1 NAPOT all RWX */
  csrw pmpcfg0, t0
  li t0, 0x1111
  sw t0, 0(s0)              /* M bypasses unlocked W=0 */
  li s10, 1
  la t0, s_start
  csrw mepc, t0
  li t0, 0x880
  csrw mstatus, t0
  mret
s_start:
  li gp, 2
  lw t0, 0(s0)
  li t1, 0x1111
  bne t0, t1, fail
  li t0, 0x2222
s_store:
  sw t0, 0(s0)              /* S denied store; must have no memory effect */
  li gp, 3
  jalr zero, s0, 0          /* X=0: instruction access fault, not illegal insn */
s_after_exec:
  li t0, 3
  bne s10, t0, fail
  ecall
  j fail
m_resume:
  li gp, 4
  li t0, 0x20800           /* MPRV=1, MPP=S */
  csrs mstatus, t0
  lw t0, 0(s0)
  li t1, 0x1111
  bne t0, t1, fail
  li t0, 0x2222
mprv_store:
  sw t0, 0(s0)
  li gp, 5
  li t0, 0x11              /* disable broad lower-privilege region */
  csrw pmpcfg0, t0
  li t0, 0x1800
  csrc mstatus, t0
  li t0, 0x20000           /* MPRV=1, MPP=U, instruction access remains M */
  csrs mstatus, t0
no_match_load:
  lw t0, 16(s0)
  li gp, 6
  li t0, 0x91              /* lock entry 0, R only */
  csrw pmpcfg0, t0
  li t0, 0x11
  csrw pmpcfg0, t0
  csrr t0, pmpcfg0
  li t1, 0x91
  bne t0, t1, fail
  li t0, 0x8001
  csrw pmpaddr0, t0
  csrr t0, pmpaddr0
  li t1, 0x8000
  bne t0, t1, fail
  li t0, 0x3333
locked_store:
  sw t0, 0(s0)              /* locked permissions also constrain M */
  li gp, 7
  li t0, 7
  bne s10, t0, fail
  lw t0, 0(s0)
  li t1, 0x1111
  bne t0, t1, fail
  li t0, 1
  sw t0, 0(s11)
1: j 1b
.balign 4
handler:
  csrr t0, mcause
  csrr t1, mepc
  csrr t2, mtval
  li t3, 1
  beq s10, t3, s_store_fault
  li t3, 2
  beq s10, t3, s_exec_fault
  li t3, 3
  beq s10, t3, s_ecall
  li t3, 4
  beq s10, t3, mprv_fault
  li t3, 5
  beq s10, t3, no_match_fault
  li t3, 6
  beq s10, t3, locked_fault
  j fail
s_store_fault:
  li t3, 7
  bne t0, t3, fail
  bne t2, s0, fail
  la t3, s_store
  bne t1, t3, fail
  lw t3, 0(s0)
  li t4, 0x1111
  bne t3, t4, fail
  li s10, 2
  j next_instruction
s_exec_fault:
  li t3, 1
  bne t0, t3, fail
  bne t1, s0, fail
  bne t2, s0, fail
  la t1, s_after_exec
  csrw mepc, t1
  li s10, 3
  mret
s_ecall:
  li t3, 9
  bne t0, t3, fail
  la t0, m_resume
  csrw mepc, t0
  li t0, 0x1800
  csrs mstatus, t0
  li s10, 4
  mret
mprv_fault:
  li t3, 7
  bne t0, t3, fail
  bne t2, s0, fail
  la t3, mprv_store
  bne t1, t3, fail
  li t3, 0x20000
  csrc mstatus, t3
  li s10, 5
  j next_instruction
no_match_fault:
  li t3, 5
  bne t0, t3, fail
  la t3, no_match_load
  bne t1, t3, fail
  addi t3, s0, 16
  bne t2, t3, fail
  li t3, 0x20000
  csrc mstatus, t3
  li s10, 6
  j next_instruction
locked_fault:
  li t3, 7
  bne t0, t3, fail
  bne t2, s0, fail
  la t3, locked_store
  bne t1, t3, fail
  li s10, 7
next_instruction:
  addi t1, t1, 4
  csrw mepc, t1
  mret
fail:
  li t0, 0x80000000
  or t0, t0, gp
  sw t0, 0(s11)
1: j 1b
.section .data
.word 0
