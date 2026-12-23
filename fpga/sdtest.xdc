# Constraints for the standalone SD-pad debug design (Nexys4 DDR)
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]

# 100 MHz system clock (E3) + CPU reset button (C12)
set_property -dict { PACKAGE_PIN E3    IOSTANDARD LVCMOS33 } [get_ports clk100]
create_clock -name clk100 -period 10.000 [get_ports clk100]
set_property -dict { PACKAGE_PIN C12   IOSTANDARD LVCMOS33 } [get_ports cpu_resetn]

# microSD pads (Digilent master XDC pinout)
set_property -dict { PACKAGE_PIN B1 IOSTANDARD LVCMOS33 } [get_ports sd_sck]
set_property -dict { PACKAGE_PIN C1 IOSTANDARD LVCMOS33 } [get_ports sd_cmd]
set_property -dict { PACKAGE_PIN C2 IOSTANDARD LVCMOS33 } [get_ports sd_dat0]
set_property -dict { PACKAGE_PIN D2 IOSTANDARD LVCMOS33 } [get_ports sd_dat3]
set_property -dict { PACKAGE_PIN A1 IOSTANDARD LVCMOS33 } [get_ports sd_cd]
set_property -dict { PACKAGE_PIN E2 IOSTANDARD LVCMOS33 } [get_ports sd_reset]
set_property PULLUP true [get_ports sd_cmd]
set_property PULLUP true [get_ports sd_dat0]
set_property PULLUP true [get_ports sd_dat3]
set_property PULLUP true [get_ports sd_cd]

# USB-UART bridge
set_property -dict { PACKAGE_PIN C4 IOSTANDARD LVCMOS33 } [get_ports uart_rx]
set_property -dict { PACKAGE_PIN D4 IOSTANDARD LVCMOS33 } [get_ports uart_tx]
