OUTPUT_ARCH("riscv")
ENTRY(_start)

PHDRS
{
  text PT_LOAD FLAGS(5);
  data PT_LOAD FLAGS(6);
}

SECTIONS
{
  .text 0x60001000 : {
    *(.text.init)
    *(.text .text.*)
  } :text
  .rodata : {
    *(.rodata .rodata.*)
  } :text

  .data 0x80000000 : {
    *(.data .data.* .sdata .sdata.*)
    *(.tohost)
  } :data
  .bss : {
    *(.bss .bss.* .sbss .sbss.*)
    *(COMMON)
  } :data
  _end = .;
}
