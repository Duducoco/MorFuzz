.section .text
.option norvc
.globl _start, precov_begin, precov_end
_start:
precov_begin:
    .include "payload.inc"
precov_end:
    li t0, 0xf00fff20
    sw zero, 0(t0)
1:  j 1b
.section .data
.balign 8
.globl tohost, fromhost
tohost: .dword 0
fromhost: .dword 0
