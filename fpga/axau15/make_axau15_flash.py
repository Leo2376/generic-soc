#!/usr/bin/env python3
"""Build the AXAU15 combined QSPI flash image (32 MiB, MT25QU256).

Layout (boot ROM with FLASH_LAYOUT=axau15):
    0x000000  FPGA bitstream (generic_soc_axau15.bit, ~5.35 MiB)
    0x600000  Linux kernel Image (sw/linux-build/arch/riscv/boot/Image)
    0xC00000  "N4DR" header: magic, ksize (rounded to 4), initramfs_size=0,
              dtb_size=0 (little-endian u32s; initramfs is embedded in Image)
    rest      0xFF (erased)

Usage: make_axau15_flash.py [bit] [image] [out.bin]
"""
import os
import struct
import sys

ROOT = "/home/leo/prj/github/generic-soc"
BIT = sys.argv[1] if len(sys.argv) > 1 else f"{ROOT}/fpga/build/generic_soc_axau15.bit"
IMAGE = sys.argv[2] if len(sys.argv) > 2 else f"{ROOT}/sw/linux-build/arch/riscv/boot/Image"
OUT = sys.argv[3] if len(sys.argv) > 3 else f"{ROOT}/fpga/build/axau15_flash.bin"

FLASH_SIZE = 32 * 1024 * 1024
BIT_OFF = 0x000000
KERNEL_OFF = 0x600000
HDR_OFF = 0xC00000


def main():
    bit = open(BIT, "rb").read()
    kernel = open(IMAGE, "rb").read()
    assert len(bit) <= KERNEL_OFF, f"bitstream {len(bit)} exceeds 0x{KERNEL_OFF:X} slot"
    assert len(kernel) <= HDR_OFF - KERNEL_OFF, \
        f"kernel {len(kernel)} exceeds 0x{HDR_OFF - KERNEL_OFF:X} slot"
    img = bytearray([0xFF] * FLASH_SIZE)
    img[BIT_OFF:BIT_OFF + len(bit)] = bit
    img[KERNEL_OFF:KERNEL_OFF + len(kernel)] = kernel
    header = struct.pack("<IIII", 0x4E344452, (len(kernel) + 3) & ~3, 0, 0)
    img[HDR_OFF:HDR_OFF + 16] = header
    with open(OUT, "wb") as f:
        f.write(img)
    print(f"wrote {OUT}: bitstream {len(bit)} @0x{BIT_OFF:X}, "
          f"kernel {len(kernel)} @0x{KERNEL_OFF:X}, header @0x{HDR_OFF:X}")


if __name__ == "__main__":
    main()
