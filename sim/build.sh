#!/bin/bash
# Build and run the generic SoC simulation with verilator.
VERILATOR="${VERILATOR:-$HOME/.local/verilator/bin/verilator}"
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# ROM hex override, e.g. ROM_HEX_FILE=$ROOT/fw/rom_sim.hex (sim-only quad ROM)
ROM_HEX="${ROM_HEX_FILE:-$ROOT/fw/rom.hex}"
cd "$ROOT"

mkdir -p build
ARGS=(-Wno-fatal -Wno-ENUMVALUE -Wno-BLKANDNBLK
      +define+GENERIC_SOC_SIM
      +define+ROM_HEX_FILE=\"$ROM_HEX\"
      +define+FLASH_HEX_FILE=\"$ROOT/sw/flash.hex\"
      +define+KERNEL_HEX_FILE=\"$ROOT/sw/kernel_ddr.hex\"
      --top-module tb_generic_soc
      --timing --trace-fst --trace-structs --binary -o "$ROOT/build/vsim"
     )
while read -r d; do ARGS+=("-I$d"); done < build/include_dirs.txt
ARGS+=(-f build/all_files.txt tb/sd_spi_model.sv tb/tb_generic_soc.sv)

exec "$VERILATOR" "${ARGS[@]}" "$@"
