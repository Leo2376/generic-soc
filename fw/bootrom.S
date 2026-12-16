# generic-soc boot ROM bring-up stub (RV64)
# Prints a banner on the UART (0x10000000, THRE at +0x08 bit5), then idles.
# Replaced by the OpenSBI/Linux loader in a later milestone.

    .section .text.init
    .globl _start
_start:
    li      sp, 0x20004000          # top of on-chip SRAM (128 KB @ 0x2000_0000)

    la      a0, banner
1:  lbu     a1, 0(a0)
    beqz    a1, 2f
    jal     putc
    addi    a0, a0, 1
    j       1b

2:  # ---- DDR smoke test through the serial link pair ----
    # write patterns to 0x8000_0000, read back, compare
    li      t0, 0x80000000
    li      t1, 0x12345678
    sw      t1, 0(t0)
    li      t3, 0
    li      t4, 16
1:  slli    t6, t3, 2
    li      t5, 0x80000010
    add     t5, t5, t6
    sw      t3, 0(t5)
    addi    t3, t3, 1
    blt     t3, t4, 1b

    lw      t5, 0(t0)                # read back the pattern
    xor     t6, t5, t1
    bnez    t6, ddr_fail

    li      t3, 0
    li      t4, 16
2:  slli    t6, t3, 2
    li      t5, 0x80000010
    add     t5, t5, t6
    lw      t6, 0(t5)
    bne     t6, t3, ddr_fail
    addi    t3, t3, 1
    blt     t3, t4, 2b

    la      a0, ddr_ok
    j       3f
ddr_fail:
    la      a0, ddr_bad
3:  lbu     a1, 0(a0)
    beqz    a1, 4f
    jal     putc
    addi    a0, a0, 1
    j       3b

4:  # ping the GPIO outputs (LEDs) once, then sleep
    li      t0, 0x10020000          # GPIO base
    li      t1, 0xaa
    sw      t1, 0x00(t0)             # GPIO_OUT
    li      t1, 0xFF
    sw      t1, 0x04(t0)             # GPIO_OE

5:  wfi
    j       5b

putc:                                # a1 = char
    li      t2, 0x10000000          # UART base
1:  lbu     t3, 0x05(t2)             # LSR (16550 layout)
    andi    t3, t3, 0x20             # THRE
    beqz    t3, 1b                   # wait THRE
    sb      a1, 0x00(t2)             # THR
    ret

    .section .rodata
banner:
    .ascii "generic-soc: CVA6 alive\n\0"
ddr_ok:
    .ascii "ddr: ok via serial link\n\0"
ddr_bad:
    .ascii "ddr: FAIL\n\0"
