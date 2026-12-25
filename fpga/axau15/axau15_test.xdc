# Alinx AXAU15 (XCAU15P-2FFVB676I) — first bring-up test constraints.
#
# Pin sources: AXAU15_User_Manual_V1.0.pdf (deps/), cross-checked between
# the CON1/CON2 expansion-port tables and the peripheral tables:
#   sys clock  §2.3  Table 2.3.1   (BANK65 MRCC, SiTime LVDS)
#   UART       §3.5  Table 3.5.1   (BANK86, CP2102GM)
#   keys       §3.10 Table 3.10.1  (BANK65, active-low)
#   LEDs       §3.11 Table 3.11.1  (BANK65 / BANK64)
# Bank IO voltages (§2.7 / §3.12): BANK64/65/66 = 1.8 V, BANK84/85/86 = 3.3 V.
# QSPI flash (BANK0 dedicated pins, §2.5) intentionally unconstrained here:
# this test is JTAG-programmed only.

# --- System clock: 200 MHz differential (SiTime SiT9121AI) ---------------
set_property -dict {PACKAGE_PIN T24   IOSTANDARD LVDS} [get_ports sys_clk_p]
set_property -dict {PACKAGE_PIN U24   IOSTANDARD LVDS} [get_ports sys_clk_n]
create_clock -period 5.000 -name sys_clk [get_ports sys_clk_p]
# IBUFDS output must route on the clock backbone (MRCC pin).
set_property CLOCK_DEDICATED_ROUTE BACKBONE [get_nets clk_ibuf]

# --- UART (CP2102GM mini-USB), BANK86 @ 3.3 V -----------------------------
# Manual §3.5 Table 3.5.1: UART1_RXD = A12 (FPGA input), UART1_TXD = A13
# (FPGA output). Verified 2026-12-24: original assignment is correct; the
# earlier echo failures were caused by the clk_wiz input-freq bug (2x baud),
# not by pin swapping.
set_property -dict {PACKAGE_PIN A12   IOSTANDARD LVCMOS33} [get_ports uart_rx_i]
set_property -dict {PACKAGE_PIN A13   IOSTANDARD LVCMOS33} [get_ports uart_tx_o]

# --- User LEDs (BANK65 / BANK64) ------------------------------------------
set_property -dict {PACKAGE_PIN W21   IOSTANDARD LVCMOS18} [get_ports led1_o]
set_property -dict {PACKAGE_PIN AC16  IOSTANDARD LVCMOS18} [get_ports led2_o]

# --- User keys (active-low, pulled high when released) --------------------
set_property -dict {PACKAGE_PIN N26   IOSTANDARD LVCMOS18} [get_ports key1_i]
set_property PULLUP true [get_ports key1_i]
set_property -dict {PACKAGE_PIN AA23  IOSTANDARD LVCMOS18} [get_ports key2_i]
set_property PULLUP true [get_ports key2_i]
