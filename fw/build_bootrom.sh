#!/bin/bash
# Build the boot ROM image (rom.hex) for the generic SoC.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FW="$ROOT/fw"
CROSS="${CROSS:-riscv64-unknown-elf-}"

# device tree (embedded into the ROM via .incbin)
# override with DTS=... (e.g. sw/n4ddr-sim.dts for the verilator build)
DTS="${DTS:-$ROOT/sw/n4ddr.dts}"
# GENERIC_SOC_SIM_QUAD=1 -> sim-only ROM: quad fast-read (0x6B) for the
# verilator run (TB flash model QU_EN=1). Real flash keeps x1 (QU bit 0).
# GENERIC_SOC_DEBUG_TRAP=1 -> medeleg=0: kernel exceptions are reported on
# the UART (mcause/mepc/mtval + hang) instead of delegated to S-mode.
EXTRA_DEFS=""
if [ "${GENERIC_SOC_SIM_QUAD:-0}" = "1" ]; then
    EXTRA_DEFS="$EXTRA_DEFS -DGENERIC_SOC_SIM_QUAD"
fi
if [ "${GENERIC_SOC_DEBUG_TRAP:-0}" = "1" ]; then
    EXTRA_DEFS="$EXTRA_DEFS -DGENERIC_SOC_DEBUG_TRAP"
fi
# FLASH_LAYOUT=axau15: 32 MiB flash, 5.35 MiB bitstream -> kernel @0x600000,
# header @0xC00000 (Nexys4 defaults: kernel @0x400000, header @0xA00000).
if [ "${FLASH_LAYOUT:-}" = "axau15" ]; then
    EXTRA_DEFS="$EXTRA_DEFS -DFLASH_KERNEL_ADDR=0x600000 \
-DFLASH_INITRD_ADDR=0xA00000 -DFLASH_HDR_ADDR=0xC00000"
fi
if command -v dtc >/dev/null; then
    dtc -I dts -O dtb -o "$FW/n4ddr.dtb" "$DTS"
fi

"${CROSS}gcc" -march=rv64imac_zicsr_zifencei -mabi=lp64 -nostdlib -nostartfiles \
    -fno-pie -no-pie -Wl,--build-id=none \
    -I "$FW" $EXTRA_DEFS \
    -T "$FW/bootrom.ld" -o "$FW/bootrom.elf" "$FW/bootrom.S"
"${CROSS}objcopy" -O binary "$FW/bootrom.elf" "$FW/bootrom.bin"

# binary -> verilog hex (one 32-bit word per line, little endian, padded)
# GENERIC_SOC_SIM_QUAD=1 writes fw/rom_sim.hex (sim-only quad variant) and
# leaves fw/rom.hex (the x1 hardware ROM) untouched.
OUT="$FW/rom.hex"
if [ "${GENERIC_SOC_SIM_QUAD:-0}" = "1" ]; then
    OUT="$FW/rom_sim.hex"
fi
python3 - "$FW/bootrom.bin" "$OUT" <<'EOF'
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
echo "wrote $OUT ($(wc -l < "$OUT") words)"
