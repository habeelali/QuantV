/* Full-core Sv32 test. All handlers run in M mode with physical addresses.
 * s7/s8/s9/s10 describe the next expected trap; gp identifies a failure. */
.section .text.init
.globl _start
.option norvc
.option norelax
.macro VADDR reg, label
  lui \reg, %hi(\label)
  addi \reg, \reg, %lo(\label)
  li t6, 0x3fff0000
  add \reg, \reg, t6
.endm
.macro EXPECT cause, address, resume, mode=1
  li s7, \cause
  li s8, \address
  VADDR s9, \resume
  .if \cause == 12
    li s6, \address
  .else
    addi s6, s9, -4
  .endif
  li s10, \mode
.endm
.macro CHECK_TRAP
  li t0, -1
  bne s7, t0, fail
.endm
_start:
  li s11, 0x21000
  li gp, 1
  la t0, handler
  csrw mtvec, t0
  li t0, -1
  csrw pmpaddr0, t0
  li t0, 0x1f
  csrw pmpcfg0, t0
  li t0, 0x22000
  li t1, 0x24000
1: sw zero, 0(t0)
  addi t0, t0, 4
  bltu t0, t1, 1b
  li t0, 0x22400             /* VPN1=256: 0x40000000 */
  li t1, 0x8c01              /* next table at physical 0x23000 */
  sw t1, 0(t0)
  li t0, 0x22800             /* 4MB leaf for VA 0x80000000 */
  li t1, 0xc7
  sw t1, 0(t0)
  li t0, 0x23000
  li t1, 0x400b              /* code RX, A initially clear */
  sw t1, 0(t0)
  li t1, 0x9007              /* data 0x24000 RW, A/D clear */
  sw t1, 4(t0)
  li t1, 0x94c7
  sw t1, 8(t0)
  li t1, 0x981f              /* user code, A/D clear */
  sw t1, 12(t0)
  li t1, 0x9c17              /* user data, A/D clear */
  sw t1, 16(t0)
  li t1, 0xa009              /* execute-only supervisor page */
  sw t1, 20(t0)
  li t1, 0x8cc7              /* page-table alias */
  sw t1, 24(t0)
  li t1, 0x400000c7          /* valid mapping beyond 32-bit bus */
  sw t1, 28(t0)
  li t1, 0xa4c7              /* two VAs to same PA, A/D already set */
  sw t1, 32(t0)
  sw t1, 36(t0)
  li t0, 0x25000
  li t1, 0x2222
  sw t1, 0(t0)
  li t0, 0x27000
  li t1, 0x5555
  sw t1, 0(t0)
  li t0, 0x28000
  li t1, 0x12345678
  sw t1, 0(t0)
  li t0, 0x29000
  li t1, 0x3333
  sw t1, 0(t0)
  la t0, user_stub
  la t1, user_end
  li t2, 0x26000
2: lw t3, 0(t0)
  sw t3, 0(t2)
  addi t0, t0, 4
  addi t2, t2, 4
  bltu t0, t1, 2b
  fence.i
  li t0, 0x80000022
  csrw satp, t0
  sfence.vma
  VADDR t0, supervisor
  csrw mepc, t0
  li t0, 0x880
  csrw mstatus, t0
  mret
supervisor:
  li gp, 2
  li s0, 0x40001000
  li t0, 0x1111
  sw t0, 0(s0)
  lw t1, 0(s0)
  bne t0, t1, fail
  li s2, 0x40006000
  lw t0, 0(s2)
  andi t0, t0, 0xc0
  li t1, 0x40
  bne t0, t1, fail
  lw t0, 4(s2)
  andi t0, t0, 0xc0
  li t1, 0xc0
  bne t0, t1, fail
  li gp, 3
  li t0, 0x94c7
  sw t0, 4(s2)
  sfence.vma
  lw t0, 0(s0)
  li t1, 0x2222
  bne t0, t1, fail
  li gp, 4
  EXPECT 13, 0x40004000, after_sum_fault
  li s3, 0x40004000
  lw s1, 0(s3)
after_sum_fault:
  CHECK_TRAP
  li t0, 0x40000
  csrs sstatus, t0
  lw t0, 0(s3)
  li t1, 0x5555
  bne t0, t1, fail
  li t0, 0x6666
  sw t0, 0(s3)
  li gp, 5
  EXPECT 12, 0x40003000, after_user_exec
  li t0, 0x40003000
  jr t0
after_user_exec:
  CHECK_TRAP
  li gp, 6
  EXPECT 13, 0x40005000, after_mxr_fault
  li s4, 0x40005000
  lw s1, 0(s4)
after_mxr_fault:
  CHECK_TRAP
  li t0, 0x80000
  csrs sstatus, t0
  lw t0, 0(s4)
  li t1, 0x12345678
  bne t0, t1, fail
  li gp, 7
  EXPECT 15, 0x40000000, after_code_store
  li t0, 0x40000000
  sw zero, 0(t0)
after_code_store:
  CHECK_TRAP
  li gp, 8
  EXPECT 13, 0x4000a000, after_bad_load
  li s1, 0x5a5a
  li s5, 0x4000a000
  lw s1, 0(s5)
after_bad_load:
  CHECK_TRAP
  li t0, 0x5a5a
  bne s1, t0, fail
  EXPECT 15, 0x4000a000, after_bad_store
  sw zero, 0(s5)
after_bad_store:
  CHECK_TRAP
  EXPECT 12, 0x4000b000, after_bad_exec
  li t0, 0x4000b000
  jr t0
after_bad_exec:
  CHECK_TRAP
  li gp, 9
  EXPECT 5, 0x40007000, after_high_pa
  li t0, 0x40007000
  lw s1, 0(t0)
after_high_pa:
  CHECK_TRAP
  li gp, 10
  li s4, 0x40008000
  li s5, 0x40009000
  lr.w.aq t0, (s4)
  li t1, 0x3333
  bne t0, t1, fail
  li t1, 0x4444
  sc.w.rl t0, t1, (s5)
  bnez t0, fail
  lw t0, 0(s4)
  bne t0, t1, fail
  li gp, 11
  li t0, 0x80024000
  lw t0, 0(t0)
  li t1, 0x1111
  bne t0, t1, fail
  li t0, 0x400000
  csrs satp, t0
  sfence.vma
  lw t0, 0(s0)
  li t1, 0x2222
  bne t0, t1, fail
  li gp, 12
  li s7, 9
  li s8, 0
  lui s9, %hi(machine_resume)
  addi s9, s9, %lo(machine_resume)
  li s10, 1
  VADDR s6, supervisor_ecall
supervisor_ecall:
  ecall
machine_resume:
  CHECK_TRAP
  li t0, 0x20800             /* MPRV with MPP=S, M fetch stays physical */
  csrw mstatus, t0
  lw t1, 0(s0)
  li t0, 0x2222
  bne t0, t1, fail
  csrw mstatus, zero
  li gp, 13
  li s7, 2
  li s8, 0x12000073
  li s9, 0x40003014          /* instruction after user SFENCE.VMA */
  li s6, 0x40003010
  li s10, 0
  li t0, 0x40003000
  csrw mepc, t0
  mret
machine_done:
  li t0, 0x27000
  lw t0, 0(t0)
  li t1, 0x7777
  bne t0, t1, fail
  li t0, 1
  sw t0, 0(s11)
1: j 1b
handler:
  csrr t0, mcause
  bne t0, s7, fail
  csrr t0, mtval
  bne t0, s8, fail
  csrr t0, mepc
  bne t0, s6, fail
  csrr t0, mstatus
  srli t0, t0, 11
  andi t0, t0, 3
  bne t0, s10, fail
  csrw mepc, s9
  li t0, 0x1800
  csrc mstatus, t0
  /* S ECALL and U ECALL return to physical M-mode code. */
  li t1, 9
  beq s7, t1, return_machine
  li t1, 8
  beq s7, t1, return_machine
  slli t0, s10, 11
  csrs mstatus, t0
  li t1, 2
  beq s7, t1, prepare_user_ecall
  li s7, -1
  mret
prepare_user_ecall:
  li s7, 8
  li s8, 0
  li s6, 0x40003014
  la s9, machine_done
  mret
return_machine:
  csrs mstatus, t0
  li s7, -1
  mret
fail:
  /* Failure may be reached in S: switch to Bare only from M handler.
   * ecalls from failures are unexpected and reach this same M handler. */
  csrr t1, mstatus
  csrw mstatus, zero
  li t0, 0x80000000
  or t0, t0, gp
  sw t0, 0(s11)
1: j 1b
.balign 4
user_stub:
  lui t0, 0x40004
  lui t1, 7
  addi t1, t1, 0x777
  sw t1, 0(t0)
  sfence.vma
  ecall
user_end:
.section .data
.word 0
