#!/bin/bash
# Verilator lint / elaboration of the generic SoC.
# Usage: sim/lint.sh [-Wno-...] [extra verilator args]
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

ARGS=(-Wno-fatal -Wno-ENUMVALUE -Wno-BLKANDNBLK +define+GENERIC_SOC_SIM --top-module generic_soc)
while read -r d; do ARGS+=("-I$d"); done < build/include_dirs.txt
ARGS+=(-f build/all_files.txt)

exec verilator --lint-only "${EXTRA[@]:-}" "${ARGS[@]}" "$@"
