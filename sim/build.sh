#!/bin/bash
# Build and run the generic SoC simulation with verilator.
VERILATOR="${VERILATOR:-$HOME/.local/verilator/bin/verilator}"
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

mkdir -p build
ARGS=(-Wno-fatal -Wno-ENUMVALUE -Wno-BLKANDNBLK
      +define+GENERIC_SOC_SIM
      +define+ROM_HEX_FILE=\"$ROOT/fw/rom.hex\"
      +define+FLASH_HEX_FILE=\"$ROOT/sw/flash.hex\"
      --top-module tb_generic_soc
      --timing --binary -o "$ROOT/build/vsim"
     )
while read -r d; do ARGS+=("-I$d"); done < build/include_dirs.txt
ARGS+=(-f build/all_files.txt tb/tb_generic_soc.sv)

exec "$VERILATOR" "${ARGS[@]}" "$@"
