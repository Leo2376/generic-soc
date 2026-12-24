#!/bin/bash
# Build the fast Verilator simulation binary (tb_generic_soc).
# Args file kept in-tree so app restarts can't wipe it.
set -e
cd "$(dirname "$0")/.."
verilator \
  -Wno-fatal -Wno-ENUMVALUE -Wno-BLKANDNBLK \
  +define+GENERIC_SOC_SIM +define+FAST_SIM \
  +define+ROM_HEX_FILE="\"$PWD/fw/rom_sim.hex\"" \
  +define+FLASH_HEX_FILE="\"$PWD/sw/flash.hex\"" \
  +define+KERNEL_HEX_FILE="\"$PWD/sw/kernel_ddr.hex\"" \
  --top-module tb_generic_soc --timing --threads 8 --binary \
  -o "$PWD/build/vsim_fast" \
  -I"$PWD/deps/serial_link/.bender/git/checkouts/axi-027f4d374c643ffc/include" \
  -I"$PWD/deps/serial_link/.bender/git/checkouts/common_cells-9e3acfffbc037bc7/include" \
  -I"$PWD/deps/serial_link/.bender/git/checkouts/apb-0fe75091e8985ab9/include" \
  -I"$PWD/deps/serial_link/.bender/git/checkouts/axi_stream-f735fbbf909d68c9/include" \
  -I"$PWD/deps/serial_link/src/include" \
  -I"$PWD/deps/serial_link/src/regs" \
  -I"$PWD/deps/cva6/core/include" \
  -I"$PWD/deps/cva6/common/local/util" \
  -I"$PWD/deps/cva6/vendor/pulp-platform/obi/include" \
  -I"$PWD/deps/cva6/vendor/pulp-platform/common_cells/include" \
  -I"$PWD/deps/cva6/vendor/pulp-platform/common_cells/src" \
  -I"$PWD/deps/cva6/vendor/pulp-platform/axi/include" \
  -I"$PWD/deps/cva6/core/cache_subsystem/hpdcache/rtl/include" \
  -f build/all_files.txt tb/.tb_generic_soc_fast.sv \
  +define+PULP_USE_LRSC +define+IRQ_TRACE +define+UART_RX_INJECT
echo "built $PWD/build/vsim_fast"
