.section .text
.globl _start
.option norvc
.option norelax
_start:
  bnez a0, fail
  li t0, 0x0e000000
  bne a1, t0, fail
  csrr t0, satp
  bnez t0, fail
  la t0, handler
  csrw stvec, t0
  li s1, 0
illegal:
  csrr t0, misa
  li t0, 1
  bne s1, t0, fail
  li a7, 0x10
  li a6, 0
  ecall
  bnez a0, fail
  beqz a1, fail
  csrr t0, time
  la s0, message
1: lbu a0, 0(s0)
  beqz a0, done
  li a7, 1
  ecall
  addi s0, s0, 1
  j 1b
done:
  li t0, 0x03000000
  li t1, 1
  sw t1, 0(t0)
2: j 2b
handler:
  csrr t0, scause
  li t1, 2
  bne t0, t1, fail
  csrr t0, sepc
  la t1, illegal
  bne t0, t1, fail
  addi t0, t0, 4
  csrw sepc, t0
  li s1, 1
  sret
fail:
  li t0, 0x03000000
  li t1, 0x80000001
  sw t1, 0(t0)
3: j 3b
message:
  .asciz "SBI_PAYLOAD_PASS\n"
