# AXAU15 UART diagnostic constraints — ORIGINAL pin assignment from
# manual §3.5 (RX A12 / TX A13). Same clock/LED/key pins as axau15_test.xdc.
set_property -dict {PACKAGE_PIN T24   IOSTANDARD LVDS} [get_ports sys_clk_p]
set_property -dict {PACKAGE_PIN U24   IOSTANDARD LVDS} [get_ports sys_clk_n]
create_clock -period 5.000 -name sys_clk [get_ports sys_clk_p]
set_property CLOCK_DEDICATED_ROUTE BACKBONE [get_nets clk_ibuf]

set_property -dict {PACKAGE_PIN A12   IOSTANDARD LVCMOS33} [get_ports uart_rx_i]
set_property -dict {PACKAGE_PIN A13   IOSTANDARD LVCMOS33} [get_ports uart_tx_o]

set_property -dict {PACKAGE_PIN W21   IOSTANDARD LVCMOS18} [get_ports led1_o]
set_property -dict {PACKAGE_PIN AC16  IOSTANDARD LVCMOS18} [get_ports led2_o]

set_property -dict {PACKAGE_PIN N26   IOSTANDARD LVCMOS18} [get_ports key1_i]
set_property PULLUP true [get_ports key1_i]
set_property -dict {PACKAGE_PIN AA23  IOSTANDARD LVCMOS18} [get_ports key2_i]
set_property PULLUP true [get_ports key2_i]
