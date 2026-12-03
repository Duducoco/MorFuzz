OUTPUT_ARCH( "riscv" )
ENTRY(_start)

PHDRS
{
  all PT_LOAD FLAGS(7);
}

SECTIONS {
  . = 0x80000000;

  _fuzz_handler_start = .;
  .text.init : { 
    *(.text.init) 
    ./build/vm*.o(.text .rela.text) 
  } :all
  _fuzz_handler_end = .;

  . = ALIGN(0x1000);
  .text : { 
    *(.text .rela.text) 
  } :all

  . = ALIGN(0x1000);
  .data : { 
    EXCLUDE_FILE (./build/vm*.o) *(.data .rodata) 
  } :all
  .bss : { 
    EXCLUDE_FILE (./build/vm*.o) *(.bss .sbss) 
  } :all
  . += 0x1000;

  . = ALIGN(0x1000);
  .data.init : { 
    ./build/vm*.o(.data .rodata)
  } :all
  .bss.init : { 
    ./build/vm*.o(.bss .sbss)
  } :all

  . = ALIGN(0x1000);
  .tohost : { *(.tohost) } :all
  _end = .;
}

