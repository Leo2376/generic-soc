#!/bin/bash
# Build the boot ROM image (rom.hex) for the generic SoC.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FW="$ROOT/fw"
CROSS="${CROSS:-riscv64-unknown-elf-}"

# device tree (embedded into the ROM via .incbin)
# override with DTS=... (e.g. sw/n4ddr-sim.dts for the verilator build)
DTS="${DTS:-$ROOT/sw/n4ddr.dts}"
if command -v dtc >/dev/null; then
    dtc -I dts -O dtb -o "$FW/n4ddr.dtb" "$DTS"
fi

"${CROSS}gcc" -march=rv64imac_zicsr_zifencei -mabi=lp64 -nostdlib -nostartfiles \
    -I "$FW" \
    -T "$FW/bootrom.ld" -o "$FW/bootrom.elf" "$FW/bootrom.S"
"${CROSS}objcopy" -O binary "$FW/bootrom.elf" "$FW/bootrom.bin"

# binary -> verilog hex (one 32-bit word per line, little endian, padded)
python3 - "$FW/bootrom.bin" "$FW/rom.hex" <<'EOF'
import sys
data = open(sys.argv[1], 'rb').read()
# pad to 4-byte multiple
while len(data) % 4:
    data += b'\x00'
with open(sys.argv[2], 'w') as f:
    for i in range(0, len(data), 4):
        w = int.from_bytes(data[i:i+4], 'little')
        f.write(f'{w:08x}\n')
EOF
echo "wrote $FW/rom.hex ($(wc -l < "$FW/rom.hex") words)"
