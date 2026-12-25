# Program the AXAU15 QSPI flash (MT25QU256) from the combined MCS.
# Run after fpga/axau15/gen_axau15_mcs.tcl:
#   vivado -mode batch -source fpga/axau15/prog_axau15_flash.tcl -notrace
# Flash state must be clean (no QSPI boot since power-on); we boot via JTAG.
open_hw_manager
connect_hw_server
open_hw_target [lindex [get_hw_targets -quiet] 0]
# QSPI flash access via the indirect bridge is flaky at the default 10 MHz
# TCK (Labtools 27-3347 "Failure to set flash parameters"); drop to 3 MHz.
set_property PARAM.FREQUENCY 3000000 [current_hw_target]
puts "JTAG FREQUENCY: [get_property PARAM.FREQUENCY [current_hw_target]]"
set dev [lindex [get_hw_devices] 0]
puts "DEVICE: [get_property NAME $dev]"
current_hw_device $dev
# MT25QU256ABA1EW9-0SIT (256 Mbit, 1.8 V) per AXAU15 manual: the -spi-
# variant (the -qspi- variants are Zynq PS only). Use the mt25qu256 name,
# not mt25qu02g: they expect different JEDEC IDs in Vivado's catalog.
set cfgmem [create_hw_cfgmem -hw_device $dev \
    [lindex [get_cfgmem_parts {mt25qu256-spi-x1_x2_x4}] 0]]
set_property PROGRAM.BLANK_CHECK 0 $cfgmem
set_property PROGRAM.ERASE 1 $cfgmem
set_property PROGRAM.CFG_PROGRAM 1 $cfgmem
set_property PROGRAM.VERIFY 1 $cfgmem
set_property PROGRAM.FILES {/home/leo/prj/github/generic-soc/fpga/build/generic_soc_axau15.mcs} $cfgmem
program_hw_cfgmem $cfgmem
puts "FLASH_PROGRAMMED_OK"
exit 0
