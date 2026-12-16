open_hw_manager
connect_hw_server
set targets [get_hw_targets -quiet]
puts "TARGETS: $targets"
if {[llength $targets] == 0} { puts "NO HW TARGET"; exit 1 }
open_hw_target [lindex $targets 0]
puts "DEVICES: [get_hw_devices]"
set dev [lindex [get_hw_devices] 0]
current_hw_device $dev
set_property PROGRAM.FILE {/home/leo/prj/github/generic-soc/fpga/build/generic_soc_n4ddr.bit} $dev
program_hw_devices $dev
puts "PROGRAMMED OK"
exit 0
