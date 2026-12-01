.section .text.init
.globl _start
.option norvc
.option norelax
_start:
#ifdef BOARD_BD
  li s11, 0x13000
#else
  li s11, 0x21000
#endif
  li gp, 1
  la t0, machine_handler
  csrw mtvec, t0
  la t0, supervisor_handler
  csrw stvec, t0
  li t0, -1
  csrw pmpaddr0, t0
  li t0, 0x1f
  csrw pmpcfg0, t0
  li s1, 0x02000000
  li s4, 0x02004000
  li s5, 0x0200bff8
  li s2, 0x40000000
#ifdef BOARD_BD
  li s3, 0x10001004            /* real AXI UART16550 IER */
  li t0, 8
  li t1, 0x10001010            /* MCR.OUT2 */
  sw t0, 0(t1)
#else
  li s3, 0x03000000            /* fixture source-level register only */
#endif
  li s0, 0
  li t0, 8
  csrw mie, t0
  csrs mstatus, t0
  sw t0, 0(s1)                /* bit 0 is zero: no interrupt */
  li t0, 1
  sw t0, 0(s1)
1: wfi
  li t0, 1
  bne s0, t0, 1b
  lw t0, 0(s1)
  bnez t0, fail
  li gp, 2
  li t0, 0x80
  csrw mie, t0
  /* Compare low remains zero while high drops to zero: timer expires. */
  sw zero, 0(s4)
  sw zero, 4(s4)
2: wfi
  li t0, 2
  bne s0, t0, 2b
  csrr t0, time
  lw t1, 0(s5)
  bltu t1, t0, fail
  li gp, 3
  li t0, 3
  sw t0, 4(s2)                /* source 1 priority */
  li t0, 2
  li t1, 0x40002000
  sw t0, 0(t1)                /* enable source 1 in M context */
  li t0, 0x800
  csrw mie, t0
#ifdef BOARD_BD
  li t0, 2                    /* enable UART THRE interrupt */
#else
  li t0, 1
#endif
  sw t0, 0(s3)
3: wfi
  li t0, 3
  bne s0, t0, 3b
  li gp, 4
  csrw mie, zero
  li t0, 2
  li t1, 0x40002080
  sw t0, 0(t1)
  li t0, 0x200
  csrw mideleg, t0
  csrw mie, t0
  li t0, 0x882                /* MPP=S, MPIE=1, SIE=1 */
  csrw mstatus, t0
  la t0, supervisor
  csrw mepc, t0
  mret
supervisor:
#ifdef BOARD_BD
  li t0, 2                    /* enable UART THRE interrupt */
#else
  li t0, 1
#endif
  sw t0, 0(s3)
4: wfi
  li t0, 4
  bne s0, t0, 4b
  ecall
machine_done:
  li t0, 1
  sw t0, 0(s11)
pass_loop: j pass_loop
machine_handler:
  csrr t0, mcause
  li t1, 0x80000003
  beq t0, t1, software_irq
  li t1, 0x80000007
  beq t0, t1, timer_irq
  li t1, 0x8000000b
  beq t0, t1, machine_external
  li t1, 9
  bne t0, t1, fail
  li t0, 4
  bne s0, t0, fail
  csrw mie, zero
  csrr t0, mstatus
  li t1, 0x1800
  or t0, t0, t1
  csrw mstatus, t0
  la t0, machine_done
  csrw mepc, t0
  mret
software_irq:
  bnez s0, fail
  sw zero, 0(s1)
  li s0, 1
  mret
timer_irq:
  li t0, 1
  bne s0, t0, fail
  li t0, -1
  sw t0, 4(s4)           /* suppress MTIP before MRET */
  li s0, 2
  mret
machine_external:
  li t0, 2
  bne s0, t0, fail
  li t2, 0x40200004
  lw t0, 0(t2)
  li t1, 1
  bne t0, t1, fail
  sw zero, 0(s3)              /* clear device before completing gateway */
  fence
  sw t0, 0(t2)
  li s0, 3
  mret
supervisor_handler:
  csrr t0, scause
  li t1, 0x80000009
  bne t0, t1, fail
  li t0, 3
  bne s0, t0, fail
  li t2, 0x40201004
  lw t0, 0(t2)
  li t1, 1
  bne t0, t1, fail
  sw zero, 0(s3)
  fence
  sw t0, 0(t2)
  li s0, 4
  sret
fail:
  csrw mstatus, zero
  li t0, 0x80000000
  or t0, t0, gp
  sw t0, 0(s11)
6: j 6b
.section .data
.word 0
