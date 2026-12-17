#!/bin/bash
# Generate sw/flash.hex -- the QSPI flash image for simulation.
# Layout (bytes):
#   0x000000    bitstream area (empty in sim)
#   0x400000    kernel image
#   0x800000    initramfs
#   0xA00000    header: magic "N4DR", kernel_size, initramfs_size, dtb_size
#   rest        flashdisk area (empty)
# With two arguments: kernel Image and initramfs. Without: builds a tiny
# S-mode test kernel (SBI putchar) for loader validation.
set -euo pipefail
SW="$(cd "$(dirname "$0")" && pwd)"
HEX="$SW/flash.hex"
CROSS="${CROSS:-riscv64-unknown-elf-}"

if [ $# -ge 2 ]; then
    KERNEL="$1"; INITRD="$2"
else
    "${CROSS}gcc" -march=rv64imac_zicsr_zifencei -mabi=lp64 -nostdlib -nostartfiles \
        -Ttext=0x80000000 -o "$SW/test_kernel.elf" "$SW/test_kernel.S"
    "${CROSS}objcopy" -O binary "$SW/test_kernel.elf" "$SW/test_kernel.bin"
    KERNEL="$SW/test_kernel.bin"; INITRD=/dev/null
fi

python3 - "$HEX" "$KERNEL" "$INITRD" <<'EOF'
import sys, struct
hexf = sys.argv[1]
kernel = open(sys.argv[2], 'rb').read() if sys.argv[2] != '/dev/null' else b''
initrd = open(sys.argv[3], 'rb').read() if sys.argv[3] != '/dev/null' else b''

mem = bytearray(1 << 24)  # 16 MB flash
def put(off, blob):
    mem[off:off+len(blob)] = blob
if kernel:
    put(0x400000, kernel)
if initrd:
    put(0x800000, initrd)
ksize = (len(kernel) + 3) & ~3
isize = (len(initrd) + 3) & ~3
put(0xA00000, struct.pack('<IIII', 0x4E344452, ksize, isize, 0))

with open(hexf, 'w') as f:
    for i in range(0, len(mem), 4):
        f.write(f'{int.from_bytes(mem[i:i+4], "little"):08x}\n')
print(f'wrote {hexf} (kernel {ksize} B, initramfs {isize} B)')
EOF
