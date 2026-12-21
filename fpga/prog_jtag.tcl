open_hw_manager
connect_hw_server
set targets [get_hw_targets]
puts "TARGETS: $targets"
foreach t $targets { open_hw_target $t }
set devs [get_hw_devices]
puts "DEVICES: $devs"
if {[llength $devs] == 0} { puts "NO_DEVICE"; exit 1 }
set dev [lindex $devs 0]
current_hw_device $dev
set_property PROGRAM.FILE {/home/leo/prj/github/generic-soc/fpga/build/generic_soc_n4ddr.bit} $dev
program_hw_devices $dev
puts "PROGRAMMED_OK"
exit 0
