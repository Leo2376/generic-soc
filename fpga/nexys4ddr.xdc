# Nexys4 DDR (Rev C, xc7a100t-csg324-1) pin constraints for the generic SoC.
# DDR2 pins come from the MIG's own generated constraints (mig_n4ddr.prj),
# applied unscoped at top level (see build.tcl).
# Pin sources: Digilent Nexys-4-DDR-Master.xdc + Digilent Nexys4DDR repo
# User_Demo mig.prj (DDR2) cross-checked against LiteX digilent_nexys4ddr.py.

set_property -dict {PACKAGE_PIN E3   IOSTANDARD LVCMOS33} [get_ports clk100]
create_clock -period 10.000 -name sys_clk [get_ports clk100]
# clk100 also drives the MIG's internal PLL, which the MIG pins to the DDR2
# PHY clock regions below the E3 IOB region; route on the clock backbone.
set_property CLOCK_DEDICATED_ROUTE BACKBONE [get_nets clk100_IBUF]

# UART (PC <-> board FTDI FT2232, channel B).
# Digilent master XDC: uart_txd_in = C4 (FTDI TX -> FPGA),
# uart_rxd_out = D4 (FPGA -> FTDI RX).
set_property -dict {PACKAGE_PIN C4   IOSTANDARD LVCMOS33} [get_ports uart_rx_i]
set_property -dict {PACKAGE_PIN D4   IOSTANDARD LVCMOS33} [get_ports uart_tx_o]

# LEDs 0..15 (H17 K15 J13 N14 R18 V17 U17 U16 / V16 T15 U14 T16 V15 V14 V12 V11)
set_property -dict {PACKAGE_PIN H17  IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN K15  IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN J13  IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN N14  IOSTANDARD LVCMOS33} [get_ports {led[3]}]
set_property -dict {PACKAGE_PIN R18  IOSTANDARD LVCMOS33} [get_ports {led[4]}]
set_property -dict {PACKAGE_PIN V17  IOSTANDARD LVCMOS33} [get_ports {led[5]}]
set_property -dict {PACKAGE_PIN U17  IOSTANDARD LVCMOS33} [get_ports {led[6]}]
set_property -dict {PACKAGE_PIN U16  IOSTANDARD LVCMOS33} [get_ports {led[7]}]
set_property -dict {PACKAGE_PIN V16  IOSTANDARD LVCMOS33} [get_ports {led[8]}]
set_property -dict {PACKAGE_PIN T15  IOSTANDARD LVCMOS33} [get_ports {led[9]}]
set_property -dict {PACKAGE_PIN U14  IOSTANDARD LVCMOS33} [get_ports {led[10]}]
set_property -dict {PACKAGE_PIN T16  IOSTANDARD LVCMOS33} [get_ports {led[11]}]
set_property -dict {PACKAGE_PIN V15  IOSTANDARD LVCMOS33} [get_ports {led[12]}]
set_property -dict {PACKAGE_PIN V14  IOSTANDARD LVCMOS33} [get_ports {led[13]}]
set_property -dict {PACKAGE_PIN V12  IOSTANDARD LVCMOS33} [get_ports {led[14]}]
set_property -dict {PACKAGE_PIN V11  IOSTANDARD LVCMOS33} [get_ports {led[15]}]

# CPU RESET button (active low)
set_property -dict {PACKAGE_PIN C12  IOSTANDARD LVCMOS33} [get_ports cpu_resetn]

# GPIO bank on Pmod JA (8 pins), from the Digilent master XDC
set_property -dict {PACKAGE_PIN C17  IOSTANDARD LVCMOS33} [get_ports {gpio_io[0]}]
set_property -dict {PACKAGE_PIN D18  IOSTANDARD LVCMOS33} [get_ports {gpio_io[1]}]
set_property -dict {PACKAGE_PIN E18  IOSTANDARD LVCMOS33} [get_ports {gpio_io[2]}]
set_property -dict {PACKAGE_PIN G17  IOSTANDARD LVCMOS33} [get_ports {gpio_io[3]}]
set_property -dict {PACKAGE_PIN D17  IOSTANDARD LVCMOS33} [get_ports {gpio_io[4]}]
set_property -dict {PACKAGE_PIN E17  IOSTANDARD LVCMOS33} [get_ports {gpio_io[5]}]
set_property -dict {PACKAGE_PIN F18  IOSTANDARD LVCMOS33} [get_ports {gpio_io[6]}]
set_property -dict {PACKAGE_PIN G18  IOSTANDARD LVCMOS33} [get_ports {gpio_io[7]}]
set_property PULLUP true [get_ports {gpio_io[*]}]

# The two serial_link instances are back-to-back inside the fabric: each
# instance's forwarded ddr_rcv_clk_o feeds the peer's ddr_rcv_clk_i as a
# source-synchronous clock on (mostly) non-dedicated routing. Vivado wants
# these on clock-capable nets; relax the dedicated-route check and tolerate
# CDC timing on the IF wires (identical to the validated simulation setup).
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets -quiet -filter {NAME =~ *rcv_clk*}]

# ---------------------------------------------------------------------------
# Back-to-back serial_link forwarded clocks (4 channels x 2 sides).
# ddr_rcv_clk_o and clk_slow are toggle FFs clocked by each link's own clk_i,
# dividing it by tx_phy_clk_div (RDL reset value 0x8, firmware leaves it
# at reset): forwarded period = 8 x link-clock period. The peer samples the
# 72 IF wires with the forwarded clock; every crossing between the link
# clock domains is intentionally asynchronous (gray CDC FIFOs, validated in
# simulation), so declare one async group per link instance.
# ---------------------------------------------------------------------------
# forwarded link clocks, 1/8 of the link clock (explicit: XDC
# files do not support Tcl control flow)
create_generated_clock -name fwd_h0 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_host/gen_phy_channels\[0\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/C"] \
    [get_pins "u_soc/u_slink_host/gen_phy_channels\[0\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/Q"]
create_generated_clock -name fslow_h0 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_host/gen_phy_channels\[0\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/C"] \
    [get_pins "u_soc/u_slink_host/gen_phy_channels\[0\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/Q"]
create_generated_clock -name fwd_h1 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_host/gen_phy_channels\[1\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/C"] \
    [get_pins "u_soc/u_slink_host/gen_phy_channels\[1\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/Q"]
create_generated_clock -name fslow_h1 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_host/gen_phy_channels\[1\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/C"] \
    [get_pins "u_soc/u_slink_host/gen_phy_channels\[1\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/Q"]
create_generated_clock -name fwd_h2 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_host/gen_phy_channels\[2\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/C"] \
    [get_pins "u_soc/u_slink_host/gen_phy_channels\[2\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/Q"]
create_generated_clock -name fslow_h2 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_host/gen_phy_channels\[2\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/C"] \
    [get_pins "u_soc/u_slink_host/gen_phy_channels\[2\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/Q"]
create_generated_clock -name fwd_h3 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_host/gen_phy_channels\[3\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/C"] \
    [get_pins "u_soc/u_slink_host/gen_phy_channels\[3\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/Q"]
create_generated_clock -name fslow_h3 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_host/gen_phy_channels\[3\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/C"] \
    [get_pins "u_soc/u_slink_host/gen_phy_channels\[3\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/Q"]
create_generated_clock -name fwd_r0 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_remote/gen_phy_channels\[0\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/C"] \
    [get_pins "u_soc/u_slink_remote/gen_phy_channels\[0\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/Q"]
create_generated_clock -name fslow_r0 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_remote/gen_phy_channels\[0\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/C"] \
    [get_pins "u_soc/u_slink_remote/gen_phy_channels\[0\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/Q"]
create_generated_clock -name fwd_r1 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_remote/gen_phy_channels\[1\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/C"] \
    [get_pins "u_soc/u_slink_remote/gen_phy_channels\[1\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/Q"]
create_generated_clock -name fslow_r1 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_remote/gen_phy_channels\[1\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/C"] \
    [get_pins "u_soc/u_slink_remote/gen_phy_channels\[1\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/Q"]
create_generated_clock -name fwd_r2 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_remote/gen_phy_channels\[2\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/C"] \
    [get_pins "u_soc/u_slink_remote/gen_phy_channels\[2\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/Q"]
create_generated_clock -name fslow_r2 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_remote/gen_phy_channels\[2\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/C"] \
    [get_pins "u_soc/u_slink_remote/gen_phy_channels\[2\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/Q"]
create_generated_clock -name fwd_r3 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_remote/gen_phy_channels\[3\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/C"] \
    [get_pins "u_soc/u_slink_remote/gen_phy_channels\[3\].i_slink_phys_layer/i_serial_link_physical_tx/ddr_rcv_clk_o_reg/Q"]
create_generated_clock -name fslow_r3 -divide_by 8 \
    -source [get_pins "u_soc/u_slink_remote/gen_phy_channels\[3\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/C"] \
    [get_pins "u_soc/u_slink_remote/gen_phy_channels\[3\].i_slink_phys_layer/i_serial_link_physical_tx/clk_slow_reg/Q"]

# keep only the names needed by the async groups below:
# fwd_h0 fslow_h0 fwd_h1 fslow_h1 fwd_h2 fslow_h2 fwd_h3 fslow_h3 fwd_r0 fslow_r0 fwd_r1 fslow_r1 fwd_r2 fslow_r2 fwd_r3 fslow_r3

# ---------------------------------------------------------------------------
# QSPI config flash (user access after configuration; CCLK goes through the
# STARTUPE2 and has no user constraint). Pins per the Digilent master XDC.
# ---------------------------------------------------------------------------
# Pins are constrained on the OBUF/IOBUF cells (PACKAGE_PIN on the
# top-level port is rejected for config pins on UltraScale+; the
# IOSTANDARD is a parameter of the primitives in top_n4ddr.sv).
set_property PACKAGE_PIN L13 [get_cells u_qspi_cs_obuf]
set_property PACKAGE_PIN K17 [get_cells {g_qspi_dq[0].u_qspi_dq}]
set_property PACKAGE_PIN K18 [get_cells {g_qspi_dq[1].u_qspi_dq}]
set_property PACKAGE_PIN L14 [get_cells {g_qspi_dq[2].u_qspi_dq}]
set_property PACKAGE_PIN M14 [get_cells {g_qspi_dq[3].u_qspi_dq}]
# weak pull-ups on the flash lines keep them idle before the controller drives
set_property PULLUP true [get_cells u_qspi_cs_obuf]
set_property PULLUP true [get_cells {g_qspi_dq[*].u_qspi_dq}]

# ---------------------------------------------------------------------------
# Ethernet: SMSC LAN8720A, RMII 2-bit @ 50 MHz. The 50 MHz reference is
# pll_sys CLKOUT2, buffered and forwarded on eth_refclk through an ODDR.
# ---------------------------------------------------------------------------
set_property -dict {PACKAGE_PIN D5   IOSTANDARD LVCMOS33} [get_ports eth_refclk]
set_property -dict {PACKAGE_PIN A10  IOSTANDARD LVCMOS33} [get_ports {eth_txd[0]}]
set_property -dict {PACKAGE_PIN A8   IOSTANDARD LVCMOS33} [get_ports {eth_txd[1]}]
set_property -dict {PACKAGE_PIN B9   IOSTANDARD LVCMOS33} [get_ports eth_txen]
set_property -dict {PACKAGE_PIN C11  IOSTANDARD LVCMOS33} [get_ports {eth_rxd[0]}]
set_property -dict {PACKAGE_PIN D10  IOSTANDARD LVCMOS33} [get_ports {eth_rxd[1]}]
set_property -dict {PACKAGE_PIN D9   IOSTANDARD LVCMOS33} [get_ports eth_crsdv]
set_property -dict {PACKAGE_PIN B3   IOSTANDARD LVCMOS33} [get_ports eth_rstn]
set_property -dict {PACKAGE_PIN C9   IOSTANDARD LVCMOS33} [get_ports eth_mdc]
set_property -dict {PACKAGE_PIN A9   IOSTANDARD LVCMOS33} [get_ports eth_mdio]
set_property -dict {PACKAGE_PIN B8   IOSTANDARD LVCMOS33} [get_ports eth_intn]
set_property PULLUP true [get_ports eth_mdio]
set_property PULLUP true [get_ports eth_intn]

# name the forwarded 50 MHz RMII reference clock
create_generated_clock -name eth_clk50 -source [get_pins u_oddr_ethclk/C] \
    [get_ports eth_refclk]

set_clock_groups -asynchronous -name eth_cdc \
  -group [get_clocks {sys_clk clk_sys clk_ref200 clkfb eth_clk50}] \
  -group [get_clocks clk_pll_i] \
  -group [get_clocks {fwd_h0 fwd_h1 fwd_h2 fwd_h3 fslow_h0 fslow_h1 fslow_h2 fslow_h3}] \
  -group [get_clocks {fwd_r0 fwd_r1 fwd_r2 fwd_r3 fslow_r0 fslow_r1 fslow_r2 fslow_r3}]

# microSD socket, SPI-mode bit-bang over the gpio_sd bank (rtl/core.sv slave 10)
#   bit0 SCK   bit1 CMD(MOSI)   bit2 DAT0(MISO)   bit3 DAT3(CS)
#   bit4 CD (card detect)       bit5 socket RESET
# Pins from the Digilent Nexys4 DDR master XDC.
set_property -dict {PACKAGE_PIN B1  IOSTANDARD LVCMOS33} [get_ports {sd_gpio_io[0]}]
set_property -dict {PACKAGE_PIN C1  IOSTANDARD LVCMOS33} [get_ports {sd_gpio_io[1]}]
set_property -dict {PACKAGE_PIN C2  IOSTANDARD LVCMOS33} [get_ports {sd_gpio_io[2]}]
set_property -dict {PACKAGE_PIN D2  IOSTANDARD LVCMOS33} [get_ports {sd_gpio_io[3]}]
set_property -dict {PACKAGE_PIN A1  IOSTANDARD LVCMOS33} [get_ports {sd_gpio_io[4]}]
set_property -dict {PACKAGE_PIN E2  IOSTANDARD LVCMOS33} [get_ports {sd_gpio_io[5]}]
# CMD/DAT0/DAT3 need pullups per the SD spec; CD idles high (inserted = low)
set_property PULLUP true [get_ports {sd_gpio_io[1]}]
set_property PULLUP true [get_ports {sd_gpio_io[2]}]
set_property PULLUP true [get_ports {sd_gpio_io[3]}]
set_property PULLUP true [get_ports {sd_gpio_io[4]}]
