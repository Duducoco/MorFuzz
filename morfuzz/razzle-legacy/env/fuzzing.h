#ifndef _ZJV_FUZZING_MACRO_H
#define _ZJV_FUZZING_MACRO_H

#include "magic_device.h"

/*
 * PreCov-Lab integration: the workspace DUTs do not expose MorFuzz's
 * address-zero magic device.  Keep the morphing hint instructions, but lower
 * MAGIC_LI/MAGIC_JUMP to ordinary constants and branches so the generated
 * program only needs the instruction-fetch morphing hook.
 */
#undef ENABLE_MAGIC_DEVICE

#if __riscv_xlen == 64
# define STORE    sd
# define LOAD     ld
#else
# define STORE    sw
# define LOAD     lw
#endif

#ifdef ENABLE_MAGIC_MASKER
    #define ZJV_FUZZ_INSNRDM_CLEAN                                          \
            slti x0, x0, 1;                                                 \
            slti x0, x0, 2;                                                 \
            slti x0, x0, 2;                                                 \
            slti x0, x0, 2;                                                 \
            slti x0, x0, 2;
    #define ZJV_FUZZ_INSNRDM_ON                                             \
            slti x0, x0, 0;                                                 \
            slti x0, x0, 2;                                                 \
            slti x0, x0, 2;                                                 \
            slti x0, x0, 2;                                                 \
            slti x0, x0, 2;
    #define ZJV_FUZZ_INSNRDM_OFF                                            \
            slti x0, x0, -1;                                                \
            slti x0, x0, 2;                                                 \
            slti x0, x0, 2;                                                 \
            slti x0, x0, 2;                                                 \
            slti x0, x0, 2;
#else
    #define ZJV_FUZZ_INSNRDM_CLEAN  nop;
    #define ZJV_FUZZ_INSNRDM_ON     nop;
    #define ZJV_FUZZ_INSNRDM_OFF    nop;
#endif

#ifdef ENABLE_MAGIC_DEVICE
    #define MAGIC_JUMP(rs1, rs2)                                            \
        LOAD rs1, MAGIC_RDM_TEXT_ADDR(zero);                                \
        jalr rs2, rs1, 0;
    #define MAGIC_LI(instr, rd, imm, value)     instr rd, imm(zero);
    #define MAGIC_LI_S(instr, rd, imm, value)   instr rd, imm(zero);
    #define MAGIC_LI_D(instr, rd, imm, value)   instr rd, imm(zero);
    #define MAGIC_LA(instr, rd, imm, value)     instr rd, imm(zero);
#else
    #define MAGIC_JUMP(rs1, rs2)                nop;
    #define MAGIC_LI(instr, rd, imm, value)     li rd, value;
    #define MAGIC_LI_S(instr, rd, imm, value)                               \
        li t0, value;                                                       \
        fcvt.s.wu rd, t0;
    #define MAGIC_LI_D(instr, rd, imm, value)                               \
        li t0, value;                                                       \
        fcvt.d.lu rd, t0;
    #define MAGIC_LA(instr, rd, imm, value)     la rd, value;
#endif

#endif
