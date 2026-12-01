/* Original minimal bare-metal EEI. Upstream instruction bodies are unchanged.
 * No claim of privileged EEI compatibility or ISA certification.
 */
#ifndef RV32_ZYNQ_TEST_H
#define RV32_ZYNQ_TEST_H
#define RVTEST_RV32U
#define RVTEST_RV64U
#define TESTNUM gp
#define RVTEST_CODE_BEGIN .section .text.init; .globl _start; .option norvc; .option norelax; _start:
#define RVTEST_CODE_END
#define RVTEST_PASS li x31,1; ebreak
#define RVTEST_FAIL li x31,0; .word 0xffffffff
#define RVTEST_DATA_BEGIN .balign 16; .globl begin_signature; begin_signature:
#define RVTEST_DATA_END .globl end_signature; end_signature:
#endif
