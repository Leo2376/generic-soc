---
name: fpga-prog-n4ddr
description: Load this skill before programming, flashing, or boot-testing the Nexys4 DDR FPGA (generic-soc / CVA6 SoC) — covers the verified JTAG and QSPI-flash procedures, the tools that silently fail, the clock/baud consistency chain, and the boot verification checklist. Use when touching the FPGA, the flash image, the serial console, or the SoC clock.
---

# FPGA programming & boot testing — Nexys4 DDR (generic-soc)

These procedures are verified end-to-end. Do NOT improvise alternatives; each
"obvious" alternative here has a specific failure mode listed below.

## Tool landscape (which tool does what)

| Task | Tool that works | Tools that fail |
|---|---|---|
| JTAG bitstream (volatile) | Vivado hw_manager `program_hw_devices` | — |
| QSPI flash write | `openFPGALoader -b nexys_a7_100 --write-flash` | Vivado `program_hw_devices` **silently skips the flash** (only programs the bitstream, exit 0 — no error!); Vivado `program_hw_cfgmem` fails with `Failure to set flash parameters` whenever the flash was left in continuous-read mode by a QSPI boot |
| Flash readback/verify | `openFPGALoader --dump-flash --file-size N -o OFF file` | — |

## FTDI ownership (do this first, every time)

`hw_server` (Vivado's daemon) claims the FTDI USB device and stays resident.
openFPGALoader then fails with `unable to claim usb device (-5)`.

- Before openFPGALoader: `pkill -f hw_server; sleep 3` (it may respawn — check with `pgrep -f hw_server`).
- Before Vivado hw_manager: kill any openFPGALoader leftover; hw_server relaunches on demand.
- Two open readers on `/dev/ttyUSB1` (e.g. picocom + a capture script) SPLIT the
  serial data — always check `fuser /dev/ttyUSB1` / `pgrep -f picocom` and close
  extras before capturing console output.

## QSPI flash layout (Nexys4 DDR, 16 MB S25FL128S)

```
0x000000  FPGA bitstream
0x400000  Linux kernel Image (boot ROM copies it to 0x80000000)
0xA00000  "N4DR" header: magic 0x4E344452, ksize, initramfs_size, dtb_size (LE u32s)
```

The initramfs is embedded in the kernel Image (header fields 2+3 = 0).
The DTB is embedded in the boot ROM (fw/bootrom.S `.incbin n4ddr.dtb`).

### Verified flash programming (openFPGALoader)

```bash
pkill -f hw_server; sleep 3
openFPGALoader -c digilent -b nexys_a7_100 --write-flash fpga/build/generic_soc_n4ddr.bit
openFPGALoader -c digilent -b nexys_a7_100 --write-flash -o 0x400000 --file-type bin \
    sw/linux-build/arch/riscv/boot/Image
python3 -c "import struct; open('/tmp/n4ddr_hdr.bin','wb').write(struct.pack('<IIII',0x4E344452,3942912,0,0))"  # ksize = actual Image size rounded to 4
openFPGALoader -c digilent -b nexys_a7_100 --write-flash -o 0xA00000 --file-type bin /tmp/n4ddr_hdr.bin
```

Board name is `nexys_a7_100` (same Artix-7 100T + flash wiring); `nexys4ddr` is
not in this build's board list. Do not omit `-b`/`-f`: without the part info it
fails with `missing device-package information`.

### ALWAYS verify by readback (30 s, catches everything)

```bash
openFPGALoader -c digilent -b nexys_a7_100 --dump-flash --file-size 16 -o 0xA00000 /tmp/rd.bin
xxd /tmp/rd.bin        # expect: 5244 344e = "N4DR" LE, then ksize 0x003c2a00
openFPGALoader -c digilent -b nexys_a7_100 --dump-flash --file-size 16 -o 0x400000 /tmp/rd.bin
cmp <(head -c 16 sw/linux-build/arch/riscv/boot/Image) /tmp/rd.bin   # must be identical
```

Do not trust Vivado's `FLASH_PROGRAM_DONE`: with `program_hw_devices` it never
touched the flash; with `program_hw_cfgmem` the only reliable context is a
flash that has not been read by a QSPI boot since power-on (jumper on JTAG at
power-on). The readback above is the ground truth.

## Vivado builds (~70 min, full re-synth if the ROM/PLL changed)

- Run in background: `tools.process.start` with
  `/home/leo/prj/2025.2/Vivado/bin/vivado -mode batch -source fpga/build.tcl -notrace -log fpga/build_runN.log -journal /tmp/buildN.jou > /tmp/vivado_runN.log 2>&1`
  (nohup from a bash tool call dies with the shell — use process.start).
- Monitor: `tail -1 fpga/build_runN.log` every ~5 min; done when `BUILD DONE:`.
- Vivado binary: `/home/leo/prj/2025.2/Vivado/bin/vivado` (not on PATH).
- Check BEFORE believing success:
  - `grep -cE "MDRV" log` — `Multiple Driver Nets` DRC = a variable assigned in
    two `always_ff` blocks. Vivado rejects it; Verilator accepts it silently.
    One variable, one always_ff owner. If a reset pulse must touch another
    block's variable, do it inside that block (see uart_axi.sv fcr_tx_rst).
  - `grep -E "WNS=" log` — this board is a -1 grade Artix-7: WNS < ~0.1 ns
    met timing in Vivado but failed on real silicon (DDR path hung / data
    corrupted). Keep real margin (30 MHz gives WNS≈0.5; 33.33 MHz gave
    0.01–0.03 and was broken in the field).

## Clock / baud consistency chain (change ALL of them together)

clk_sys is PLL-derived from the 100 MHz board oscillator (fpga/top_n4ddr.sv
MMCME2_BASE CLKOUT0_DIVIDE_F). Every consumer is parameterized separately:

1. `fpga/top_n4ddr.sv` — CLKOUT0_DIVIDE_F (600 MHz VCO / divide = clk_sys)
2. `rtl/generic_soc.sv` — `CLK_HZ` params of uart_axi AND clint_axi
3. `sw/n4ddr.dts` — `timebase-frequency` AND uart `clock-frequency` (= clk_sys)
4. `sw/n4ddr-sim.dts` — same, but uart clock-frequency = CLK_HZ/16 so the
   kernel's divisor = 1 (18x faster console in sim; the sim tb injects RX at
   16 clk cycles/bit)
5. `tb/.tb_generic_soc_fast.sv` — `TckSys` (must match the new clk period)
6. Rebuild: `bash fw/build_bootrom.sh` and `GENERIC_SOC_SIM_QUAD=1 bash fw/build_bootrom.sh`
   (the ROM embeds the DTB — a DT change needs a ROM rebuild + Vivado re-synth)

Mismatch symptoms: console garble starting at a specific point = divisor
corruption; wrong BogoMIPS = stale timebase-frequency (BogoMIPS = 2×timebase/1e6;
66 = old 33.33 MHz DTB, 60 = 30 MHz).

## Boot verification (serial console)

- Capture with pyserial one-shot (NOT picocom — two readers split data):
  open `/dev/ttyUSB1` 115200, DTR/RTS false, read 4096-byte chunks to a file.
- Start the capture BEFORE programming/power-cycling so the ROM banner is caught.
- Expected sequence: `generic-soc boot ROM loader` → `ddr: ok 32K verified` →
  `flash@0x20: <2 words>` → `align: ... OK` ×2 → `.....booting linux from qspi...`
  → kernel 6.12.47 → `ttyS0 ... 16550A` → `Run /init as init process` → busybox
  banner → `processor: 0 / hart: 0 / isa: rv64 / mmu: sv39` →
  `GENERIC_SOC_CPUINFO_DONE` → `~ #`.
- The init script auto-runs `cat /proc/cpuinfo`; interactive input (echo +
  command execution) is the stronger check.
- DDR hang right after the banner (no `ddr: ok`) = MIG calibration failed →
  reprogram/retry; it is flaky on this board at marginal timing.

## UART RTL invariants (rtl/uart_axi.sv — 16550A, Linux 8250 driver)

- The DT compatible is "ns16550a" → the driver assumes fifosize=16,
  tx_loadsz=16 and BURSTS 16 chars per THRE interrupt. The UART must have real
  16-deep TX/RX FIFOs; anything shallower silently drops burst bytes on HW
  (sim hides it: behavioral MMIO latency paces the bursts).
- RX: `rx_bit_idx` MUST be reset at every start bit; THRE = TX FIFO empty;
  TEMT = FIFO empty + shift idle; LSR = {0,TEMT,THRE,3'b000,OE,DR} — count the
  concat width, a 10-bit concat truncates and puts THRE at bit7 (ROM putc
  spins forever → board totally mute).
- Divisor decode is DLAB-gated; a non-DLAB write to offset 0 must NOT touch
  dll/divisor registers.
- Unit-test UART changes standalone in /tmp/uarttest (tb_uart.sv: divisor
  readback, LSR idle=0x60, 16-char TX burst, RX burst) before any Vivado build.

## Hierarchical core/fpgaddr split (topcore branch)

- `rtl/core.sv` (CVA6 + bus + peripherals + slink #1) and `rtl/fpgaddr.sv`
  (slink #2 + axi_dwc + 128-bit MIG AXI) are instantiated by the thin
  `rtl/generic_soc.sv`. In sim, fpgaddr is NOT instantiated (DDR model inside
  core); the DWC instance in fpgaddr is behind `ifndef GENERIC_SOC_SIM`.
- **TRAP (cost a build):** Verilator does not parse the DWC (guard), so an
  undeclared net in the DWC port map (`mig_awaddr` instead of the port
  `mig_awaddr_o`) becomes an implicit 1-bit wire silently; Vivado synth only
  prints Synth 8-11241 INFOs and then opt_design dies with
  `Driverless net ... (Opt 31-155)` / `LUT2 missing I0 (Opt 31-67)`. After ANY
  edit of the fpgaddr DWC wiring, grep fpgaddr.sv for `(mig_` connections and
  check each name against the module port list.
- The 128-bit mig_* signals: declared in top_n4ddr.sv, driven by
  u_soc(u_fpgaddr) ports, consumed by the MIG s_axi. No DWC at the top level.
- Board boot timeline (validated 2026-12-22): after `Run /init as init
  process` the console goes SILENT for ~20-30 min (initramfs gunzip +
  rootfs creation, kernel in __memcpy/inflate_fast). This is normal — do not
  reset the board during it. Then busybox banner → auto cpuinfo → `~ #`.
- `openFPGALoader -r` (reset) does NOT reliably reconfigure the FPGA from
  flash; the verified flash-boot trigger is a power cycle (user) — or simply
  JTAG-reload the same bit, which exercises the identical code path.
- Interactive shell check: `scripts/board_interact.py` sends uname/cat
  cpuinfo/echo and reads the reply (one reader only).
- Sim RX injection caveat: the tb injects at `fast_uart_cnt >= 3990` which
  fires while init is still running; 18 injected bytes overflow the 16-deep
  RX FIFO and are lost (the lone "?" after `~ #`). The known-good sim
  evidence ends at the init script's own cpuinfo + GENERIC_SOC_CPUINFO_DONE
  + `~ #`. To test true interactive echo in sim, wait for the prompt instead
  of the counter.
- deps/serial_link dirty files are REQUIRED: src/regs/{slink_reg.sv,
  slink_reg_pkg.sv, slink_addrmap.svh, .generated} are generated with
  NumChannels=4 (upstream default 1). build/all_files.txt compiles them
  directly for sim AND Vivado. After any submodule update/checkout run
  `scripts/regen_slink_regs.sh` to regenerate (needs uv + bender, uses
  deps/serial_link/.venv with peakrdl; output verified byte-identical).
  deps/cva6's dirty hpdcache nested submodule is cosmetic; ignore it.

## microSD persistence (SD bring-up, Dec 22)
- Stack: `gpio_sd` AXI-Lite bank @0x1003_0000 (decoder slave 10, 6 lines:
  SCK/CMD/DAT0/CS/CD/RESET) + kernel `gpio-gsoc` driver (DT `gsoc,gpio-axi`)
  + `spi-gpio` + `mmc_spi` (DT nodes in `sw/n4ddr.dts`). Kernel config keys:
  SPI_GPIO, MMC_SPI, VFAT_FS (busybox mkdosfs formats the card from the
  board). Kernel-tree driver files survive a fresh clone via
  `scripts/kernel_overlay.sh` (sw/kernel-overlay is tracked; the kernel tree
  itself is gitignored — RUN IT after extracting the kernel or the eth/SD
  drivers vanish).
- Board status: full chain probes (`mmc_spi spi0.0: SD/MMC host mmc0`, CD
  works = inserted), but the test card (new Sandisk 16GB) never answered
  CMD0 — neither the kernel driver nor a manual shell bit-bang (gpiod
  gpioset/gpioget per bit, ~30ms/bit). Wiring verified good (CMD/DAT0 pull
  high, pad loopback OK). Open items when a known-good card is available:
  hold socket DAT1(E1)/DAT2(F1) high (MIT 6.111 guide; needs bank widened
  to 8 lines + hog entries + a Vivado run), and retest.
- Console flood gotcha: with the mmc rescan loop spamming, typed chars get
  TRUNCATED by RX overrun (e.g. `echo` arrives as `ho`). First command
  after any flooding must be `dmesg -n 1` (short enough to survive), then
  interact normally.
- `busybox devmem` needs CONFIG_DEVMEM=y (enabled in kernel-min.config;
  note an explicit `# CONFIG_DEVMEM is not set` line in a previous
  .config overrides `default y` — sed the live .config if needed).
