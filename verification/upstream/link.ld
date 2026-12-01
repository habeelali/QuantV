OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS {
  . = 0x00010000;
  .text : { *(.text.init) *(.text .text.*) }
  ASSERT(SIZEOF(.text) <= 8192, "test instruction memory overflow")
  . = 0x00020000;
  .data : { *(.data .data.*) *(.rodata .rodata.*) *(.sdata .sdata.*) *(.bss .bss.*) }
  ASSERT(SIZEOF(.data) <= 8192, "test data memory overflow")
}
