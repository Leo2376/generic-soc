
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
a USBDEVFS_RESET ioctl brings /dev/ttyUSB0 back without replugging (see the
usbreset helper in the session notes, or unplug/replug the USB cable).

Submodule patches (kept as files in patches/, applied by scripts/setup.sh,
idempotent):

- `hpdcache-bufferable-attribute.patch` — bufferable attribute fix on top of
  the hpdcache commit pinned by upstream cva6 (84793b6)
- `cva6-fpu-latency-artix7.patch` — fpnew pipeline latencies bumped
  (FP32 3, DIVSQRT 4, CONV 4) to close timing on Artix-7 -1
- `serial_link-regen-4ch8lanes.patch` — serial_link register files
  regenerated for NumChannels=4, NumLanes=8 (72 wires), peakrdl regblock

`deps/serial-test` is a local reference only and is intentionally gitignored.

