# Minimal batch build for the SD-pad debug design (fast: no SoC, no IP).
set script_dir [file dirname [file normalize [info script]]]
create_project -force sdtest "$script_dir/build_sdtest" -part xc7a100tcsg324-1
add_files "$script_dir/top_sdtest.sv"
set_property top top_sdtest [current_fileset]
add_files -fileset constrs_1 "$script_dir/sdtest.xdc"
set_property -name {STEPS.SYNTH_DESIGN.ARGS.DIRECTIVE} -value {Default} -objects [get_runs synth_1]
launch_runs synth_1 -jobs 8
wait_on_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
puts "DONE"
