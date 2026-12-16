# generic-soc status

## What this is

RISC-V SoC per `README.md`: CVA6 (RV64GC, Linux-capable, 16 KB I$ / 16 KB D$,
50 MHz) + 32-bit AXI system bus + PULP serial-link pair (4 channels x 8 lanes
= 72 IF wires) carrying DDR2 traffic + UART / GPIO / CLINT / boot ROM /
on-chip RAM. Target: Digilent Nexys4 DDR (xc7a100t-csg324-1, 128 MB DDR2).

## Repository layout

    rtl/            SoC RTL (this repo's own code + proven IP copied from
                    the serial-test reference, per README: re-copied, not linked)
    rtl/cva6_cfg/   CVA6 configuration package (16+16 KB caches, FPGA rules)
    fpga/           Vivado build (build.tcl, top_n4ddr.sv, xdc, MIG config)
    fw/             boot ROM sources + build script (riscv64 toolchain)
    tb/             verilator testbench
    sim/            build/lint scripts
    scripts/        file-list generation (bender-based)
    deps/           cva6 + serial_link (submodules); serial-test (reference
                    clone, gitignored, not part of the project)

## Architecture

    CVA6 (ariane, 64-bit AXI) -> axi_dw_downsizer 64->32 (pulp axi 0.39)
      -> axi_demux (2 ports, id 5-bit passthrough)
           port 0: DDR window 0x8000_0000+ -> serial_link #1 (4ch x 8 lanes)
                     -- 72 wires, no shared clock --
                   -> serial_link #2 (MIG ui_clk domain) -> Xilinx axi_dwc
                      32->128 -> DDR2 MIG
           port 1: everything else -> axi_to_axi_lite -> axi_lite_decoder
                     0x0001_0000 boot ROM (64 KB, idempotent carve-out)
                     0x0200_0000 CLINT (mtime/mtip/msip)
                     0x1000_0000 UART 16550-style console
                     0x1002_0000 GPIO x8 (Pmod JA + LED mirror 15:8)
                     0x6003_xxxx slink1 regs, 0x6004_xxxx slink2 regs
                     (slots reserved: QSPI 0x1001_0000, TIMER 0x1003_0000,
                      ETH 0x1004_0000, PLIC 0x0C00_0000)

Clock plan: clk100 -> MMCM -> clk_sys 50 MHz (CPU/bus/periph/slink1);
MIG ui_clk drives slink2 + width converter. Only the 72 IF wires cross the
two link instances (source-synchronous forwarded clocks).

## Key build decisions (and why)

- **One AXI namespace**: CVA6's vendored axi/common_cells are NOT compiled.
  CVA6 core only needs axi_pkg typedefs, which are identical in serial_link's
  axi 0.39 checkout. This avoids duplicate-package collisions.
  Serial-link's common_cells (with deprecated/ old-name modules) serves both.
- **serial_link reg files** regenerated with peakrdl for NumChannels=4
  (see deps/serial_link local commit; command in scripts/gen_filelists.sh
  history / git log).
- **hpdcache bufferable patch** (cva6's own verif/patches) applied to the
  hpdcache submodule (local commit).
- **verilator 5.054** required (system 5.020 miscompiles peakrdl's
  unpacked-struct ports). Installed to ~/.local/verilator.
- **bender** required for file-list generation (installed to ~/.local/bin).

## Verified (simulation, verilator)

- Full SoC elaborates and runs (643 modules).
- Boot ROM banner over UART console: `generic-soc: CVA6 alive`.
- DDR smoke test through BOTH serial links: `ddr: ok via serial link`.
- Run: `sim/build.sh && ./build/vsim`

## Not done yet

- QSPI flash interface (slot reserved), timer IP, ethernet IP (ariane-ethernet
  sources available in cva6's corev_apu), PLIC (rv_plic sources available).
- Vivado synthesis/bitstream (fpga/build.tcl ready, first run pending).
- Buildroot Linux image + device tree + OpenSBI-style loader in the boot ROM
  (target: < 8 MB kernel+initramfs, bash on UART).
- FPGA board bring-up.
