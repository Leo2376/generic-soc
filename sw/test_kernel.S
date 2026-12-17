/* S-mode test "kernel" for loader validation: prints "SBI ok\n" through the
 * SBI legacy console (ecall), then idles. Entry 0x80000000, a0=hartid,
 * a1=DTB. */
    .section .text
    .globl _start
_start:
    la      s0, msg                 /* s0: SBI calls may clobber t0-t6 (ABI) */
1:  lbu     a0, 0(s0)
    beqz    a0, 2f
    li      a7, 1                   /* legacy putchar */
    ecall
    addi    s0, s0, 1
    j       1b
2:  wfi
    j       2b

msg:
    .ascii "SBI ok\n\0"
