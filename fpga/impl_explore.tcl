# Re-run implementation only from the existing synth_1 checkpoint with the
# aggressive performance strategy (used when default impl misses timing).
# Run: vivado -mode batch -source impl_explore.tcl -notrace
set_param general.maxThreads 2
set script_dir [file normalize [file dirname [info script]]]
set proj      generic_soc_n4ddr

open_project "$script_dir/build/$proj/$proj.xpr"
set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
reset_run impl_1
launch_runs impl_1 -to_step write_bitstream -jobs 1
wait_on_run impl_1
set prog [get_property PROGRESS [get_runs impl_1]]
puts "IMPL PROGRESS: $prog"
if {$prog ne "100%"} { puts "IMPL FAILED"; exit 1 }

set bitfile [lindex [glob -nocomplain \
    "$script_dir/build/$proj/$proj.runs/impl_1/*.bit"] 0]
if {$bitfile eq ""} { puts "bitstream not found"; exit 1 }
file copy -force $bitfile "$script_dir/build/${proj}.bit"
puts "BUILD DONE: $script_dir/build/${proj}.bit"
exit 0
