ENTRY(_start)

MEMORY
{
  INST (rx) : ORIGIN = 0x04000, LENGTH = 0x0c000
  DATA (rw) : ORIGIN = 0x40000, LENGTH = 0x40000
}

SECTIONS
{
  .text ORIGIN(INST) : {
    *(.text.init)
    *(.text.startup*)
    *(.text*)
  } > INST
  .rodata : {
    *(.rodata*)
    *(.srodata*)
    *(.eh_frame*)
  } > INST
  .data ORIGIN(DATA) : {
    *(.data*)
    *(.sdata*)
    *(.tohost)
  } > DATA
  .bss (NOLOAD) : {
    *(.bss*)
    *(.sbss*)
    *(COMMON)
  } > DATA
  _end = .;
}

ASSERT(DEFINED(_start) && _start == ORIGIN(INST),
       "_start must be at the C910 reset trampoline target 0x4000")
ASSERT(ADDR(.text) + SIZEOF(.text) <= 0x10000,
       "C910 instruction image exceeds the 0x4000..0x10000 reference window")
ASSERT(ADDR(.rodata) + SIZEOF(.rodata) <= 0x10000,
       "C910 rodata exceeds the 0x4000..0x10000 reference window")
ASSERT(_end <= 0x80000, "C910 data image exceeds the 0x40000..0x80000 window")
