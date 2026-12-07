ENTRY(_start)
MEMORY { ROM (rx) : ORIGIN = 0xBFC00000, LENGTH = 512K
         RAM (rwx): ORIGIN = 0x80030000, LENGTH = 1M }
SECTIONS {
  .boot : { *(.boot) } > ROM
  .text : { __text_start = .; *(.text*) *(.rodata*) . = ALIGN(4); __text_end = .; } > RAM AT > ROM
  __text_lma = LOADADDR(.text);
  .bss (NOLOAD) : { *(.bss*) *(.sbss*) *(COMMON) *(.data*) *(.sdata*) } > RAM
  /DISCARD/ : { *(.MIPS.abiflags) *(.reginfo) *(.comment) *(.pdr) *(.gnu.attributes) }
}
