#!/bin/bash
# Build an MCS image for the Nexys4 DDR 16 MB QSPI flash and (optionally)
# program it over JTAG.
#
# Layout:
#   0x000000    FPGA bitstream
#   0x400000    Linux kernel Image (boot ROM copies it to 0x80000000)
#   0x800000    (reserved: legacy initramfs slot, unused -- the initramfs is
#                bundled into the kernel Image)
#   0xA00000    "N4DR" header: magic, kernel_size, initramfs_size, dtb_size
#   0xB00000..  free (flashdisk)
#
# Usage: make_mcs.sh [kernel Image]      (default: sw/linux-build/.../Image)
#        make_mcs.sh --program <Image>   ... and program the flash over JTAG
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VIVADO="${VIVADO:-/home/leo/prj/2025.2/Vivado/bin/vivado}"
BIT="$ROOT/fpga/build/generic_soc_n4ddr.bit"
OUT="$ROOT/fpga/build/generic_soc_n4ddr.mcs"

PROG=0
if [ "${1:-}" = "--program" ]; then PROG=1; shift; fi
KERNEL="${1:-$ROOT/sw/linux-build/arch/riscv/boot/Image}"
[ -f "$KERNEL" ] || { echo "kernel not found: $KERNEL"; exit 1; }
[ -f "$BIT" ]     || { echo "bitstream not found: $BIT"; exit 1; }

python3 - "$KERNEL" "$ROOT/fpga/build/header.bin" <<'EOF'
import sys, struct
kernel = open(sys.argv[1], 'rb').read()
ksize = (len(kernel) + 3) & ~3
open(sys.argv[2], 'wb').write(struct.pack('<IIII', 0x4E344452, ksize, 0, 0))
print(f'header: magic N4DR, kernel {ksize} B, initramfs 0 B')
EOF

cat > "$ROOT/fpga/build/gen_mcs.tcl" <<EOF
write_cfgmem -format mcs -size 16 -interface SPIx1 \\
    -loadbit  {up 0x000000 "$BIT"} \\
    -loaddata {up 0x400000 "$KERNEL" up 0xA00000 "$ROOT/fpga/build/header.bin"} \\
    -force -file "$OUT"
exit 0
EOF
"$VIVADO" -mode batch -nojournal -notrace -source "$ROOT/fpga/build/gen_mcs.tcl" \
    > "$ROOT/fpga/build/mcs.log" 2>&1
grep -q 'Writing' "$ROOT/fpga/build/mcs.log" || { tail -5 "$ROOT/fpga/build/mcs.log"; exit 1; }
echo "wrote $OUT"

if [ "$PROG" = 1 ]; then
    cat > "$ROOT/fpga/build/prog_mcs.tcl" <<EOF
open_hw_manager
connect_hw_server
open_hw_target [lindex [get_hw_targets] 0]
set dev [lindex [get_hw_devices] 0]
current_hw_device \$dev
set cfgmem [create_hw_cfgmem -hw_device \$dev s25fl128sxxxxxx0-spi-x1_x2_x4]
set_property PROGRAM.FILES "$OUT" \$cfgmem
set_property PROGRAM.ADDRESS_RANGE {entire_device} \$cfgmem
set_property PROGRAM.BLANK_CHECK 1 \$cfgmem
set_property PROGRAM.ERASE 1 \$cfgmem
program_hw_cfgmem \$cfgmem
exit 0
EOF
    "$VIVADO" -mode batch -nojournal -notrace -source "$ROOT/fpga/build/prog_mcs.tcl" \
        >> "$ROOT/fpga/build/mcs.log" 2>&1
    grep -q 'Operation completed' "$ROOT/fpga/build/mcs.log" && echo "FLASH PROGRAMMED OK" || { tail -10 "$ROOT/fpga/build/mcs.log"; exit 1; }
fi
