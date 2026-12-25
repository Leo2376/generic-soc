# AXAU15 bring-up status (branch `axau15`)

Board: Alinx AXAU15 — XCAU15P-2FFVB676I (UltraScale+, `xcau15p-ffvb676-2-i`).
Manual: `deps/AXAU15_User_Manual_V1.0.pdf` (44 pp., V1.0). Pin tables are
authoritative; prose is machine-translated and sloppy.

## Done — first test PASSES on silicon (2026-12-24)

- First test design in `fpga/axau15/` (committed `4249b4d`, fixes in `HEAD`):
  - `top_axau15_test.sv` — 200 MHz differential SYS_CLK (T24/U24, BANK65
    MRCC, LVDS) -> clk_wiz (MMCM) -> 50 MHz. LED1 (W21, BANK65, 1.8 V) blinks
    1 Hz, held by KEY2 (AA23). LED2 (AC16, BANK64, 1.8 V) follows KEY1 (N26).
    UART echo 115200 8N1 on CP2102GM (RX A12 / TX A13, BANK86, 3.3 V),
    16x oversampling. Sends banner `AXAU15 test OK\r\n` once at reset release.
  - `axau15_test.xdc` — extracted from manual §2.3/§3.5/§3.10/§3.11.
  - `build_axau15_test.tcl` — project-based, no IP except clk_wiz.
  - `verify_uart.py` — stdlib-only (termios) banner + echo check.
- Build verified: WNS +18.2 ns, 0 errors. Bitstream:
  `fpga/build/axau15_test/axau15_test.runs/impl_1/top_axau15_test.bit`
  (build dir is git-ignored; rebuild ~15 min if needed).
- **On-silicon verification:** JTAG program OK; LED1 blinking; UART echo
  PASS 4/4 (`AXAU15-PING-1234` round-trip); banner `AXAU15 test OK\r\n`
  received (one `\r` byte glitched to `r` once — marginal, echo is clean).
- UART pins A12/A13 from manual §3.5 confirmed CORRECT.

## Root cause of the earlier UART failures (fixed)

Vivado 2025.2 clk_wiz: the input frequency is `CONFIG.PRIM_IN_FREQ` (MHz,
with `USE_FREQ_SYNTH=true`). `CONFIG.MMCM_CLKIN1_PERIOD` is a DISABLED
parameter — setting it is silently ignored (warning IP_Flow 19-3374 buried
in the log). Result: clk_wiz assumed 100 MHz input, realized 100 MHz output
instead of 50 MHz, so the "115200" baud was actually 230400 — host saw
garbage/0x00. Fix: `CONFIG.PRIM_IN_FREQ {200.0}` in both build scripts.
Always grep build logs for `IP_Flow 19-3374` / "has been ignored".

## Gotchas (hit and fixed)

- Part string is `xcau15p-ffvb676-2-i` (package before speed grade).
- Vivado 2025.2 clk_wiz: use `CONFIG.PRIM_IN_FREQ` (see above); with
  `USE_RESET=false` the instance has no `reset` port.
- `openFPGALoader -c digilent` maps to PID 6010 (FT2232H) and fails;
  the Digilent USB cable here is 0403:**6014** -> use `-c digilent_hs3`.
  JTAG = Digilent USB cable, UART (CP2102N) = `/dev/ttyUSB1`.
- TCL: `#` is only a comment at line start — no trailing comments after
  commands in XDC files.
- `leo` is in `dialout` (after reboot) for `/dev/ttyUSB1` access.
- Vivado 2025.2: `/home/leo/prj/2025.2/Vivado/bin/vivado`.
- Diagnostic designs kept in `fpga/axau15/` (`top_axau15_diag.sv`,
  `axau15_diag.xdc`, `build_axau15_diag.tcl`, `diag_uart.py`) — TX streams
  0x55, LED2 shows tick16 heartbeat (KEY1 pressed = RX pin mirror).

## Next: MIG UltraScale+ DDR4

- `mig_7series` (DDR2) -> `mig_ultra`; DDR4 MT40A512M16LY-062EIT, single
  16-bit device, BANK66, pins in manual §2.4 Table 2.4.2. Start at
  800-1066 MHz (manual's 2400 MT/s claim exceeds the -062 grade).
- Expect 64-bit AXI from a 16-bit device (not the current 128-bit), so the
  `axi_dwc` 32->128 config likely becomes 32->64. SoC RTL should carry over.
- Then re-derive the clock/baud consistency chain for a 200 MHz source.
