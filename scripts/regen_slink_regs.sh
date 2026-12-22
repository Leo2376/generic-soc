#!/bin/bash
# Regenerate the serial_link APB register files (deps/serial_link/src/regs/)
# with the SoC's 4-channel configuration.
#
# These files are checked into the serial_link submodule as upstream generated
# them (NumChannels=1); the SoC uses NumChannels=4, so after any submodule
# update/checkout they must be regenerated or the slink register decode (APB
# slaves 4/5 in the core's AXI-Lite decoder) reverts to 1 channel.
#
# Requires: uv (creates/uses deps/serial_link/.venv with peakrdl) and bender.
#
#   scripts/regen_slink_regs.sh            # NumChannels=4 (SoC default)
#   scripts/regen_slink_regs.sh 8          # custom channel count
#
# Verified: output is byte-identical to the working board-validated files.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SL="$ROOT/deps/serial_link"
NCH="${1:-4}"

cd "$SL"
~/.local/bin/uv run make -f slink.mk slink-gen-regs \
    SLINK_ROOT="$SL" SLINK_NUM_CHANNELS="$NCH"

echo "regenerated (NumChannels=$NCH):"
git -C "$SL" status --short src/regs/ .generated
