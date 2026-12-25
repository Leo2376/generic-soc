# Alinx AXAU15 (XCAU15P-2FFVB676I) — DDR4 MIG bring-up test constraints.
#
# Pin sources: AXAU15_User_Manual_V1.0.pdf Table 2.4.2 (DDR4) + §2.3 clock,
# §3.5 UART, §3.10 keys, §3.11 LEDs. Cross-checked against
# deps/gemini-code-1798192271398.txt (same pins).
#
# DDR4 address/command mapping: the device bus is A[16:0]; the board routes
# A0-A13 directly and the upper three as command pins:
#   adr[16] -> RAS_B (H21), adr[15] -> CAS_B (H22), adr[14] -> WE_B (K26)
# PAR (L24) is left unconnected: parity disabled in the MIG config.
# Only PACKAGE_PIN is set for DDR pins: Vivado generates the DDR4
# IOSTANDARD/INTERNAL_VREF constraints for BANK66 (verified via report_io
# after implementation).

# --- System clock: 200 MHz differential (SiTime SiT9121), BANK65 MRCC ----
set_property -dict {PACKAGE_PIN T24   IOSTANDARD LVDS} [get_ports sys_clk_p]
set_property -dict {PACKAGE_PIN U24   IOSTANDARD LVDS} [get_ports sys_clk_n]
create_clock -period 5.000 -name sys_clk [get_ports sys_clk_p]
set_property CLOCK_DEDICATED_ROUTE BACKBONE [get_nets clk_ibuf]

# --- UART (CP2102GM mini-USB), BANK86 @ 3.3 V -----------------------------
set_property -dict {PACKAGE_PIN A12   IOSTANDARD LVCMOS33} [get_ports uart_rx_i]
set_property -dict {PACKAGE_PIN A13   IOSTANDARD LVCMOS33} [get_ports uart_tx_o]

# --- User LEDs (BANK65 / BANK64, 1.8 V) ------------------------------------
set_property -dict {PACKAGE_PIN W21   IOSTANDARD LVCMOS18} [get_ports led1_o]
set_property -dict {PACKAGE_PIN AC16  IOSTANDARD LVCMOS18} [get_ports led2_o]

# --- User keys (active-low, BANK65 1.8 V) ----------------------------------
set_property -dict {PACKAGE_PIN N26   IOSTANDARD LVCMOS18} [get_ports key1_i]
set_property PULLUP true [get_ports key1_i]
set_property -dict {PACKAGE_PIN AA23  IOSTANDARD LVCMOS18} [get_ports key2_i]
set_property PULLUP true [get_ports key2_i]

# --- DDR4 address bus A0-A13 (BANK66) --------------------------------------
set_property PACKAGE_PIN G25 [get_ports {ddr4_adr[0]}]
set_property PACKAGE_PIN M26 [get_ports {ddr4_adr[1]}]
set_property PACKAGE_PIN L25 [get_ports {ddr4_adr[2]}]
set_property PACKAGE_PIN E26 [get_ports {ddr4_adr[3]}]
set_property PACKAGE_PIN M25 [get_ports {ddr4_adr[4]}]
set_property PACKAGE_PIN F22 [get_ports {ddr4_adr[5]}]
set_property PACKAGE_PIN H26 [get_ports {ddr4_adr[6]}]
set_property PACKAGE_PIN F24 [get_ports {ddr4_adr[7]}]
set_property PACKAGE_PIN G26 [get_ports {ddr4_adr[8]}]
set_property PACKAGE_PIN J23 [get_ports {ddr4_adr[9]}]
set_property PACKAGE_PIN J25 [get_ports {ddr4_adr[10]}]
set_property PACKAGE_PIN J24 [get_ports {ddr4_adr[11]}]
set_property PACKAGE_PIN F25 [get_ports {ddr4_adr[12]}]
set_property PACKAGE_PIN H24 [get_ports {ddr4_adr[13]}]
# Upper address bits are the DDR4 command pins:
set_property PACKAGE_PIN K26 [get_ports {ddr4_adr[14]}]
set_property PACKAGE_PIN H22 [get_ports {ddr4_adr[15]}]
set_property PACKAGE_PIN H21 [get_ports {ddr4_adr[16]}]

# --- DDR4 bank address / bank group -----------------------------------------
set_property PACKAGE_PIN J26 [get_ports {ddr4_ba[0]}]
set_property PACKAGE_PIN G22 [get_ports {ddr4_ba[1]}]
set_property PACKAGE_PIN L22 [get_ports {ddr4_bg[0]}]

# --- DDR4 command, control & clock ------------------------------------------
set_property PACKAGE_PIN K25 [get_ports ddr4_act_n]
set_property PACKAGE_PIN L23 [get_ports {ddr4_cke[0]}]
set_property PACKAGE_PIN H23 [get_ports {ddr4_cs_n[0]}]
set_property PACKAGE_PIN M24 [get_ports {ddr4_odt[0]}]
set_property PACKAGE_PIN G24 [get_ports ddr4_reset_n]
set_property PACKAGE_PIN K22 [get_ports {ddr4_ck_t[0]}]
set_property PACKAGE_PIN K23 [get_ports {ddr4_ck_c[0]}]

# --- DDR4 data mask ----------------------------------------------------------
set_property PACKAGE_PIN E25 [get_ports {ddr4_dm_dbi_n[0]}]
set_property PACKAGE_PIN L18 [get_ports {ddr4_dm_dbi_n[1]}]

# --- DDR4 data bus DQ0-DQ15 --------------------------------------------------
set_property PACKAGE_PIN F23 [get_ports {ddr4_dq[0]}]
set_property PACKAGE_PIN D25 [get_ports {ddr4_dq[1]}]
set_property PACKAGE_PIN E23 [get_ports {ddr4_dq[2]}]
set_property PACKAGE_PIN B26 [get_ports {ddr4_dq[3]}]
set_property PACKAGE_PIN D24 [get_ports {ddr4_dq[4]}]
set_property PACKAGE_PIN D26 [get_ports {ddr4_dq[5]}]
set_property PACKAGE_PIN B25 [get_ports {ddr4_dq[6]}]
set_property PACKAGE_PIN C26 [get_ports {ddr4_dq[7]}]
set_property PACKAGE_PIN M20 [get_ports {ddr4_dq[8]}]
set_property PACKAGE_PIN J20 [get_ports {ddr4_dq[9]}]
set_property PACKAGE_PIN J19 [get_ports {ddr4_dq[10]}]
set_property PACKAGE_PIN M21 [get_ports {ddr4_dq[11]}]
set_property PACKAGE_PIN L20 [get_ports {ddr4_dq[12]}]
set_property PACKAGE_PIN J21 [get_ports {ddr4_dq[13]}]
set_property PACKAGE_PIN K20 [get_ports {ddr4_dq[14]}]
set_property PACKAGE_PIN K21 [get_ports {ddr4_dq[15]}]

# --- DDR4 data strobes -------------------------------------------------------
set_property PACKAGE_PIN D23 [get_ports {ddr4_dqs_t[0]}]
set_property PACKAGE_PIN C24 [get_ports {ddr4_dqs_c[0]}]
set_property PACKAGE_PIN M19 [get_ports {ddr4_dqs_t[1]}]
set_property PACKAGE_PIN L19 [get_ports {ddr4_dqs_c[1]}]
