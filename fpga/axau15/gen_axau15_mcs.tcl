# Generate the AXAU15 flash MCS from a combined flash image (32 MiB).
# Run after fpga/axau15/make_axau15_flash.py:
#   vivado -mode batch -source fpga/axau15/gen_axau15_mcs.tcl -notrace
set script_dir [file normalize [file dirname [info script]]]
set repo       [file normalize "$script_dir/../.."]

open_project "$repo/fpga/build/generic_soc_axau15/generic_soc_axau15.xpr"
open_run impl_1
# Vivado 2025.2 write_cfgmem has no -part option: the MCS is a plain
# Intel HEX dump of the flash image; the part is chosen at program time
# in prog_axau15_flash.tcl (mt25qu256-spi-x1_x2_x4).
write_cfgmem -force -format MCS -size 32 -interface SPIx4 \
    -loaddata "up 0 $repo/fpga/build/axau15_flash.bin" \
    "$repo/fpga/build/generic_soc_axau15.mcs"
puts "MCS_DONE: $repo/fpga/build/generic_soc_axau15.mcs"
exit 0
