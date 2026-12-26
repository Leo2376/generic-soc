# AXAU15 bring-up status (branch `axau15`)

Board: Alinx AXAU15 — XCAU15P-2FFVB676I (UltraScale+, `xcau15p-ffvb676-2-i`).
Manual: `deps/AXAU15_User_Manual_V1.0.pdf` (44 pp., V1.0). Pin tables are
authoritative; prose is machine-translated and sloppy.
Tools: Vivado 2025.2 at `/home/leo/prj/2025.2/Vivado/bin/vivado`;
JTAG = Digilent USB cable 0403:**6014** → `openFPGALoader -c digilent_hs3`
(NOT `-c digilent`, which maps to PID 6010 and fails); UART (CP2102N) =
`/dev/ttyUSB1`, 115200 8N1. `leo` is in `dialout`.

## Status: CVA6 SoC boots from QSPI flash, Linux reaches a shell (2026-12-25)

Timestamped UART capture from a JTAG reset (flash content untouched):
boot ROM banner → `ddr: ok 32K verified` → kernel load from QSPI →
Linux 6.12.47 → BusyBox `~ #` prompt at ~163 s. The long silences are slow
initcalls, not hangs: ~30 s after the PLIC print, ~90 s of silent
`do_initcalls` after `clk: Disabling unused clocks` (DTB has no clock
providers; nothing is wrong there). Full log pattern in
`fpga/axau15/listen_ts.py` output.

## Done and verified on silicon

- **Board test** (`fpga/axau15/top_axau15_test.sv`, `axau15_test.xdc`):
  200 MHz differential SYS_CLK (T24/U24, BANK65 MRCC) → clk_wiz → 50 MHz;
  LED1 blink, UART echo PASS. Root cause of the first UART failures:
  Vivado 2025.2 clk_wiz needs `CONFIG.PRIM_IN_FREQ` (MHz);
  `CONFIG.MMCM_CLKIN1_PERIOD` is DISABLED and silently ignored
  (warning IP_Flow 19-3374).
- **DDR4 MIG test** (`top_axau15_migtest.sv`): calibration completes,
  AXI write/read-back 2 KiB → `MIG PASS ERR 0000`. `mig_ultra` is removed
  in Vivado 2025.2 — use `xilinx.com:ip:ddr4:2.2`, part
  `MT40A512M16LY-075` (board part -062EIT not in catalog; same 512M×16 LY
  family, 1200 MT/s), DataWidth 16, AxiDataWidth 128, InputClockPeriod
  4998 (ps; IP divides internally → ui_clk 300 MHz), System_Clock
  `No Buffer`. DDR XDC: `adr[16:14]` → RAS_B H21 / CAS_B H22 / WE_B K26,
  `adr[13:0]` → A0–A13; PACKAGE_PIN only — IP auto-applies
  SSTL12_DCI/POD12_DCI/DIFF_POD12_DCI for BANK66.
- **SoC port** (`top_alinxU15.sv`, `axau15.xdc`, `build_axau15.tcl`):
  clk_sys 30 MHz (same as Nexys4, DTB clocks unchanged), WNS +0.203 ns,
  TNS 0. QSPI user access goes through STARTUPE3 (DO/DI/DTS/FCSBO/
  USRCCLKO) — UltraScale+ config pins take no PACKAGE_PIN. XDC:
  CONFIG_MODE SPIx4, SPI_BUSWIDTH 4, CONFIG_VOLTAGE 1.8, CFGBVS GND.
  DDR window is the full 1 GB of the MT40A512M16LY (`-DDDR_1G` in the
  build; Nexys4/sim stay at 128 MB via `rtl/generic_soc_pkg.sv`).
- **Flash layout (32 MiB MT25QU256)**: bitstream @0x000000,
  kernel @0x600000, initrd @0xA00000 (unused), "N4DR" header @0xC00000.
  `fw/bootrom.S` offsets parameterized; `fw/build_bootrom.sh`
  `FLASH_LAYOUT=axau15`. `make_axau15_flash.py` → `axau15_flash.bin`;
  `gen_axau15_mcs.tcl` → `generic_soc_axau15.mcs` (Vivado 2025.2
  `write_cfgmem` has no `-part` option; part is chosen at program time).
  `prog_axau15_flash.tcl` uses `mt25qu256-spi-x1_x2_x4` (not
  `mt25qu02g-…` — different JEDEC-ID expectation), `PROGRAM.FILES`, and
  JTAG `PARAM.FREQUENCY 3000000`. **Note:** `program_hw_cfgmem` failed
  with Labtools 27-3347 in batch mode on this board; the flash was
  programmed by hand in the Vivado GUI instead. The script is kept for
  reference; root cause (bridge vs. part ID) is unresolved but the GUI
  path works.
- **Flash ID probe** (`top_axau15_flashid.sv`): STARTUPE3 RDID reader
  with raw DI-lane sampling, for diagnosing the 27-3347 failure. Its
  `FF FF FF` result was a probe bug, not a hardware problem — the SoC
  demonstrably reads the flash (kernel loads from it). Kept as a
  diagnostic; do not trust its ID reading.

## CVA6-Safe (DCLS dual-core lockstep) fit test

`fpga/axau15/dcls_fit/` synthesizes `dcls_cva6_block` (NUM_DCLS=1,
lockstep) from `deps/cva6-safe` with RV64 / no FPU / SV39 / 16 KB EDAC
caches (WT — the safe fork has no write-back cache subsystem),
synth-only for `xcau15p-ffvb676-2-i` (config:
`dcls_fit_config_pkg.sv`, filelist from `gen_dcls_fit_flist.py`).
Result (2026-12-26, with a BRAM-backed `sram` override in
`sram_bram.sv`): **the block alone fits** — 52,988 LUTs (68.1%),
35 BRAM tiles (24.3%), 32 DSPs. (The first attempt reported 25k LUTs /
0 BRAM because the fork's behavioral `tc_sram` has a combinational
array-read path that blocks BRAM inference, and the output-less top
was pruned — both misleading.) A full `core_safe` SoC would be
marginal on LUTs (~current 49k SoC − single core + 53k DCLS block);
likely needs smaller caches (8 KB) or P&R optimization headroom to
fit comfortably. Not yet integrated: `rtl/core.sv` (the proven
single-core design) is untouched; `core_safe` still to be built as a
parallel module for later ASIC comparison.

## Known / later work

- Nexys4 build NOT re-verified after the QSPI split refactor
  (`rtl/qspi_axi.sv`, `rtl/core.sv`, `rtl/generic_soc.sv`,
  `fpga/top_n4ddr.sv`, `fpga/nexys4ddr.xdc`).
- RGMII Ethernet (JL2121 PHY, BANK64): SoC has an RMII MAC only — tied
  off for now.
- microSD (BANK65): pins mapped in `axau15.xdc`, no DTB node yet.
- Boot is slow (~163 s to shell). Optional: raise clk_sys above 30 MHz.
- QSPI flash readback verification not done.

## Gotchas

- Part string is `xcau15p-ffvb676-2-i` (package before speed grade).
- TCL: `#` is only a comment at line start — no trailing comments after
  commands in XDC files.
- `CONFIGRATE 50` in the XDC warns (valid enum is 51.0 etc.) but is
  non-fatal; the design boots.
- Reset is gated by KEY1 (`rst_sys_n = rst_ff[0] & key1_i`, N26,
  active-low, pulled up). Heartbeat/calibration LEDs run regardless of
  reset, so "LEDs alive but no UART" means check KEY1 first.
