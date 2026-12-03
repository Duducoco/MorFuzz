#include "riscv_test.h"
RVTEST_RV64M
RVTEST_CODE_BEGIN
.option norvc
.globl precov_begin, precov_end
precov_begin:
    .include "payload.inc"
precov_end:
    RVTEST_PASS
RVTEST_CODE_END
RVTEST_DATA_BEGIN
RVTEST_DATA_END
