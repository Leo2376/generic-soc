/* generic-soc boot ROM (RV64): bring-up banner + Linux loader + minimal SBI.
 *
 * Boot flow:
 *   1. print banner, smoke-test DDR through the serial link pair
 *   2. read the flash header (offset 0xA00000): magic, kernel size,
 *      initramfs size (little-endian 32-bit words)
 *   3. QSPI x4 fast-read kernel -> 0x80000000, initramfs -> 0x84000000
 *   4. copy the embedded DTB -> 0x82200000
 *   5. trampoline to S-mode: PMP all-memory, delegate traps/interrupts,
 *      mepc = kernel entry, a0 = hartid 0, a1 = DTB; mret
 *   6. M-mode trap handler implements a minimal SBI: legacy console
 *      putchar, BASE (spec 0.2), TIME (set_timer via mtimecmp + MTI->STIP),
 *      IPI (msip for hart 0), RFNC (fence), SRST (reboot).
 *
 * Memory map used (see generic_soc_pkg):
 *   boot ROM  0x00010000   CLINT 0x02000000 (mtime@0, mtimecmp@8, msip@0x10)
 *   UART      0x10000000   QSPI   0x10010000   GPIO 0x10020000
 *   OC SRAM   0x20000000   DDR    0x80000000 (128 MB)
 *
 * OC SRAM scratch layout:
 *   0x20001000..0x2000100F  flash header readout
 *   0x20001004/08           SBI timer deadline (reused after loading)
 *   0x20001100..            SBI trap handler register save area (9 words:
 *                           t0-t6, a0, a1)
 */

/* Flash layout (override via -D for other boards; defaults = Nexys4 DDR).
 * AXAU15 (32 MiB flash, 5.35 MiB bitstream) uses:
 *   -DFLASH_KERNEL_ADDR=0x600000 -DFLASH_INITRD_ADDR=0xA00000 \
 *   -DFLASH_HDR_ADDR=0xC00000                                    */
#ifndef FLASH_HDR_ADDR
#define FLASH_HDR_ADDR    0xA00000
#endif
#ifndef FLASH_KERNEL_ADDR
#define FLASH_KERNEL_ADDR 0x400000
#endif
#ifndef FLASH_INITRD_ADDR
#define FLASH_INITRD_ADDR 0x800000
#endif

    .section .text.init
    .globl _start
_start:
    csrw    mie, zero               /* no M interrupts until SBI arms the timer */
    li      sp, 0x20004000          /* top of on-chip SRAM (128 KB) */

    la      a0, banner
    jal     puts

    /* DDR test: 32 KB write + verify through the serial link pair. The
     * old 16-byte smoke test never left the CVA6's write-back cache, so
     * it never exercised a real DDR write burst (cache eviction); 32 KB
     * >> 16 KB cache forces evictions and read-back misses. */
    li      t3, 0                   /* index */
#ifdef GENERIC_SOC_SIM_QUAD
    li      t4, 16                  /* short smoke test in Verilator */
#else
    li      t4, 8192                /* words: 32 KB on hardware */
#endif
    li      t2, 0x80010000
1:  slli    t6, t3, 2
    add     t5, t2, t6
    sw      t3, 0(t5)
    addi    t3, t3, 1
    blt     t3, t4, 1b

    li      t3, 0
2:  slli    t6, t3, 2
    add     t5, t2, t6
    lw      t6, 0(t5)
    bne     t6, t3, ddr_fail
    addi    t3, t3, 1
    blt     t3, t4, 2b

    la      a0, ddr_ok
    jal     puts

    /* flash bring-up diagnostic: read the bitstream sync words at 0x20
     * (known non-FF content: bb000000 44002211 00000001 00000001 per the
     * openFPGALoader dump). ff ff ff ff here means the flash is not
     * responding to user-logic SPI at all (CCLK/CS path), not a bad
     * header address. */
    li      a0, 0x20001000
    li      a1, 0x000020
    li      a2, 16
    jal     qspi_read
    la      a0, sync_str
    jal     puts
    li      t0, 0x20001000
    lw      a1, 0(t0)
    jal     hexpw
    la      a0, sp_str
    jal     puts
    lw      a1, 4(t0)
    jal     hexpw
    la      a0, nl_str
    jal     puts
    /* ---- IALIGN=16 fetch test: 32-bit instrs at 2-mod-4 addresses ----
     * The kernel contains auipc/amoor.d at 2-mod-4 addresses (legal RVC).
     * A fetch bug there = the kernel dies in boot_cpu_init with an
     * illegal-instruction whose mtval is the instruction shifted by 2. */
    .align  2
    c.nop                           /* pc becomes 4k+2 */
1:  .option push
    .option norvc
    auipc   t0, 0                   /* 4-byte instr at 2-mod-4 */
    .option pop
    la      t1, 1b
    beq     t0, t1, 2f
    la      a0, auipc_bad
    jal     puts
    j       3f
2:  la      a0, auipc_ok
    jal     puts
3:
    li      a3, 0x20001200          /* test word in OC SRAM */
    sw      zero, 0(a3)
    li      a5, 0x55
    .align  2
    c.nop
4:  .option push
    .option norvc
    amoor.d a4, a5, (a3)            /* AMO encoded at a 2-mod-4 address */
    .option pop
    lw      t0, 0(a3)
    li      t1, 0x55
    beq     a4, zero, 5f
    j       6f
5:  bne     t0, t1, 6f
    la      a0, amo_ok
    jal     puts
    j       7f
6:  la      a0, amo_bad
    jal     puts
    la      a0, sp_str
    jal     puts
    mv      a1, a4
    jal     hexpw
    la      a0, sp_str
    jal     puts
    lw      a1, 0(a3)
    jal     hexpw
    la      a0, nl_str
    jal     puts
7:
    j       load_kernel
ddr_fail:
    la      a0, ddr_bad
    jal     puts
    j       hang

/* QSPI streaming read: a0 = dst (word aligned), a1 = flash offset,
 * a2 = length in bytes (multiple of 4). Clobbers t0-t6, t2. */
qspi_read:
    li      t2, 0x10010000          /* QSPI base */
    sw      a1, 0x04(t2)            /* ADDR */
    sw      a2, 0x08(t2)            /* LEN */
    li      t1, 0x200               /* START(9), x1 read (0x03). The flash's
     * QU bit is 0 (openFPGALoader programming leaves it untouched): with
     * QU=0 DQ3 is HOLD#, so a quad (0x6B) transfer asserts HOLD# in the
     * address phase and the device stops responding. 4 MB @ 4.2 MHz SCK
     * x1 is ~8 s, fine for boot. */
#ifdef GENERIC_SOC_SIM_QUAD
    /* sim-only: the TB flash model runs with QU_EN=1, so the quad fast
     * read (0x6B, ctrl_q[8]=1 -> CTRL=0x300) is valid and 4x faster --
     * the 4 MB kernel copy would take hours at x1 in verilator. */
    li      t1, 0x300
#endif
    sw      t1, 0x00(t2)            /* CTRL */
    mv      t3, a0                  /* dst cursor */
    mv      t4, a2                  /* remaining */
qr_wait:
    lw      t5, 0x0C(t2)            /* STATUS */
    andi    t5, t5, 2               /* rx_avail */
    beqz    t5, qr_wait
    lw      t6, 0x10(t2)            /* DATA (32-bit word) */
    sw      t6, 0(t3)
    addi    t3, t3, 4
    addi    t4, t4, -4
    /* progress marker: one '.' per 4 KB copied (t3 - a0 = done bytes).
     * putc clobbers t2/t3, so save them around the call. */
    sub     t6, t3, a0
    li      t5, 0xFFFF
    and     t5, t5, t6              /* (t3-a0) % 65536 == 0 ? */
    bnez    t5, 5f
    li      a1, '.'
    mv      t5, ra
    sw      t2, -4(sp)
    sw      t3, -8(sp)
    jal     ra, putc
    lw      t2, -4(sp)
    lw      t3, -8(sp)
    mv      ra, t5
5:
    bgtz    t4, qr_wait
    ret

/* load kernel + initramfs from flash, copy DTB, trampoline to S-mode */
load_kernel:
    li      a0, 0x20001000          /* scratch in OC SRAM */
    li      a1, FLASH_HDR_ADDR
    li      a2, 16
    jal     qspi_read
    li      t0, 0x20001000
    lw      t1, 0(t0)               /* magic */
    li      t2, 0x4E344452          /* "N4DR" */
    bne     t1, t2, hdr_fail
    lw      s1, 4(t0)               /* kernel size */
    lw      s2, 8(t0)               /* initramfs size */

    /* pad sizes to multiples of 4 */
    addi    t0, s1, 3
    andi    s1, t0, -4
    addi    t0, s2, 3
    andi    s2, t0, -4

    /* kernel load address = RAM base + text_offset. The standard Linux
     * Image header (magic "RISCV\0\0\0" @0x30) carries text_offset @0x08:
     * the Image must be PLACED there and the entry point is the Image
     * start (its first bytes are a real entry stub: "MZ" + j 0x1084).
     * Entering at RAM base + 0x200000 with the Image at RAM base would
     * execute 2 MB into the copy -- silent crash. Raw test kernels
     * without the Image header load at 0x80000000. */
    li      s3, 0x80000000
    li      a0, 0x20001000          /* scratch: first 64 bytes of the Image */
    li      a1, FLASH_KERNEL_ADDR
    li      a2, 64
    jal     qspi_read
    li      t0, 0x20001000
    lw      t1, 0x30(t0)            /* magic "RISCV\0\0\0" @0x30 (u64 0x5643534952) */
    li      t2, 0x43534952          /* "RISC" */
    bne     t1, t2, 3f
    lw      t1, 0x34(t0)
    li      t2, 0x00000056          /* "V\0\0\0" */
    bne     t1, t2, 3f
    lw      t1, 0x08(t0)            /* text_offset (low word) */
    add     s3, s3, t1
3:
    /* kernel -> RAM base + text_offset */
#ifndef GENERIC_SOC_SIM_QUAD
    mv      a0, s3
    li      a1, FLASH_KERNEL_ADDR
    mv      a2, s1
    jal     qspi_read
#endif
    /* initramfs -> 0x84000000 (skip when absent: a zero-length QSPI
     * transfer would still deliver one garbage word) */
    beqz    s2, no_initrd
    li      a0, 0x84000000
    li      a1, FLASH_INITRD_ADDR
    mv      a2, s2
    jal     qspi_read
no_initrd:

    /* DTB -> 0x82200000 */
    la      t0, _dtb_start
    li      t1, 0x82200000
1:  lw      t2, 0(t0)
    sw      t2, 0(t1)
    addi    t0, t0, 4
    addi    t1, t1, 4
    la      t3, _dtb_end
    blt     t0, t3, 1b

    la      a0, booting
    jal     puts

    j       trampoline

    la      a0, booting
    jal     puts

hdr_fail:
    la      a0, hdr_bad
    jal     puts
    /* print what we actually read: distinguishes a blank (ffffffff)
     * / dead flash from a wrong-but-real read */
    li      t0, 0x20001000
    lw      a1, 0(t0)
    jal     hexpw
    li      a1, ' '
    jal     putc
    lw      a1, 4(t0)
    jal     hexpw
    li      a1, ' '
    jal     putc
    lw      a1, 8(t0)
    jal     hexpw
    la      a0, nl_str
    jal     puts
    j       hang

/* M-mode -> S-mode trampoline */
trampoline:
    /* PMP entry 0: R|W|X, A=NAPOT, L=0; pmpaddr = all ones covers the
     * whole address space (pmpaddr holds addr[55:2]) */
    li      t0, 0x1F
    csrw    pmpcfg0, t0
    li      t1, -1
    csrw    pmpaddr0, t1

    /* delegate S interrupts (SSI=1, STI=5, SEI=9) and exceptions.
     * ecall-from-S (bit 9) must stay in M-mode: it is the SBI entry.
     * Bit 12 (instruction page fault) MUST be delegated: the kernel's MMU
     * trampoline (relocate_enable_mmu) deliberately takes an instruction
     * page fault after loading the trampoline page directory to switch to
     * its virtual address -- an undelegated IPF lands here and the
     * mepc+=4 skip corrupts the kernel (silent crash). */
    li      t0, 0x222
    csrw    mideleg, t0
    li      t0, 0xB1FF
    csrw    medeleg, t0
#ifdef GENERIC_SOC_DEBUG_TRAP
    /* DEBUG build: delegate ONLY the instruction page fault (bit 12, used
     * by the kernel's MMU trampoline); every other kernel exception lands
     * in the ROM handler and is reported (see sbi_exc). */
    li      t0, 0x1000
    csrw    medeleg, t0
#endif

    /* enable S-mode access to cycle/time/instret + HPM counters.
     * Without this the kernel's rdtime (csrr time) takes an illegal
     * instruction trap (mcounteren reset = 0) in supervisor mode. */
    li      t0, -1
    csrw    mcounteren, t0

    /* SBI trap vector and scratch base.  mscratch preserves the interrupted
     * t6 while the handler uses t6 as its OC SRAM base register. */
    li      t0, 0x20001100
    csrw    mscratch, t0
    la      t0, sbi_handler
    csrw    mtvec, t0

    /* disarm the machine timer (mtimecmp = -1) */
    li      t0, 0x02000008
    li      t1, -1
    sw      t1, 0(t0)
    sw      t1, 4(t0)

    /* enter S-mode: mstatus.MPP[12:11] = 01 */
    li      t0, 0x800
    csrs    mstatus, t0
    /* kernel entry: the Image load address (s3 = RAM base + text_offset)
     * when the standard Linux Image header magic ("RISCV\0\0\0" @0x30) is
     * present, else 0x80000000 (raw test kernel) */
    lw      t1, 0x30(s3)
    li      t2, 0x43534952          /* "RISC" */
    bne     t1, t2, 1f
    lw      t1, 0x34(s3)
    li      t2, 0x00000056          /* "V\0\0\0" */
    bne     t1, t2, 1f
    j       2f
1:  li      s3, 0x80000000
2:
    csrw    mepc, s3                /* kernel entry */
    li      a0, 0                   /* hartid */
    li      a1, 0x82200000          /* DTB */
    mret

hang:
    wfi
    j       hang

/* SBI: M-mode trap handler (mtvec, direct mode).
 * Saves/restores t0-t5, a0-a2 to the OC SRAM scratch area.  The interrupted
 * t6 is kept in mscratch while t6 is the scratch base register.  This is
 * required for transparent timer interrupts: clobbering t6 here otherwise
 * corrupts kernels that are using it as a memcpy/memset destination.
 * MUST stay 4-byte aligned: mtvec[1:0] is the trap mode -- an unaligned
 * address makes it nonzero (e.g. 2 = vectored), and the vectored base
 * then points at an arbitrary word of the ROM. */
    .align 2
sbi_handler:
    /* Atomically replace t6 with the scratch base and save its old value in
     * mscratch.  No register is clobbered before its value is preserved. */
    csrrw   t6, mscratch, t6
    /* Full 64-bit save: sw/lw would zero-extend the upper half of the
     * interrupted context on restore (seen as Linux __memset t0/a0
     * truncated to 0x00000000_8698xx). Slots spaced 8 bytes. */
    sd      t0, 0(t6)
    sd      t1, 8(t6)
    sd      t2, 16(t6)
    sd      t3, 24(t6)
    sd      t4, 32(t6)
    sd      t5, 40(t6)
    sd      a0, 48(t6)
    sd      a1, 56(t6)
    sd      a2, 72(t6)
    csrr    t0, mcause
    sd      t0, 64(t6)
    bgez    t0, sbi_exc             /* exception */

    /* interrupts: only MTI (0x8000000000000007) expected */
    li      t1, 0x8000000000000007
    bne     t0, t1, sbi_ret

    /* timer fired: reached the deadline? */
    li      t2, 0x02000000          /* CLINT */
    lw      t3, 0(t2)               /* mtime lo */
    lw      t4, 4(t2)               /* mtime hi */
    li      t2, 0x20001004          /* deadline */
    lw      t5, 0(t2)
    lw      a2, 4(t2)
    bgtu    t4, a2, sbi_timer_fire
    bltu    t4, a2, sbi_timer_rearm
    bltu    t3, t5, sbi_timer_rearm
sbi_timer_fire:
    /* inject STIP (delegated: S-mode takes the timer interrupt) */
    li      t0, 32                  /* MIP_STIP = bit 5 */
    csrs    mip, t0
    /* disarm MTI */
    li      t0, 0x02000008
    li      t1, -1
    sw      t1, 0(t0)
    sw      t1, 4(t0)
    li      t0, 128                 /* mie.MTIE = bit 7 */
    csrrc   zero, mie, t0
    j       sbi_ret
sbi_timer_rearm:
    li      t0, 0x02000008
    sw      t5, 0(t0)
    sw      a2, 4(t0)
    j       sbi_ret

sbi_exc:
    li      t1, 9
    bne     t0, t1, sbi_ret
    /* a7 = extension, a6 = function. a7==0 = legacy set_timer (v0.1) */
    beqz    a7, sbi_time
    li      t1, 0x10                /* BASE */
    beq     a7, t1, sbi_base
    li      t1, 0x54494D45          /* TIME */
    beq     a7, t1, sbi_time
    li      t1, 0x01                /* legacy console putchar */
    beq     a7, t1, sbi_putchar
    li      t1, 0x735049            /* IPI */
    beq     a7, t1, sbi_ipi
    li      t1, 0x53525354          /* SRST */
    beq     a7, t1, sbi_reset
    li      t1, 0x52464E43          /* RFNC */
    beq     a7, t1, sbi_fence
    li      a0, -2                  /* NOT_SUPPORTED */
    j       sbi_ret
sbi_base:
    beqz    a6, 1f                  /* fid 0: spec version */
    li      t1, 3
    beq     a6, t1, 2f              /* fid 3: probe extension */
    li      a0, 0                   /* fid 1-4: impl id/vendor/arch = 0 */
    li      a1, 0
    j       sbi_ret
1:  li      a0, 0                   /* fid 0: spec version v2.0 */
    li      a1, 2
    j       sbi_ret                 /* MUST jump: falling through into
                                     * sbi_time clobbers a0/a1 with the
                                     * timer return values (0,0), which
                                     * made the kernel detect SBI v0.1. */
2:  /* fid 3: PROBE_EXTENSION, a0 = ext ID; return a1=1 if supported */
    li      t1, 0x54494D45          /* TIME */
    beq     a0, t1, 3f
    li      t1, 0x735049            /* IPI */
    beq     a0, t1, 3f
    li      t1, 0x52464E43          /* RFNC */
    beq     a0, t1, 3f
    li      t1, 0x53525354          /* SRST */
    beq     a0, t1, 3f
    li      a0, 0                   /* not supported */
    li      a1, 0
    j       sbi_ret
3:  li      a0, 0                   /* supported */
    li      a1, 1
    j       sbi_ret
sbi_time:
    /* deadline (64-bit) in a0 (arg0); stash and arm the M timer.
     * NOTE: the kernel passes the full 64-bit deadline in a0, with a1=0
     * (arg1). Store a0[31:0] as lo and a0[63:32] as hi -- NOT a1. */
    li      t2, 0x20001004
    sw      a0, 0(t2)               /* deadline lo = a0[31:0] */
    srli    t1, a0, 32
    sw      t1, 4(t2)               /* deadline hi = a0[63:32] */
    li      t2, 0x02000000      /* CLINT */
    lw      t3, 0(t2)           /* mtime lo */
    lw      t4, 4(t2)           /* mtime hi */
    li      t2, 0x20001004
    lw      t5, 0(t2)           /* deadline lo */
    lw      a2, 4(t2)           /* deadline hi */
    bgtu    t4, a2, 1f
    bltu    t4, a2, 2f
    bltu    t3, t5, 2f
1:  li      t0, 32              /* deadline passed: inject STIP now */
    csrs    mip, t0
    li      a0, 0               /* v0.2 return: error=0 */
    li      a1, 0
    j       sbi_ret
2:  li      t0, 0x02000008      /* mtimecmp */
    sw      t5, 0(t0)
    sw      a2, 4(t0)
    li      t0, 128             /* mie.MTIE */
    csrs    mie, t0
    li      t0, 32              /* clear injected STIP: S-mode sip.STIP is
                                 * read-only (no Sstc), so only M-mode can
                                 * retract the pending timer IRQ; otherwise
                                 * the first injected STIP storm forever */
    csrc    mip, t0
    li      a0, 0               /* v0.2 return: error=0 */
    li      a1, 0
    j       sbi_ret
sbi_putchar:
    mv      a1, a0
    jal     putc
    li      a0, 0
    j       sbi_ret
sbi_ipi:
    beqz    a0, 1f                  /* hart 0 only */
    li      a0, -3                  /* INVALID_PARAM */
    j       sbi_ret
1:  li      t0, 0x02000010          /* msip */
    li      t1, 1
    sw      t1, 0(t0)
    li      a0, 0
    j       sbi_ret
sbi_reset:
    j       _start                  /* warm reboot (ROM re-runs) */
sbi_fence:
    fence.i
    li      a0, 0
    j       sbi_ret
sbi_ret:
    csrr    t0, mcause
    bgez    t0, sbi_ret_exc
    /* interrupt: fully transparent, restore the interrupted context.
     * t6 is still the scratch base here; a2 is restored before the final
     * mscratch swap puts the interrupted t6 back. */
    ld      t0, 0(t6)
    ld      t1, 8(t6)
    ld      t2, 16(t6)
    ld      t3, 24(t6)
    ld      t4, 32(t6)
    ld      t5, 40(t6)
    ld      a0, 48(t6)
    ld      a1, 56(t6)
    ld      a2, 72(t6)
    csrrw   t6, mscratch, t6
    mret
sbi_ret_exc:
    /* SBI call: a0/a1 carry the result; t0-t6 are caller-clobbered per
     * the RISC-V ABI. Advance mepc past the ecall and restore mscratch. */
    csrr    t0, mepc
    addi    t0, t0, 4
    csrw    mepc, t0
    csrrw   t6, mscratch, t6
    mret

/* UART: 16550 layout, LSR at +0x05 (THRE = bit 5) */
puts:                                /* a0 = string; clobbers t4, t5, a1 */
    mv      t4, a0
    mv      t5, ra                   /* keep the caller's return address:
                                        the inner jal ra, putc clobbers ra */
1:  lbu     a1, 0(t4)
    beqz    a1, 2f
    jal     ra, putc
    addi    t4, t4, 1
    j       1b
2:  jr      t5

putc:                                /* a1 = char */
    li      t2, 0x10000000          /* UART base */
1:  lbu     t3, 0x05(t2)            /* LSR */
    andi    t3, t3, 0x20            /* THRE */
    beqz    t3, 1b
    sb      a1, 0x00(t2)            /* THR */
    ret

hexpw:                               /* a1 = word; prints 8 hex digits */
    mv      s3, a1                   /* keep the word (a1 doubles as the
                                        char argument to putc) */
    mv      t4, ra
    li      t5, 8
    li      t6, 28
1:  srl     a0, s3, t6
    andi    a0, a0, 0xf
    li      t2, 10
    blt     a0, t2, 2f
    addi    a0, a0, 'a'-10-'0'
2:  addi    a0, a0, '0'
    mv      a1, a0                  /* putc takes the char in a1 */
    jal     ra, putc
    addi    t6, t6, -4
    addi    t5, t5, -1
    bnez    t5, 1b
    jr      t4

    .section .rodata
banner:
    .ascii "generic-soc boot ROM loader\n\0"
ddr_ok:
    .ascii "ddr: ok 32K verified\n\0"
ddr_bad:
    .ascii "ddr: FAIL\n\0"
booting:
    .ascii "booting linux from qspi...\n\0"
hdr_bad:
    .ascii "flash header: bad magic\n\0"
nl_str:
    .ascii "\n\0"
sp_str:
    .ascii " \0"
sync_str:
    .ascii "flash@0x20: \0"
dbg_at:
    .ascii "@\0"
dbg_colon:
    .ascii ":\0"
exc_str:
    .ascii "TRAP mcause=\0"
auipc_ok:
    .ascii "align: auipc@2mod4 OK\n\0"
auipc_bad:
    .ascii "align: auipc@2mod4 BAD\n\0"
amo_ok:
    .ascii "align: amo@2mod4 OK\n\0"
amo_bad:
    .ascii "align: amo@2mod4 BAD\n\0"

    .section .dtb,"a",@progbits
    .incbin "n4ddr.dtb"
