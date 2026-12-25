# Alinx AXAU15 (XCAU15P-2FFVB676I) — QSPI flash ID probe constraints.
# Pin sources: AXAU15_User_Manual_V1.0.pdf (deps/), same as axau15_test.xdc.
# QSPI flash (BANK0 dedicated pins) intentionally unconstrained: accessed
# through STARTUPE3 (FCSBO/USRCCLKO/DO/DI/DTS), not top-level ports.

# --- System clock: 200 MHz differential (SiTime SiT9121AI) ---------------
set_property -dict {PACKAGE_PIN T24   IOSTANDARD LVDS} [get_ports sys_clk_p]
set_property -dict {PACKAGE_PIN U24   IOSTANDARD LVDS} [get_ports sys_clk_n]
create_clock -period 5.000 -name sys_clk [get_ports sys_clk_p]
# IBUFDS output must route on the clock backbone (MRCC pin).
set_property CLOCK_DEDICATED_ROUTE BACKBONE [get_nets clk_ibuf]

# --- UART (CP2102GM mini-USB), BANK86 @ 3.3 V, TX only --------------------
set_property -dict {PACKAGE_PIN A13   IOSTANDARD LVCMOS33} [get_ports uart_tx_o]

# --- User LEDs (BANK65 / BANK64) ------------------------------------------
set_property -dict {PACKAGE_PIN W21   IOSTANDARD LVCMOS18} [get_ports led1_o]
set_property -dict {PACKAGE_PIN AC16  IOSTANDARD LVCMOS18} [get_ports led2_o]

# --- Boot from JTAG only (no flash in this test) ---------------------------
set_property CONFIG_MODE SPIx4 [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 50 [current_design]
set_property CONFIG_VOLTAGE 1.8 [current_design]
set_property CFGBVS GND [current_design]
