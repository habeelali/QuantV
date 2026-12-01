.section .text
.globl _start
.option norvc
_start:
  li a0, 0
  li a1, 0x0e000000
  li t0, 0x08000000
  jr t0
