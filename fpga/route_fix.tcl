# Incremental timing recovery: post-route phys_opt + reroute + bitstream
# Run: vivado -mode batch -source route_fix.tcl -notrace
set_param general.maxThreads 2
set script_dir [file normalize [file dirname [info script]]]
set proj      generic_soc_n4ddr
set rundir    "$script_dir/build/$proj/$proj.runs/impl_1"

open_checkpoint "$rundir/top_n4ddr_routed.dcp"
phys_opt_design -directive AggressiveExplore
route_design -directive AggressiveExplore
report_timing_summary -file "$rundir/top_n4ddr_timing_summary_fixed.rpt" -warn_on_violation
write_bitstream -force "$rundir/top_n4ddr_fixed.bit"
set bitfile "$rundir/top_n4ddr_fixed.bit"
if {![file exists $bitfile]} { puts "bitstream not found"; exit 1 }
file copy -force $bitfile "$script_dir/build/${proj}.bit"
puts "BUILD DONE: $script_dir/build/${proj}.bit"
exit 0
