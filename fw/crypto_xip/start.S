.section .entry,"ax"
.global _start
_start:
    la sp, stack_top
    la a0, bss_begin
    la a1, bss_end
1:  bgeu a0, a1, 2f
    sw zero, 0(a0)
    addi a0, a0, 4
    j 1b
2:  call dispatch
    lui t0, 0x10000
    sw a0, 4(t0)
    ebreak
