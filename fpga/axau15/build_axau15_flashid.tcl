# Project-based flow for the AXAU15 QSPI flash ID probe
# (XCAU15P-2FFVB676I): synth + P&R + bitstream. No MIG/IP.
# Run:  vivado -mode batch -source build_axau15_flashid.tcl -notrace
# Output: fpga/build/axau15_flashid/axau15_flashid.runs/impl_1/top_axau15_flashid.bit
set_param general.maxThreads 4
set script_dir [file normalize [file dirname [info script]]]
set repo       [file normalize "$script_dir/../.."]

set part      xcau15p-ffvb676-2-i
set top       top_axau15_flashid
set xdc       axau15_flashid.xdc
set proj      axau15_flashid

set outdir     "$script_dir/../build"
file mkdir $outdir
cd $script_dir

create_project -force $proj $outdir/$proj -part $part

add_files -fileset sources_1 "$script_dir/$top.sv"
add_files -fileset constrs_1 "$script_dir/$xdc"
set_property top $top [current_fileset]

# ---- Clock wizard: 200 MHz -> 50 MHz (MMCM) ------------------------------
# Vivado 2025.2 clk_wiz: input freq is CONFIG.PRIM_IN_FREQ (MHz,
# USE_FREQ_SYNTH=true). CONFIG.MMCM_CLKIN1_PERIOD is DISABLED and silently
# ignored (IP_Flow 19-3374) -- do not use it.
create_ip -name clk_wiz -vendor xilinx.com -library ip -module_name mmcm_50mhz
set_property -dict [list \
    CONFIG.PRIM_IN_FREQ               {200.0} \
    CONFIG.CLKOUT1_REQUESTED_OUT_FREQ {50} \
    CONFIG.PRIMITIVE               {MMCM} \
    CONFIG.USE_RESET               {false} \
] [get_ips mmcm_50mhz]
generate_target all [get_ips mmcm_50mhz]

# ---- Synth + implementation ----------------------------------------------
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {![string match "*Complete*" [get_property STATUS [get_runs synth_1]]]} {
    error "synth_1 failed: [get_property STATUS [get_runs synth_1]]"
}
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {![string match "*Complete*" [get_property STATUS [get_runs impl_1]]]} {
    error "impl_1 failed: [get_property STATUS [get_runs impl_1]]"
}

puts "=== AXAU15 flashid build complete ==="
puts "Bitstream: $outdir/$proj/$proj.runs/impl_1/$top.bit"
