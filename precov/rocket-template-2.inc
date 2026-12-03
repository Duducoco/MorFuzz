    addi t0, zero, 3
    addi t1, zero, 10
    and t2, t0, t1
    addi t3, zero, 5
    addi t4, zero, 0
1:  add t4, t4, t2
    addi t3, t3, -1
    bnez t3, 1b
    addi t5, zero, 10
    bne t4, t5, 2f
    j 3f
2:  addi t4, t4, -1
3:  addi zero, zero, 0
