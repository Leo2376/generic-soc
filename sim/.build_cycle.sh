#!/bin/bash
set -uo pipefail
VERILATOR="${VERILATOR:-$HOME/.local/verilator/bin/verilator}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ROM_HEX="${ROM_HEX_FILE:-$ROOT/fw/rom_sim.hex}"
cd "$ROOT"
mkdir -p build obj_cycle
ARGS=(-Wno-fatal -Wno-ENUMVALUE -Wno-BLKANDNBLK
      +define+GENERIC_SOC_SIM
      +define+FAST_SIM
      +define+ROM_HEX_FILE=\"$ROM_HEX\"
      +define+FLASH_HEX_FILE=\"$ROOT/sw/flash.hex\"
      +define+KERNEL_HEX_FILE=\"$ROOT/sw/kernel_ddr.hex\"
      --top-module tb_cycle --cc --exe --build -j 4 --threads 8 --threads-max-mtasks 8 -CFLAGS -O3
      --Mdir "$ROOT/obj_cycle" -o "$ROOT/build/vsim_cycle"
     )
while read -r d; do ARGS+=("-I$d"); done < build/include_dirs.txt
ARGS+=(-f build/all_files.txt tb/tb_cycle.sv sim/cycle_main.cpp)
exec "$VERILATOR" "${ARGS[@]}" "$@"
