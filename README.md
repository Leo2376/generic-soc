# generic-soc — a small Linux-capable RISC-V SoC (CVA6) for the Nexys4 DDR

A synthesizable SystemVerilog SoC that boots **Linux 6.12 (RV64IMAC, busybox
root shell, no login)** both in Verilator simulation and on the Digilent
**Nexys4 DDR** (Artix-7 100T, 128 MB DDR2). The design is split into two
hierarchical modules — `core` and `fpgaddr` — so that the compute part can
later become a separate chip talking to an FPGA that hosts the DDR interface.

Branch `main` = pre-partition flat SoC. Branch **`topcore`** (this one) = the
partitioned design. Tag `linux-boot-v1` = first board-verified Linux boot;
`linux-boot-v2` = partitioned design + extended initramfs.

---

## 1. Architecture

### 1.1 Compute / memory partition

| Module | File | Contents |
|---|---|---|
| **core** | `rtl/core.sv` | CVA6, 64→32 AXI downsize, AMO adapter, AXI demux, AXI-Lite decoder, boot ROM, CLINT, UART, GPIO, QSPI, Ethernet RMII, PLIC, scratch RAM, serial link **#1** (host) |
| **fpgaddr** | `rtl/fpgaddr.sv` | serial link **#2** (remote), 32↔128 AXI data width converter (Xilinx `axi_dwc`), flattened 128-bit AXI4 to the DDR2 MIG |
| **generic_soc** | `rtl/generic_soc.sv` | thin top: instantiates `core` (both sim+HW) and `fpgaddr` (HW only); exposes the 72-wire link IF + 128-bit MIG AXI |

The intent of the split: **`core` is the future separate chip**, `fpgaddr` the
companion FPGA. Their only connection is the off-chip serial-link interface
(72 wires: 4 channels × 8 lanes each direction + 4+4 receive clocks) plus the
slink2 APB register port (registers live remotely; the CDC is inside slink2).

### 1.2 Block diagram (hardware path)

```
                       ┌────────────────────────── core ──────────────────────────┐
                       │                                                          │
   boot ROM 0x0001_0000│  ┌──────┐  AXI4-64   ┌──────────┐  AXI4-32  ┌─────────┐   │
   CLINT    0x0200_0000│  │ CVA6 │───────────►│ AMO      │──────────►│ 64→32   │   │
   PLIC     0x0C00_0000│  │RV64I │  ariane_axi│ AMOS+LRSC│           │ AXI DW  │   │
   UART     0x1000_0000│  │ MAC  │            │ (pulp)   │           │ downsizer│  │
   QSPI     0x1001_0000│  └──────┘            └──────────┘           └────┬────┘   │
   GPIO     0x1002_0000│                                                  ▼        │
   ETH      0x1004_0000│                                        ┌──────────────┐   │
   scratch  0x2000_0000│              AXI4-32 system bus        │  axi_demux   │   │
   slink1   0x6003_0000│                                        └──┬────────┬──┘   │
   slink2*  0x6004_0000│                          full AXI4 (DDR)  │        │ AXI4→AXI-Lite
                       │                                           ▼        ▼      │
                       │                                   serial link #1   decoder │
                       │                                   (host, clk_sys)  ┌──┴───┐ │
                       │                                          │         │periph│ │
                       └──────────────────────────────────────────┼─────────┴──────┘
                          72 wires: 4ch × (8 out + 8 in lanes)    │
                          + 4+4 ddr_rcv_clk                       │
                       ┌──────────────────────── fpgaddr ─────────┼────────────────┐
                       │                                          ▼                │
                       │                                   serial link #2          │
                       │                                   (remote, ui_clk)        │
                       │                                          │ full AXI4-32   │
                       │                                          ▼                │
                       │                                   ┌─────────────┐         │
                       │                                   │ axi_dwc     │ 32↔128  │
                       │                                   └──────┬──────┘         │
                       │                                          ▼ 128-bit AXI4   │
                       └──────────────────────────────────────────┼────────────────┘
                                                                  ▼
                                                     DDR2 MIG (ui_clk = clk_link2)
```

\* slink2's APB registers are driven by core (decoder slave 5) through the
`slink2_apb_*` ports; the reg-domain CDC is inside slink2.

### 1.3 Simulation path

With `GENERIC_SOC_SIM` defined, `fpgaddr` is **not instantiated**: the DDR AXI
terminates at a behavioral AXI RAM model inside `core` (a 128 MB model, kernel
+ initramfs preloaded from `sw/kernel_ddr.hex` by the testbench). This makes
full Linux boots feasible in sim (hours → minutes) while the hardware branch
retains the full serial-link path unchanged.

### 1.4 Clock domains

| Clock | Frequency | Domain |
|---|---|---|
| `clk_sys_i` | 30 MHz (PLL from 100 MHz osc) | CPU, system bus, peripherals, slink1 |
| `clk_link2_i` | = MIG `ui_clk` (100 MHz) | slink2, axi_dwc, MIG AXI |

The two slink instances share no clock; only the 72 link wires and the
forwarded `ddr_rcv_clk` cross. UART and CLINT are parameterized with
`CLK_HZ = 30_000_000` — see the clock/baud consistency checklist in
`.vibe/skills/fpga-prog-n4ddr/SKILL.md` before changing any frequency.

### 1.5 CVA6 configuration

RV64IMAC (soft-float — the fpnew FPU cannot close timing on the -1 grade
fabric), 16+16 KB caches (HPDcache, write-through), MMU with S/U modes (Sv39),
boot address `0x0001_0000`. AMO instructions are handled by PULP's
`axi_riscv_atomics` (AMOS + LRSC adapters) placed directly after the CVA6 bus
interface; an in-house `amo_emul` shim remains available for comparison
(`USE_CUSTOM_AMO`).

---

## 2. Address map

System bus: AXI4, 32-bit data, 32-bit address. Slaves 0–9 + DECERR are decoded
in `rtl/axi_lite_decoder.sv`; constants live in `rtl/generic_soc_pkg.sv`.

| Base | Size | Slave | Decoder idx | Notes |
|---|---|---|---|---|
| `0x0001_0000` | 64 KB | Boot ROM | 0 | read-only; mapped for the whole `0x000x_xxxx` + `0x001x_xxxx` buckets |
| `0x0200_0000` | 1 KB | CLINT | 1 | custom layout, see below |
| `0x0C00_0000` | 4 MB | PLIC | 8 | whole 4 MB window mapped (contexts at `0x0C20_0000+`) |
| `0x1000_0000` | 64 KB | UART0 | 2 | 16550A, 16-deep FIFOs |
| `0x1001_0000` | 64 KB | QSPI flash ctrl | 6 | read + sector program, x1/x4 |
| `0x1002_0000` | 64 KB | GPIO (Pmod JA) | 3 | 8 pins |
| `0x1003_0000` | 64 KB | GPIO (microSD bank) | 10 | 6 pins: SCK, CMD, DAT0, CS, CD, RESET |
| `0x1004_0000` | 64 KB | Ethernet RMII | 7 | ethoc-style register set |
| `0x2000_0000` | 128 KB | OC SRAM scratch | 9 | |
| `0x6003_0000` | 1 KB | serial link #1 regs | 4 | host die |
| `0x6004_0000` | 1 KB | serial link #2 regs | 5 | implemented in fpgaddr (APB crosses the link) |
| `0x8000_0000` | 128 MB | DDR2 | — | full AXI4 bursts through the serial link pair |
| anything else | — | DECERR | 11 | always-ready error response |

Slave 5 (slink2 regs) is `ifndef GENERIC_SOC_SIM`: in simulation the slink
pair does not exist.

**PLIC interrupt sources** (PLIC `irq_sources_i` in `core`):

| Source | Peripheral |
|---|---|
| 1 | UART (RX/TX IRQ) |
| 2 | Ethernet |
| 3 | QSPI transfer done |

---

## 3. Register maps

### 3.1 CLINT (`0x0200_0000`, custom minimal layout)

| Offset | Register | Width | Description |
|---|---|---|---|
| 0x00 | mtime lo | 32 | 64-bit time, 30 MHz tick |
| 0x04 | mtime hi | 32 | |
| 0x08 | mtimecmp lo | 32 | machine timer compare (per design: single hart) |
| 0x0C | mtimecmp hi | 32 | MTIP asserted while `mtime >= mtimecmp && mtimecmp != 0` |
| 0x10 | msip | 1 | machine software interrupt |

### 3.2 UART0 (`0x1000_0000`, 16550A, FIFOs)

Standard 16550A offsets on `addr[2:0]`: THR/RBR/DLL @0x00, IER/DLM @0x01,
IIR/FCR @0x02, LCR @0x03, MCR @0x04, LSR @0x05, SCR @0x07. Divisor is
DLAB-gated (`LCR[7]`). LSR: bit0 DR, bit1 OE, bit5 THRE (TX FIFO empty),
bit6 TEMT (FIFO empty + shifter idle). IRQ (IIR ids: 0x04 RDI, 0x02 THRI)
to PLIC source 1. Real 16-deep TX/RX FIFOs — required by the Linux 8250
driver's 16-char THRE bursts.

### 3.3 QSPI (`0x1001_0000`)

| Offset | Register | Description |
|---|---|---|
| 0x00 | CTRL | bit8 QUAD_EN (0 = cmd 0x03, 1 = cmd 0x6B), bit9 START (self-clearing) |
| 0x04 | ADDR | flash byte address ([23:0]) |
| 0x08 | LEN | transfer length in bytes (padded to a multiple of 4) |
| 0x0C | STATUS | bit0 busy, bit1 rx_avail (a 32-bit word can be read) |
| 0x10 | DATA | read → next 32-bit word of the stream (auto-advance) |

Read-only controller (flash read for the loader); the same controller serves
user flash access post-configuration; SCK exits through STARTUPE2's USRCCLKO.
CS# drives FCS_B; DQ[3:0] are the shared config data pins.

### 3.4 GPIO (`0x1002_0000`, 8 pins)

| Offset | Register | Description |
|---|---|---|
| 0x00 | OUT | output latch |
| 0x04 | OE | output enable (1 = drive) |
| 0x08 | IN | synchronized input |

A second instance at `0x1003_0000` (6 lines) bit-bangs the microSD socket in
SPI mode (SCK, CMD=MOSI, DAT0=MISO, DAT3=CS, CD, RESET) — Linux side:
`gpio-gsoc` + `spi-gpio` + `mmc_spi` (see `sw/n4ddr.dts`). DAT1/DAT2 of the
socket are not wired; per the MIT 6.111 SD guide they should ideally be held
high. Card status at bring-up: wiring verified from the shell (CMD/DAT0
pullups, CD low = inserted) but the card never answered CMD0 — retest with a
known-good card before further hardware debugging.

### 3.5 Ethernet (`0x1004_0000`, RMII MAC, ethoc-style)

| Offset | Register | Description |
|---|---|---|
| 0x00 | ID | read-only IP identification value |
| 0x04 | CTRL | bit0 tx_start, bit1 rx_en, bit2 promisc, bit3 loopback, bit4 txirq_en, bit5 rxirq_en; write bit8 = clear tx_done, bit9 = clear RX status |
| 0x08 | STATUS | bit0 tx_done, bit1 rx_avail, bit2 rx_drop, bit3 mdio_busy, bits 26+ rxFCS/rxAvail mirror |
| 0x0C | TXLEN | transmit frame length |
| 0x10/0x14 | MACLO/MACHI | 48-bit MAC address |
| 0x18 | MDIO_CTRL | bits[20:16] phy addr, [15:11] reg, [10] op (1=write), bit9 start |
| 0x1C | MDIO_DATA | read: bit16 done, bits[15:0] data; write: data[15:0] |
| 0x20 | RXLEN | received frame length |
| 0x40 | TXDATA | write = push byte into TX buffer (auto-increment pointer) |
| 0x44 | RXDATA | read = pop byte from RX buffer |

### 3.6 PLIC (`0x0C00_0000`, minimal, 8 sources, 2 contexts)

| Offset | Register |
|---|---|
| 0x0000 + 4·n | priority, source n (n = 1..7), 3-bit |
| 0x0020_0000 | M-mode threshold |
| 0x0020_0004 | M-mode claim/complete |
| 0x0020_1000 | S-mode threshold |
| 0x0020_1004 | S-mode claim/complete |
| 0x0020_2000 | M-mode enables (bitmask, 8 src) |
| 0x0020_2080 | S-mode enables |

### 3.7 Serial link registers (`0x6003_0000` / `0x6004_0000`)

Generated from `deps/serial_link/src/regs/slink_reg.rdl` by peakrdl — the
authoritative map is `deps/serial_link/src/regs/slink_addrmap.svh`. Key
registers (offsets from the slave base):

| Offset | Register | Description |
|---|---|---|
| 0x00 | CTRL | link enable / credits |
| 0x04 | ISOLATED | isolation status/control |
| 0x08 | RAW_MODE_EN | raw lane mode enable |
| 0x0C–0x38 | RAW_MODE_IN_DATA[4] / POP / CH_SEL | raw receive (4 channels) |
| 0x18–0x38 | RAW_MODE_OUT_DATA_FIFO[4] / PUSH / CTRL / OUT_EN | raw transmit |
| 0x2C–0x48 | RAW_MODE_IN_DATA_VALID[4] | per-channel RX valid flags |
| 0x4C | TX_PHY_CLK_DIV[4] | per-channel TX clock divider |
| 0x5C/0x6C | TX_PHY_CLK_START/END[4] | per-channel TX clock gating windows |
| 0x7C–0xA8 | CHANNEL_ALLOC_TX/RX_CFG/CTRL, TX/RX_CH_EN[4] | channel allocator control |

In this SoC the registers are used only for debug/bring-up; the link runs
 autonom with 4 channels × 8 lanes.

---

## 4. QSPI flash layout (16 MB S25FL128S)

| Offset | Content |
|---|---|
| 0x000000 | FPGA bitstream |
| 0x400000 | Linux kernel Image (initramfs embedded) — copied by the ROM to DDR `0x80000000 + text_offset` |
| 0x800000 | (reserved initramfs slot — the ROM would load it to `0x84000000` if the header's `initramfs_size != 0`) |
| 0xA00000 | 16-byte header: `"N4DR"` (0x4E344452 LE), kernel_size, initramfs_size, dtb_size |
| 0xB00000+ | free |

The boot ROM (`fw/bootrom.S`, embedded in the bitstream): RAM/DDR self-test →
QSPI `ddr: ok` → reads the N4DR header → copies the Image → DTB (embedded in
the ROM) to `0x82200000` → S-mode trampoline (PMP, trap delegation,
`mcounteren = -1`) → kernel entry. SBI calls trap into the ROM's `sbi_handler`
(set_timer, console, shutdown).

**Image size budget**: the Image sits at flash 0x400000 and may grow to
0xA00000 (the header) = **6 MB slot**. Current Image ≈ 5.0 MB. The kernel
rebuild + flash reprogram does **not** require a Vivado rebuild — only the
boot ROM change (S/DTB/ROM code) does.

---

## 5. Build steps

### 5.1 Toolchain

- Vivado 2025.2 (`/home/leo/prj/2025.2/Vivado/bin/vivado`)
- bender ≥ 0.32 (`~/.local/bin/bender`)
- verilator ≥ 5.054 (`~/.local/verilator`; the system 5.020 miscompiles
  peakrdl-generated register blocks)
- `riscv64-unknown-elf-gcc` (boot ROM), `riscv64-linux-gnu-gcc` (kernel)
- musl cross toolchain for user space: `sw/musl-rv64imac/bin/musl-gcc`
  (wrapper over the bare-metal gcc + musl specs; build flags
  `-march=rv64imac -mabi=lp64 -static`)
- `uv` (regenerating serial_link register files), `dtc`, `openFPGALoader`

### 5.2 Fresh clone

    git clone git@github.com:Leo2376/generic-soc.git && cd generic-soc
    git checkout topcore
    git submodule update --init --recursive
    ./scripts/setup.sh                  # applies patches/ to the submodules
    scripts/regen_slink_regs.sh         # slink regs: NumChannels=4 (REQUIRED)
    ./scripts/gen_filelists.sh          # build/all_files*.txt + include dirs
    ./fw/build_bootrom.sh               # fw/rom.hex (embeds sw/n4ddr.dts)

`patches/` (applied idempotently by `scripts/setup.sh`):
`hpdcache-bufferable-attribute`, `cva6-fpu-latency-artix7` (fpnew latencies
bumped for the -1 grade part), `serial_link-regen-4ch8lanes` (or use the regen
script above).

### 5.3 Simulation (Verilator, full Linux boot)

    # build the sim flash image (bitstream area empty in sim)
    ./sw/gen_flash.sh sw/linux-build/arch/riscv/boot/Image /dev/null
    ./sim/build.sh                      # -> build/vsim
    ./build/vsim                        # full boot; UART chars -> "[UART] c" lines

Fast variant used for boot regression (kernel preloaded into the DDR model,
UART RX injection, ~16x faster console): same command with
`tb/.tb_generic_soc_fast.sv` and `+define+FAST_SIM +define+UART_RX_INJECT
+define+KERNEL_HEX_FILE=...`. The injected `cat /proc/cpuinfo` runs once the
shell is up; success markers: `GENERIC_SOC_CPUINFO_DONE`, then `~ #`.

Expected console (both sim and board):

    generic-soc boot ROM loader
    ddr: ok 32K verified
    flash@0x20: <2 words>  align: ... OK ×2
    .....booting linux from qspi...
    Linux version 6.12.47 ...
    Run /init as init process
    generic-soc userspace: busybox BusyBox v1.36.1 ...
    processor : 0  hart : 0  isa : rv64  mmu : sv39
    GENERIC_SOC_CPUINFO_DONE
    ~ #

### 5.4 Kernel + initramfs rebuild

    cd sw/linux-6.12.47 && make O=../linux-build ARCH=riscv \
        CROSS_COMPILE=riscv64-linux-gnu- \
        KCFLAGS="-march=rv64imac_zicsr_zifencei -mabi=lp64" -j8 Image

The busybox initramfs is **embedded** in the Image
(`CONFIG_INITRAMFS_SOURCE=sw/initramfs.list`, gzip-compressed by the kernel
build). To add user-space programs:

1. build them statically: `sw/musl-rv64imac/bin/musl-gcc -march=rv64imac
   -mabi=lp64 -static -O2 -o out in.c`
2. put the stripped binaries in `sw/rootfs-extra/bin/`
3. add `file /bin/<name> <abs-source-path> 0755 0 0` lines to `sw/initramfs.list`
4. rebuild the Image (step above) and re-flash kernel + header (§5.5)

Keep the Image ≤ 6 MB (see §4). A native gcc toolchain does not fit; the
smallest useful native compiler alternative is tcc (~100 KB) if ever needed.

Simulator device tree: `DTS=$PWD/sw/n4ddr-sim.dts ./fw/build_bootrom.sh`
(lowered uart clock-frequency → ~18× faster console; eth0 disabled — no PHY
model in verilator). Real board: default `sw/n4ddr.dts`.

### 5.5 FPGA build

    cd fpga && /home/leo/prj/2025.2/Vivado/bin/vivado -mode batch \
        -source build.tcl -notrace -log build_runN.log
    # -> fpga/build/generic_soc_n4ddr.bit  (~70 min)

**Mandatory post-build checks** (see the skill for why):

    grep -cE "MDRV" fpga/build_runN.log        # must be 0
    grep -E "WNS=" fpga/build_runN.log         # keep ≥ ~0.1 ns real margin
                                               # (this part is -1 grade: 0.01–0.03 ns
                                               #  met timing but failed on silicon)

If WNS is too thin: `fpga/route_fix.tcl` (post-route phys_opt + aggressive
reroute, ~20 min) or `fpga/impl_explore.tcl` (Performance_ExplorePostRoutePhysOpt).

### 5.6 Programming the board

JTAG bitstream (volatile, full boot test — the ROM loads kernel+DTB from
flash exactly as in self-boot):

    pkill -f hw_server; sleep 3               # free the FTDI device
    openFPGALoader -c digilent -b nexys_a7_100 fpga/build/generic_soc_n4ddr.bit

QSPI flash (persistent, power-cycle boot):

    openFPGALoader -c digilent -b nexys_a7_100 --write-flash fpga/build/generic_soc_n4ddr.bit
    openFPGALoader -c digilent -b nexys_a7_100 --write-flash -o 0x400000 --file-type bin \
        sw/linux-build/arch/riscv/boot/Image
    python3 -c "import struct; open('/tmp/n4ddr_hdr.bin','wb').write(\
        struct.pack('<IIII',0x4E344452,<IMAGE_SIZE>,0,0))"
    openFPGALoader -c digilent -b nexys_a7_100 --write-flash -o 0xA00000 --file-type bin /tmp/n4ddr_hdr.bin

**Always verify by readback** (30 s — catches everything):

    openFPGALoader -c digilent -b nexys_a7_100 --dump-flash --file-size 16 -o 0xA00000 /tmp/rd.bin
    xxd /tmp/rd.bin                     # expect 5244 344e = "N4DR" + ksize
    openFPGALoader -c digilent -b nexys_a7_100 --dump-flash --file-size 3942400 -o 0x0 /tmp/rd.bin
    # byte-compare against the .bit from its aa995566 sync word

Do **not** use Vivado's `program_hw_devices` for the flash (silently skips
it) nor `program_hw_cfgmem` (fails after any QSPI boot left the flash in
continuous-read mode).

### 5.7 Serial console

Port: **`/dev/ttyUSB1`**, 115200 8N1. Rules learned the hard way:

- **one reader only** — two readers (picocom + capture script) split the bytes
  between them. Check `fuser /dev/ttyUSB1` first.
- Start the capture **before** programming/power-cycling to catch the ROM
  banner. DTR/RTS false (`scripts/board_interact.py` is a ready-made
  one-shot capture+send).
- After `Run /init as init process` the console is **silent for ~20–30 min**
  (initramfs gunzip + rootfs creation through the DDR path). That is normal —
  do not reset the board. Then the busybox banner and `~ #` appear.
- Board self-boots from QSPI on power cycle / PROG button with the mode
  jumper on QSPI. `openFPGALoader -r` does not reliably trigger a flash
  reload; JTAG-reloading the same bitstream is the software-only equivalent.

Interactive check from the host:

    python3 scripts/board_interact.py      # sends uname/cat cpuinfo/echo, prints reply

---

## 6. Repository layout

    rtl/            SoC RTL (core.sv, fpgaddr.sv, generic_soc.sv, peripherals, AMO adapters)
    rtl/cva6_cfg/   CVA6 configuration package
    fpga/           Vivado project: build.tcl, XDC, MIG project, route_fix.tcl
    fw/             boot ROM (bootrom.S, linker script, DTB build, rom.hex/rom_sim.hex)
    sw/             Linux (6.12.47), busybox, musl, DTS, flash generator, rootfs-extra
    sim/            verilator build/run scripts, QSPI unit tb
    tb/             SoC testbenches (tb_generic_soc.sv, fast variant .tb_generic_soc_fast.sv)
    scripts/        filelist generation, submodule patches/setup, slink regen, console tools
    build/          verilator objects + binaries (gitignored)
    logs_boot/      boot captures (evidence: sim + board)
    deps/           submodules: cva6, serial_link (see setup.sh / regen script)
    patches/        submodule patches applied by scripts/setup.sh
    .vibe/skills/   verified procedures: fpga-prog-n4ddr (programming, clocks, boot checklist)

`deps/serial-test` is a local reference only and is intentionally gitignored.
