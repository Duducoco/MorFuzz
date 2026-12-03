    addi t0, zero, 12
    addi t1, zero, 7
    sub t2, t0, t1
    addi t3, zero, 4
    addi t4, zero, 0
1:  add t4, t4, t2
    addi t3, t3, -1
    bnez t3, 1b
    addi t5, zero, 20
    bne t4, t5, 2f
    j 3f
2:  addi t4, t4, -1
3:  addi zero, zero, 0
