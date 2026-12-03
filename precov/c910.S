    .option norvc
    .option norelax
    .section .text
    .globl _start, precov_begin, precov_end
_start:
    csrsi 0x7cc, 4
    fence.i
    j precov_begin
    .balign 16
precov_begin:
    .include "payload.inc"
precov_end:
    .rept 12
    nop
    .endr
    li t0, 0x444333222
    j .

    .section .data
    .word 0
