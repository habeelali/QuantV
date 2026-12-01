/* RISC-V bring-up probe, loaded at 0x08000000 in place of OpenSBI (the BRAM
 * stub jumps there). Progress words at 0x0FF00000, read back over JTAG:
 * +0 'RV32' (DDR fetch and store work), +4 0x600DC0DE (PS UART on J7 via
 * S_AXI_GP0 worked), +8 a running counter. */
    .section .text
    .globl _start
_start:
    li t0, 0x0FF00000
    li t1, 0x52563332
    sw t1, 0(t0)
    li s0, 0xE0001000
    la a0, msg
1:  lbu a1, 0(a0)
    beqz a1, 2f
3:  lw t2, 0x2C(s0)
    andi t2, t2, 0x10
    bnez t2, 3b
    sw a1, 0x30(s0)
    addi a0, a0, 1
    j 1b
2:  li t1, 0x600DC0DE
    sw t1, 4(t0)
    li t3, 0
4:  addi t3, t3, 1
    sw t3, 8(t0)
    j 4b
msg: .asciz "\r\nRV32 VHDL core alive on Zynq-7010 (J7 via S_AXI_GP0)\r\n"
