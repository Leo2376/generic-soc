# Project-based flow for the AXAU15 DDR4 MIG bring-up test
# (XCAU15P-2FFVB676I): clk_wiz (200->50 MHz) + ddr4 v2.2 MIG (AXI 128-bit,
# 1200 MT/s, MT40A512M16LY-075 timing model for the -062EIT silicon) + test
# top. Run:  vivado -mode batch -source build_axau15_migtest.tcl -notrace
# Output: fpga/build/axau15_migtest/axau15_migtest.runs/impl_1/top_axau15_migtest.bit
set_param general.maxThreads 4
set script_dir [file normalize [file dirname [info script]]]

set part      xcau15p-ffvb676-2-i
set top       top_axau15_migtest
set xdc       axau15_migtest.xdc
set proj      axau15_migtest

set outdir     "$script_dir/../build"
file mkdir $outdir
cd $script_dir

create_project -force $proj $outdir/$proj -part $part

add_files -fileset sources_1 "$script_dir/$top.sv"
add_files -fileset constrs_1 "$script_dir/$xdc"
set_property top $top [current_fileset]

# ---- Clock wizard: 200 MHz -> 50 MHz (MMCM) ------------------------------
# Vivado 2025.2 clk_wiz: input freq is CONFIG.PRIM_IN_FREQ (MHz).
create_ip -name clk_wiz -vendor xilinx.com -library ip -module_name mmcm_50mhz
set_property -dict [list \
    CONFIG.PRIM_IN_FREQ               {200.0} \
    CONFIG.CLKOUT1_REQUESTED_OUT_FREQ {50} \
    CONFIG.PRIMITIVE               {MMCM} \
    CONFIG.USE_RESET               {false} \
] [get_ips mmcm_50mhz]
generate_target all [get_ips mmcm_50mhz]

# ---- DDR4 MIG (ddr4 v2.2, the mig_ultra successor) ------------------------
# Board part MT40A512M16LY-062EIT is not in the IP catalog; the -075 timing
# model (same 512M x 16 LY family, 1200 MT/s) is used. System_Clock = No
# Buffer: feed c0_sys_clk_i from the top's IBUFDS (200 MHz). InputClockPeriod
# is in 1 ps units: 4998 = 200 MHz (IP divides by 2 internally: MULT=15,
# DIV=2 -> VCO 1500 MHz, /5 -> 300 MHz ui_clk).
create_ip -name ddr4 -vendor xilinx.com -module_name ddr4_mig
set_property -dict [list \
    CONFIG.System_Clock            {No Buffer} \
    CONFIG.C0.DDR4_MemoryPart       {MT40A512M16LY-075} \
    CONFIG.C0.DDR4_DataWidth        {16} \
    CONFIG.C0.DDR4_TimePeriod       {833} \
    CONFIG.C0.DDR4_AxiSelection     {true} \
    CONFIG.C0.DDR4_AxiDataWidth     {128} \
    CONFIG.C0.DDR4_InputClockPeriod {4998} \
] [get_ips ddr4_mig]
generate_target all [get_ips ddr4_mig]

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

puts "=== AXAU15 MIG test build complete ==="
puts "Bitstream: $outdir/$proj/$proj.runs/impl_1/$top.bit"
