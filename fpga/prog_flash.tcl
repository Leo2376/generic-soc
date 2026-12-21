open_hw_manager
connect_hw_server
open_hw_target localhost:3121/xilinx_tcf/Digilent/210292742325A
set dev [lindex [get_hw_devices] 0]
current_hw_device $dev
set cfgmem [create_hw_cfgmem -hw_device $dev \
    [lindex [get_cfgmem_parts {s25fl128s-3.3v-qspi-x1-single}] 0]]
set_property PROGRAM.BLANK_CHECK 0 $cfgmem
set_property PROGRAM.ERASE 1 $cfgmem
set_property PROGRAM.CFG_PROGRAM 1 $cfgmem
set_property PROGRAM.VERIFY 1 $cfgmem
set_property PROGRAM.FILE {/home/leo/prj/github/generic-soc/fpga/build/generic_soc_n4ddr.mcs} $cfgmem
program_hw_cfgmem $cfgmem
puts "FLASH_PROGRAMMED_OK"
exit 0
