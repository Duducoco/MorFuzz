    addi t0, zero, 9
    addi t1, t0, 6
    or t2, t0, t1
    addi t3, zero, 2
    addi t4, zero, 0
1:  add t4, t4, t2
    addi t3, t3, -1
    bnez t3, 1b
    addi t5, zero, 30
    bne t4, t5, 2f
    j 3f
2:  addi t4, t4, -1
3:  addi zero, zero, 0
