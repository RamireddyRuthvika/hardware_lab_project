/* link.ld : memory map for the Tomasulo core
 *
 *   code  : IMEM, addresses 0x0000 - 0x0FFF   (1024 instructions, program counter starts at 0)
 *   data  : DMEM, addresses 0x2000 - 0x2FFF   (the core only looks at address bits [11:2], so
 *           0x2000 is data word 0; the stack starts at 0x3000 and grows down into the top words)
 *
 * The core has separate instruction and data memories (Harvard), so loads can only read DMEM:
 * .rodata and .data live in DMEM and are loaded by dmem.hex. .bss relies on DMEM starting at 0.
 */
ENTRY(_start)

MEMORY
{
  IMEM (rx) : ORIGIN = 0x00000000, LENGTH = 4K
  DMEM (rw) : ORIGIN = 0x00002000, LENGTH = 4K
}

SECTIONS
{
  .text : { *(.text.start) *(.text .text.*) } > IMEM

  .rodata : { . = ALIGN(4); *(.rodata .rodata.* .srodata .srodata.*) . = ALIGN(4); } > DMEM
  .data   : { *(.data .data.* .sdata .sdata.*) . = ALIGN(4); } > DMEM
  .bss (NOLOAD) : { *(.bss .bss.* .sbss .sbss.* COMMON) . = ALIGN(4); } > DMEM

  _end       = .;
  _stack_top = ORIGIN(DMEM) + LENGTH(DMEM);
  ASSERT(_end + 256 <= _stack_top, "data + bss leave less than 256 bytes for the stack")

  /DISCARD/ : { *(.comment) *(.eh_frame*) *(.riscv.attributes) *(.note*) }
}
