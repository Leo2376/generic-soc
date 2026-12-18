/* S-mode test "kernel" for loader validation, wrapped in a standard Linux
 * Image header: text_offset = 0x200000, magic "RISCV\0\0\0" @0x38. The boot
 * ROM must PLACE it at RAM base + 0x200000 = 0x80200000 and enter at the
 * Image start (0x80200000), a0=hartid, a1=DTB. Prints "SBI ok\n" through
 * the SBI legacy console (ecall), then idles. Position-independent: the
 * copy address does not matter to the code itself. */
    .section .text
    .globl _start
_start:
    j       1f                      /* 0x00: entry stub, jumps past header */
    .word   0                       /* 0x04: code1 */
    .quad   0x200000                /* 0x08: text_offset */
    .quad   0x1000                  /* 0x10: image_size (unused by ROM) */
    .quad   0                       /* 0x18: flags */
    .word   2                       /* 0x20: version */
    .word   0                       /* 0x24: res1 */
    .quad   0                       /* 0x28: res2 */
    .quad   0                       /* 0x30: res3 */
    .ascii  "RISCV\0\0\0"           /* 0x38: magic + res4 */
1:
    la      s0, msg                 /* s0: SBI calls may clobber t0-t6 (ABI) */
2:  lbu     a0, 0(s0)
    beqz    a0, 3f
    li      a7, 1                   /* legacy putchar */
    ecall
    addi    s0, s0, 1
    j       2b
3:  wfi
    j       3b

msg:
    .ascii "SBI ok\n\0"
