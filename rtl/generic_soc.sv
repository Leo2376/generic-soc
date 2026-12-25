// Generic SoC top: instantiates the "core" die (CVA6 + system bus +
// peripherals + serial link #1) and, on hardware, the "fpgaddr" die
// (serial link #2 + AXI width bridge to the DDR controller).  In simulation
// the serial-link pair is bypassed: the DDR AXI terminates at a behavioral
// RAM model inside core, and the fpgaddr die is not instantiated.
//
// The intent is that "core" can later become a separate chip talking to an
// FPGA that hosts fpgaddr over the 72-wire serial link IF.
module generic_soc
    import generic_soc_pkg::*;
    import slink_reg_pkg::*; // NumChannels=4, NumLanes=8, EnDdr=1
#(
    // clk_sys ticks per QSPI SCK phase (4 -> SCK = clk_sys/8);
    // sim builds may lower it to speed up long flash copies
    parameter int unsigned QspiSckDiv = 4
)
(
    input  logic        clk_sys_i,
    input  logic        rst_sys_ni,
    input  logic        clk_link2_i,
    input  logic        rst_link2_ni,
    // 128-bit AXI4 back-end to the DDR controller (fpgaddr die, MIG ui_clk)
    output logic        mig_awvalid_o,
    input  logic        mig_awready_i,
    output logic [31:0]  mig_awaddr_o,
    output logic [7:0]   mig_awlen_o,
    output logic [2:0]   mig_awsize_o,
    output logic [1:0]   mig_awburst_o,
    output logic [0:0]   mig_awlock_o,
    output logic [3:0]   mig_awcache_o,
    output logic [2:0]   mig_awprot_o,
    output logic [3:0]   mig_awqos_o,
    output logic        mig_wvalid_o,
    input  logic        mig_wready_i,
    output logic [127:0] mig_wdata_o,
    output logic [15:0]  mig_wstrb_o,
    output logic        mig_wlast_o,
    input  logic        mig_bvalid_i,
    output logic        mig_bready_o,
    input  logic [1:0]   mig_bresp_i,
    output logic        mig_arvalid_o,
    input  logic        mig_arready_i,
    output logic [31:0]  mig_araddr_o,
    output logic [7:0]   mig_arlen_o,
    output logic [2:0]   mig_arsize_o,
    output logic [1:0]   mig_arburst_o,
    output logic [0:0]   mig_arlock_o,
    output logic [3:0]   mig_arcache_o,
    output logic [2:0]   mig_arprot_o,
    output logic [3:0]   mig_arqos_o,
    input  logic        mig_rvalid_i,
    output logic        mig_rready_o,
    input  logic [127:0] mig_rdata_i,
    input  logic [1:0]   mig_rresp_i,
    input  logic        mig_rlast_i,
    // UART console
    input  logic        uart_rx_i,
    output logic        uart_tx_o,
    output logic        uart_irq_o,
    // GPIO bank (8 pins)
    inout  wire [7:0]   gpio_io,
    // microSD bit-bang bank
    inout  wire [5:0]   sd_gpio_io,
    // QSPI config flash (user access after configuration)
    output logic        qspi_cs_o,
    output logic        qspi_sclk_o,
    output logic        qspi_busy_o,  // CCLK three-state control (STARTUPE2)
    output logic [3:0]  qspi_dq_o,
    output logic [3:0]  qspi_dq_oe,
    input  logic [3:0]  qspi_dq_i,
    // Ethernet (RMII, LAN8720A PHY on the Nexys4 DDR)
    input  logic        eth_ref_clk_i,   // clean 50 MHz reference (MMCM)
    output logic        eth_refclk_o,    // forwarded to the PHY
    output logic [1:0]  eth_txd_o,
    output logic        eth_txen_o,
    input  logic [1:0]  eth_rxd_i,
    input  logic        eth_crsdv_i,
    output logic        eth_rst_no,
    output logic        eth_mdc_o,
    inout  wire         eth_mdio_io,
    input  logic        eth_int_n_i,
    // interrupts out (for PLIC when integrated)
    output logic [63:0] mtime_o,
    output logic        mtip_o,
    output logic        msip_o,
    // diagnostics
    output logic        dbg_alive_led,
    output logic        dbg_banner_led,
    // bring-up probes (system bus activity)
    output logic        dbg_ar_hs,        // AXI AR handshake (system bus)
    output logic        dbg_ddr_ar_hs,    // AXI AR handshake (DDR egress)
    output logic        dbg_rom_rd,       // boot ROM read
    output logic        dbg_uart_wr,      // UART THR write
    output logic        dbg_uart_rd,      // UART reg read (LSR poll)
    output logic        dbg_ddr_aw_hs,    // slink2 out AW handshake (clk_link2)
    output logic        dbg_ddr_w_last,   // slink2 out W last beat
    output logic        dbg_ddr_b_hs,     // slink2 out B handshake (write resp)
    output logic        dbg_ddr_r_hs,     // slink2 out R handshake
    output logic [31:0] dbg_ddr_rdata,    // slink2 out R data
    output logic [31:0] dbg_ddr_raddr,    // slink2 out last AR addr
    output logic        dbg_ddr1_r_hs,    // host slink1 response R handshake (clk_sys)
    output logic [31:0] dbg_ddr1_rdata,   // host slink1 response R data
    output logic        dbg_ddr1_rlast,   // host slink1 response R last
    output logic        dbg_p0_aw_hs,     // demux port0 AW handshake (pre-slink)
    output logic        dbg_shim_aw_s,    // amo shim slave AW handshake (core in)
    output logic        dbg_shim_aw_m,    // amo shim master AW handshake (downstream)
    output logic        dbg_shim_b_m,     // amo shim master B handshake (write resp back)
    output logic        dbg_p0_w_last,    // demux port0 W last
    output logic [31:0] dbg_p0_aw_addr,   // demux port0 AW addr
    output logic [31:0] dbg_p0_w_data,    // demux port0 W data
    output logic [3:0]  dbg_p0_w_strb,    // demux port0 W strb
    output logic        dbg_p0_w_any,     // demux port0 W beat handshake
    output logic [7:0]  dbg_p0_w_len,     // demux port0 AW len
    output logic [2:0]  dbg_p0_aw_size,   // demux port0 AW size
    output logic        dbg_lite_ar_hs,   // AXI-Lite AR handshake (decoder in)
    output logic        dbg_lite_r_hs,    // AXI-Lite R response
    output logic        dbg_r_hs,         // R response back to core
    output logic        dbg_p1_ar,        // demux port1 AR handshake
    output logic        dbg_p1_ar_v,      // demux port1 AR valid (stuck?)
    output logic [31:0] dbg_ar_addr,      // last AR address (system bus)
    output logic [10:0] dbg_p_arvalid,    // decoder per-slave AR valid
    output logic [2:0]  dbg_aw_sel,       // decoder write slave select
    output logic [2:0]  dbg_aw_sel_q
);


    // ------------------------------------------------------------------
    // core die
    // ------------------------------------------------------------------
    logic [NumChannels-1:0][NumLanes-1:0] link_ddr_o, link_ddr_i;
    logic [NumChannels-1:0] link_rcv_clk_o, link_rcv_clk_i;
    // core-side DDR-path probes (used in sim; superseded by fpgaddr in HW)
    logic        dbg_ddr_aw_hs_c, dbg_ddr_w_last_c, dbg_ddr_b_hs_c, dbg_ddr_r_hs_c;
    logic [31:0] dbg_ddr_rdata_c, dbg_ddr_raddr_c;

    core #(
        .QspiSckDiv ( QspiSckDiv )
    ) u_core (
        .clk_sys_i    (clk_sys_i),
        .rst_sys_ni   (rst_sys_ni),
        .uart_rx_i    (uart_rx_i),
        .uart_tx_o    (uart_tx_o),
        .uart_irq_o   (uart_irq_o),
        .gpio_io      (gpio_io),
        .sd_gpio_io   (sd_gpio_io),
        .qspi_cs_o    (qspi_cs_o),
        .qspi_sclk_o  (qspi_sclk_o),
        .qspi_busy_o  (qspi_busy_o),
        .qspi_dq_o    (qspi_dq_o),
        .qspi_dq_oe   (qspi_dq_oe),
        .qspi_dq_i    (qspi_dq_i),
        .eth_ref_clk_i(eth_ref_clk_i),
        .eth_refclk_o (eth_refclk_o),
        .eth_txd_o    (eth_txd_o),
        .eth_txen_o   (eth_txen_o),
        .eth_rxd_i    (eth_rxd_i),
        .eth_crsdv_i  (eth_crsdv_i),
        .eth_rst_no   (eth_rst_no),
        .eth_mdc_o    (eth_mdc_o),
        .eth_mdio_io  (eth_mdio_io),
        .eth_int_n_i  (eth_int_n_i),
        .mtime_o      (mtime_o),
        .mtip_o       (mtip_o),
        .msip_o       (msip_o),
        .ddr_o        (link_ddr_o),
        .ddr_i        (link_ddr_i),
        .ddr_rcv_clk_o(link_rcv_clk_o),
        .ddr_rcv_clk_i(link_rcv_clk_i),
        .dbg_alive_led (dbg_alive_led),
        .dbg_banner_led(dbg_banner_led),
        .dbg_ar_hs     (dbg_ar_hs),
        .dbg_ddr_ar_hs (dbg_ddr_ar_hs),
        .dbg_ddr_aw_hs (dbg_ddr_aw_hs_c),
        .dbg_ddr_w_last(dbg_ddr_w_last_c),
        .dbg_ddr_b_hs  (dbg_ddr_b_hs_c),
        .dbg_ddr_r_hs  (dbg_ddr_r_hs_c),
        .dbg_ddr_rdata (dbg_ddr_rdata_c),
        .dbg_ddr_raddr (dbg_ddr_raddr_c),
        .dbg_rom_rd    (dbg_rom_rd),
        .dbg_uart_wr   (dbg_uart_wr),
        .dbg_uart_rd   (dbg_uart_rd),
        .dbg_ddr1_r_hs (dbg_ddr1_r_hs),
        .dbg_ddr1_rdata(dbg_ddr1_rdata),
        .dbg_ddr1_rlast(dbg_ddr1_rlast),
        .dbg_p0_aw_hs  (dbg_p0_aw_hs),
        .dbg_shim_aw_s (dbg_shim_aw_s),
        .dbg_shim_aw_m (dbg_shim_aw_m),
        .dbg_shim_b_m  (dbg_shim_b_m),
        .dbg_p0_w_last (dbg_p0_w_last),
        .dbg_p0_aw_addr(dbg_p0_aw_addr),
        .dbg_p0_w_data (dbg_p0_w_data),
        .dbg_p0_w_strb (dbg_p0_w_strb),
        .dbg_p0_w_any  (dbg_p0_w_any),
        .dbg_p0_w_len  (dbg_p0_w_len),
        .dbg_p0_aw_size(dbg_p0_aw_size),
        .dbg_lite_ar_hs(dbg_lite_ar_hs),
        .dbg_lite_r_hs (dbg_lite_r_hs),
        .dbg_r_hs      (dbg_r_hs),
        .dbg_p1_ar     (dbg_p1_ar),
        .dbg_p1_ar_v   (dbg_p1_ar_v),
        .dbg_ar_addr   (dbg_ar_addr),
        .dbg_p_arvalid (dbg_p_arvalid),
        .dbg_aw_sel    (dbg_aw_sel),
        .dbg_aw_sel_q  (dbg_aw_sel_q)
    );

`ifdef GENERIC_SOC_SIM
    // No fpgaddr die in simulation: the DDR model lives inside core; the
    // dbg_ddr_* probes come from the core's DDR-path monitors.
    assign dbg_ddr_aw_hs  = dbg_ddr_aw_hs_c;
    assign dbg_ddr_w_last = dbg_ddr_w_last_c;
    assign dbg_ddr_b_hs   = dbg_ddr_b_hs_c;
    assign dbg_ddr_r_hs   = dbg_ddr_r_hs_c;
    assign dbg_ddr_rdata  = dbg_ddr_rdata_c;
    assign dbg_ddr_raddr  = dbg_ddr_raddr_c;
`else
    // ------------------------------------------------------------------
    // fpgaddr die: second serial link + 32<->128 AXI bridge + DDR IF
    // ------------------------------------------------------------------
    fpgaddr u_fpgaddr (
        .clk_link2_i  (clk_link2_i),
        .rst_link2_ni (rst_link2_ni),
        .clk_sys_i    (clk_sys_i),
        .rst_sys_ni   (rst_sys_ni),
        // crossed: core's transmit IF lands on fpgaddr's receive IF
        .ddr_i        (link_ddr_o),
        .ddr_o        (link_ddr_i),
        .ddr_rcv_clk_i(link_rcv_clk_o),
        .ddr_rcv_clk_o(link_rcv_clk_i),
        .mig_awvalid_o (mig_awvalid_o),  .mig_awready_i (mig_awready_i),
        .mig_awaddr_o  (mig_awaddr_o),   .mig_awlen_o   (mig_awlen_o),
        .mig_awsize_o  (mig_awsize_o),   .mig_awburst_o (mig_awburst_o),
        .mig_awlock_o  (mig_awlock_o),   .mig_awcache_o (mig_awcache_o),
        .mig_awprot_o  (mig_awprot_o),   .mig_awqos_o   (mig_awqos_o),
        .mig_wvalid_o  (mig_wvalid_o),   .mig_wready_i  (mig_wready_i),
        .mig_wdata_o   (mig_wdata_o),    .mig_wstrb_o   (mig_wstrb_o),
        .mig_wlast_o   (mig_wlast_o),
        .mig_bvalid_i  (mig_bvalid_i),   .mig_bready_o  (mig_bready_o),
        .mig_bresp_i   (mig_bresp_i),
        .mig_arvalid_o (mig_arvalid_o),  .mig_arready_i (mig_arready_i),
        .mig_araddr_o  (mig_araddr_o),   .mig_arlen_o   (mig_arlen_o),
        .mig_arsize_o  (mig_arsize_o),   .mig_arburst_o (mig_arburst_o),
        .mig_arlock_o  (mig_arlock_o),   .mig_arcache_o (mig_arcache_o),
        .mig_arprot_o  (mig_arprot_o),   .mig_arqos_o   (mig_arqos_o),
        .mig_rvalid_i  (mig_rvalid_i),   .mig_rready_o  (mig_rready_o),
        .mig_rdata_i   (mig_rdata_i),    .mig_rresp_i   (mig_rresp_i),
        .mig_rlast_i   (mig_rlast_i),
        .dbg_ddr_aw_hs (dbg_ddr_aw_hs),
        .dbg_ddr_w_last(dbg_ddr_w_last),
        .dbg_ddr_b_hs  (dbg_ddr_b_hs),
        .dbg_ddr_r_hs  (dbg_ddr_r_hs),
        .dbg_ddr_rdata (dbg_ddr_rdata),
        .dbg_ddr_raddr (dbg_ddr_raddr)
    );
`endif

endmodule
