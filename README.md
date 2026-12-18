
This Soc is written in verilog and is composed of : 

- cva6 , it is a cpu configured to run linuxin 64b with 16+16kbyte cache.
  you can clone the github repo inside ./deps. and make it a submodule
  with 50Mhz clock.  
  
- serial_link a serial link for off chip connection , itisanIP from ETHZ pulp found in github
  you can clone the github repo inside ./deps. and make it a submodule
  The serial link  subsystem is composed of
  system bus axi 32b -> serial link #1 with 4x channels of 8 lanes ---> serial link#2 receiving only the 72x wires -->axi width conversion 32b to 128b -> DDR2 interface

- you  can clone in deps : git@github.com:Leo2376/serial-test.git  
  and you can use it as reference or startpoint,  it has the two serial link with ddr subsytem and axi width converter.
  but cpu is different thought.
  dont make it a submodule , it wontbepart of the project ,so if you need sourceandscript from there , re copy them intoour project. 

- a 32b axi system bus.

- a uart IP for console boot

- a qspi interface for external 4bit flash . 

- a bank of 8x gpio 

- a timer

- a software environment for generate alunx image with build root . the minimal linux boot kernal+initramfs should be ideally < 8Mbyte  
- a ethernet interface with linux driver support

- an on chip memory attached to system bus

- the target fpga is nexys4ddr with 128mbyte ddr2 ram.

=> the system is expected to bootlinux onconsole with bash terminal on uart.

- vivado is available in /home/leo/prj/2025.2/Vivado/bin/vivado

- iverilog is available 

- the nexys4ddr board is connected so youcan test fpga prog once the project is generated and verified . 

## Status (verified working)

- Bitstream builds and closes timing at **33.33 MHz** on the xc7a100t-1
  (WNS +0.427 ns, TNS 0), ~63% LUT utilization. CVA6 is configured as
  RV64IMAC (soft-float; the fpnew FPU cannot close 50 MHz on the -1 grade
  fabric), 16+16 KB caches, MMU/S/U modes for Linux.
- On hardware, the board boots and prints on the USB-UART console
  (115200, /dev/ttyUSB0) right after JTAG programming:
  `generic-soc: CVA6 alive` then `ddr: ok via serial link` — the full
  datapath CVA6 -> 32b AXI -> serial_link #1 -> 72 wires -> serial_link #2
  -> DDR2 MIG is verified in silicon.
- The **full boot chain to Linux works in simulation** (verilator):
  boot ROM loader -> QSPI header ("N4DR") -> kernel Image copied to
  0x80200000 (RAM base + text_offset from the Image header; entry at the
  Image start) -> S-mode trampoline -> kernel entry via the ROM SBI
  (`SBI ok` from the kernel-side test harness). Peripherals used by the
  loader are verified: QSPI read with flow control, OC SRAM at
  0x20000000, UART 16550, DDR window 128 MB.

## Linux software flow

The kernel is Linux 6.12.47 with a hand-minimized config
(`sw/kernel-min.config`, merged onto tinyconfig), built as RV64IMAC
soft-float (`KCFLAGS="-march=rv64imac_zicsr_zifencei -mabi=lp64"`).
The busybox initramfs is **bundled into the kernel Image**
(`CONFIG_INITRAMFS_SOURCE=sw/initramfs.list`, gzip-compressed), so the
flash header stores initramfs_size = 0 and the ROM loader skips the
initramfs copy. Resulting sizes: **kernel+initramfs Image ~3.8 MB**
(target <4 MB), busybox static ~1.1 MB (target <2 MB).

Busybox is built statically against musl configured for rv64imac/lp64
(`sw/musl-rv64imac`; the specs/wrapper work around the bare-metal gcc
driver -- see the session build scripts). The rootfs `/init` mounts
devtmpfs/proc/sysfs, brings up eth0 and starts a shell via cttyhack.

Simulated Linux boot (uses `sw/n4ddr-sim.dts`: no earlycon, uart
clock-frequency lowered so the sim console runs ~18x faster, eth0
disabled -- no PHY model in verilator):

    cd sw/linux-6.12.47 && make O=../linux-build ARCH=riscv \
        CROSS_COMPILE=riscv64-linux-gnu- \
        KCFLAGS="-march=rv64imac_zicsr_zifencei -mabi=lp64" -j2 Image
    DTS=$PWD/sw/n4ddr-sim.dts ./fw/build_bootrom.sh
    ./sw/gen_flash.sh sw/linux-build/arch/riscv/boot/Image /dev/null
    ./sim/build.sh && ./build/vsim        # long: full kernel+initramfs boot

For the FPGA build, rebuild the ROM with the real device tree first:

    ./fw/build_bootrom.sh                  # DTS defaults to sw/n4ddr.dts

## QSPI flash layout (16 MB S25FL128S)

    0x000000   FPGA bitstream (FPGA configuration space)
    0x400000   Linux kernel Image      -> copied by the ROM to 0x80200000
    0x800000   reserved (legacy initramfs slot, now bundled in the Image)
    0xA00000   header: "N4DR", kernel_size, initramfs_size, dtb_size
    0xB00000.. free (flashdisk)

The ROM reads the flash in SPI x1 (command 0x03): the S25FL128S leaves
its CR1 QU bit clear, so a quad (0x6B) transfer asserts DQ3 = HOLD# in
the address phase and the device stops responding. ~4 MB at the ~4 MHz
SCK x1 takes ~8 s.

Program the flash with openFPGALoader (Vivado's program_hw_cfgmem is
unreliable on this setup -- reads back CDCDCDCD):

    pkill -9 -x cat; pkill -9 hw_server; pkill -9 cs_server
    openFPGALoader -c digilent --fpga-part xc7a100tcsg324 -f <file>

(-c digilent is required; without it libusb reports "no device
found".) The file may be a .bit (bitstream area only, rest of the
flash keeps its content) or a combined .mcs from make_mcs.sh.

Watch the console on /dev/ttyUSB1 at 115200 (the FPGA UART is wired
to the second USB-serial port):

    stdbuf -o0 cat /dev/ttyUSB1 > /tmp/uart_cap.txt

Kill stale cat processes first: multiple concurrent readers of the
tty split bytes between them.

The board self-boots Linux from QSPI after a power cycle or the
PROG button with the mode jumper on QSPI. With the jumper on JTAG,
program the bitstream over JTAG (fpga/program.tcl) -- the ROM then
loads kernel + DTB from the flash exactly as it would in self-boot.

## Rerun from a fresh clone

Requirements: Vivado 2025.2 (at /home/leo/prj/2025.2/Vivado/bin/vivado),
bender 0.32+ (in ~/.local/bin), verilator 5.054+ (in ~/.local/verilator;
the system 5.020 miscompiles peakrdl-generated register blocks),
riscv64-unknown-elf-gcc for the boot ROM.

    git clone git@github.com:Leo2376/generic-soc.git
    cd generic-soc
    git submodule update --init --recursive   # fetches upstream-pinned SHAs
    ./scripts/setup.sh                        # applies patches/ to the submodules
    ./scripts/gen_filelists.sh                # build/all_files*.txt, include dirs
    (cd fw && ./build_bootrom.sh)             # fw/rom.hex for the boot ROM

Simulation (CVA6 boot + DDR smoke test through both serial links):

    ./sim/build.sh && ./build/vsim

FPGA build (synthesis + P&R + bitstream, ~1.5 h; set_param maxThreads 2 and
-jobs 1 keep RAM usage in check on a 16 GB machine):

    cd fpga && vivado -mode batch -source build.tcl -notrace
    # -> fpga/build/generic_soc_n4ddr.bit

Program the board and watch the console:

    cd fpga && vivado -mode batch -source program.tcl -notrace
    stty -F /dev/ttyUSB0 115200 raw -echo && cat /dev/ttyUSB0

Note: Vivado's hw_server detaches the FTDI UART channel while programming;
a USBDEVFS_RESET ioctl brings /dev/ttyUSB0 back without replugging
(`usbreset /dev/bus/usb/.../...` — find the bus/device with `lsusb`), or
unplug/replug the USB cable.

Submodule patches (kept as files in patches/, applied by scripts/setup.sh,
idempotent):

- `hpdcache-bufferable-attribute.patch` — bufferable attribute fix on top of
  the hpdcache commit pinned by upstream cva6 (84793b6)
- `cva6-fpu-latency-artix7.patch` — fpnew pipeline latencies bumped
  (FP32 3, DIVSQRT 4, CONV 4) to close timing on Artix-7 -1
- `serial_link-regen-4ch8lanes.patch` — serial_link register files
  regenerated for NumChannels=4, NumLanes=8 (72 wires), peakrdl regblock

`deps/serial-test` is a local reference only and is intentionally gitignored.

