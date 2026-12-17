/* Linker script: boot ROM at 0x0001_0000 (64 KB), as mapped in generic_soc_pkg */
OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
    ROM (rx)  : ORIGIN = 0x00010000, LENGTH = 64K
}

SECTIONS
{
    .text : { KEEP(*(.text.init)) *(.text*) } > ROM
    .rodata : { *(.rodata*) *(.srodata*) } > ROM
    .dtb : {
        . = ALIGN(4);   /* CVA6 traps on unaligned loads: keep the DTB
                           copy loop's lw's 4-byte aligned */
        _dtb_start = .;
        KEEP(*(.dtb))
        _dtb_end = .;
    } > ROM
}
