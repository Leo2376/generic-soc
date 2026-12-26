// FPGA top for Alinx AXAU15 (xcau15p-ffvb676-2-i) — generic SoC.
// CVA6 (RV64GC) + 32-bit AXI system bus + serial link pair (4ch x 8 lanes,
// 72 IF wires) + DDR4 via Xilinx AXI width converter + ddr4 v2.2 MIG.
// Alinx counterpart of fpga/top_n4ddr.sv (kept for the Nexys4 DDR):
//   clk_sys 30 MHz (clk_wiz from the 200 MHz board oscillator) — same as
//   n4ddr, so rtl/generic_soc.sv CLK_HZ and the DTB clocks are unchanged.
//   clk_link2_i = MIG ui_clk (300 MHz): serial link #2 + DDR AXI domain.
//   DDR4 MIG: single 16-bit MT40A512M16LY-062EIT (BANK66), 1200 MT/s,
//   AXI 128-bit — same width as the Nexys4 DDR2 MIG, so axi_dwc is
//   unchanged. Ethernet (RMII) is not ported to RGMII yet: eth ports are
//   tied off and the DTB has no eth node.
module top_alinxU15
    import generic_soc_pkg::*;
(
    input  logic sys_clk_p,   // 200 MHz differential, BANK65 MRCC T24/U24
    input  logic sys_clk_n,   // U24

    input  logic key1_i,      // active-low push button, BANK65 N26 (reset)

    input  logic uart_rx_i,   // CP2102 TX -> FPGA, BANK86 A12 (3.3 V)
    output logic uart_tx_o,   // FPGA -> CP2102 RX, BANK86 A13 (3.3 V)

    output logic [1:0] led,   // W21 (calib done), AC16 (heartbeat)

    // GPIO bank (8 pins on J33 header, BANK84/85, 3.3 V)
    inout  wire [7:0]   gpio_io,

    // microSD bit-bang bank (BANK65, 1.8 V; no DTB node yet)
    inout  wire [5:0]   sd_gpio_io,

    // Ethernet MDIO (unused: RMII MAC not ported to RGMII). Must be pinned
    // or the SoC's MDIO IOBUF fails IO placement.
    inout  wire         eth_mdio_io,

    // QSPI config flash (user access after configuration) is reached via
    // STARTUPE3's DO/DI/DTS/FCSBO pins (BANK0 config pins AA12/AD11/AC12/
    // AC11/AE11): UltraScale+ config pins are only accessible through the
    // startup primitive, not through IOBUFs or top-level ports.

    // DDR4 physical interface (MIG; pins in axau15.xdc)
    inout  wire [15:0] ddr4_dq,
    inout  wire [1:0]  ddr4_dqs_c,
    inout  wire [1:0]  ddr4_dqs_t,
    output wire [16:0] ddr4_adr,   // A0-A13 + WE/CAS/RAS (A14-A16)
    output wire [1:0]  ddr4_ba,
    output wire [0:0]  ddr4_cke,
    output wire [0:0]  ddr4_cs_n,
    inout  wire [1:0]  ddr4_dm_dbi_n,
    output wire [0:0]  ddr4_odt,
    output wire [0:0]  ddr4_bg,
    output wire        ddr4_reset_n,
    output wire        ddr4_act_n,
    output wire [0:0]  ddr4_ck_t,
    output wire [0:0]  ddr4_ck_c
);

    logic        clk_ibuf, clk_sys, locked;
    logic        rst_sys_n, rst_link2_n;
    logic        mig_ui_clk;       // MIG user interface clock (300 MHz)
    logic        mig_ui_rst;       // active high, ui_clk domain
    logic        calib_done;

    // ------------------------------------------------------------------
    // 30 MHz system clock from the 200 MHz board oscillator (clk_wiz).
    // Same 30 MHz as the Nexys4 port: CLK_HZ/DTB clocks are unchanged.
    // ------------------------------------------------------------------
    IBUFDS #(
        .DIFF_TERM ("TRUE"),
        .IOSTANDARD ("LVDS")
    ) sys_clk_ibuf (
        .I  (sys_clk_p),
        .IB (sys_clk_n),
        .O  (clk_ibuf)
    );

    clk_sys_30mhz clk_sys_wiz (
        .clk_out1 (clk_sys),
        .locked   (locked),
        .clk_in1  (clk_ibuf)
    );

    // reset synchronizer for clk_sys (active-low release), gated by KEY1
    logic [2:0] rst_ff;
    always_ff @(posedge clk_sys or negedge locked) begin
        if (!locked)
            rst_ff <= 3'b000;
        else
            rst_ff <= {1'b1, rst_ff[2:1]};
    end
    assign rst_sys_n = rst_ff[0] & key1_i;

    // ------------------------------------------------------------------
    // SoC
    // ------------------------------------------------------------------
    // 128-bit AXI4 between fpgaddr's width bridge and the MIG (ui_clk)
    logic [127:0] mig_rdata;
    logic [31:0]  mig_awaddr, mig_araddr;
    logic [7:0]   mig_awlen, mig_arlen;
    logic [2:0]   mig_awsize, mig_arsize;
    logic [1:0]   mig_awburst, mig_arburst, mig_bresp, mig_rresp;
    logic [0:0]   mig_awlock, mig_arlock;
    logic [3:0]   mig_awcache, mig_arcache;
    logic [2:0]   mig_awprot, mig_arprot;
    logic [3:0]   mig_awqos, mig_arqos;
    logic         mig_awvalid, mig_awready, mig_wvalid, mig_wready;
    logic         mig_bvalid, mig_bready, mig_arvalid, mig_arready;
    logic         mig_rvalid, mig_rready, mig_wlast, mig_rlast;
    logic [127:0] mig_wdata;
    logic [15:0]  mig_wstrb;

    logic          uart_irq, mtip, msip;
    logic [63:0]   mtime;
    logic          qspi_sclk;     // from the SoC, into STARTUPE2 (CCLK)
    logic          qspi_busy;     // three-state CCLK when the engine idles
    logic          dbg_shim_aw_s, dbg_shim_aw_m, dbg_shim_b_m, dbg_p0_aw;

    // Internal QSPI user-path nets (bridged to config pins below)
    logic        qspi_cs_w;
    logic [3:0]  qspi_dq_o, qspi_dq_oe, qspi_dq_i;

    generic_soc u_soc (
        .clk_sys_i    (clk_sys),
        .rst_sys_ni   (rst_sys_n),
        .clk_link2_i  (mig_ui_clk),
        .rst_link2_ni (rst_link2_n),
        .mig_awvalid_o (mig_awvalid),  .mig_awready_i (mig_awready),
        .mig_awaddr_o  (mig_awaddr),   .mig_awlen_o   (mig_awlen),
        .mig_awsize_o  (mig_awsize),   .mig_awburst_o (mig_awburst),
        .mig_awlock_o  (mig_awlock),   .mig_awcache_o (mig_awcache),
        .mig_awprot_o  (mig_awprot),   .mig_awqos_o   (mig_awqos),
        .mig_wvalid_o  (mig_wvalid),   .mig_wready_i  (mig_wready),
        .mig_wdata_o   (mig_wdata),    .mig_wstrb_o   (mig_wstrb),
        .mig_wlast_o   (mig_wlast),
        .mig_bvalid_i  (mig_bvalid),   .mig_bready_o  (mig_bready),
        .mig_bresp_i   (mig_bresp),
        .mig_arvalid_o (mig_arvalid),  .mig_arready_i (mig_arready),
        .mig_araddr_o  (mig_araddr),   .mig_arlen_o   (mig_arlen),
        .mig_arsize_o  (mig_arsize),   .mig_arburst_o (mig_arburst),
        .mig_arlock_o  (mig_arlock),   .mig_arcache_o (mig_arcache),
        .mig_arprot_o  (mig_arprot),   .mig_arqos_o   (mig_arqos),
        .mig_rvalid_i  (mig_rvalid),   .mig_rready_o  (mig_rready),
        .mig_rdata_i   (mig_rdata),    .mig_rresp_i   (mig_rresp),
        .mig_rlast_i   (mig_rlast),
        .uart_rx_i    (uart_rx_i),
        .uart_tx_o    (uart_tx_o),
        .uart_irq_o   (uart_irq),
        .gpio_io      (gpio_io),
        .sd_gpio_io   (sd_gpio_io),
        .qspi_cs_o    (qspi_cs_w),
        .qspi_sclk_o  (qspi_sclk),
        .qspi_busy_o  (qspi_busy),
        .qspi_dq_o    (qspi_dq_o),
        .qspi_dq_oe   (qspi_dq_oe),
        .qspi_dq_i    (qspi_dq_i),
        // Ethernet not ported to RGMII: MAC clocked from clk_sys, inputs
        // tied low, outputs left unconnected (no DTB node, no driver).
        .eth_ref_clk_i (clk_sys),
        .eth_refclk_o  (),
        .eth_txd_o     (),
        .eth_txen_o    (),
        .eth_rxd_i     (2'b00),
        .eth_crsdv_i   (1'b0),
        .eth_rst_no    (),
        .eth_mdc_o     (),
        .eth_mdio_io   (eth_mdio_io),
        .eth_int_n_i   (1'b1),
        .mtime_o      (mtime),
        .mtip_o       (mtip),
        .msip_o       (msip),
        .dbg_alive_led  (),
        .dbg_banner_led (),
        .dbg_ddr_aw_hs  (),
        .dbg_ddr_w_last (),
        .dbg_ddr_b_hs   (),
        .dbg_ddr1_r_hs  (),
        .dbg_shim_aw_s  (dbg_shim_aw_s),
        .dbg_shim_aw_m  (dbg_shim_aw_m),
        .dbg_shim_b_m   (dbg_shim_b_m),
        .dbg_p0_aw_hs   (dbg_p0_aw)
    );

    // ------------------------------------------------------------------
    // QSPI flash user path: all four dedicated config pins go through
    // STARTUPE3 (Vivado retargets STARTUPE2 -> STARTUPE3 on UltraScale+;
    // instantiate STARTUPE3 directly). SCK = USRCCLKO (CCLK, Y11),
    // CS = FCSBO (AA12), DQ[3:0] = DO/DI/DTS (AD11/AC12/AC11/AE11).
    // No XDC pin constraints are needed for these dedicated pins.
    // ------------------------------------------------------------------
    STARTUPE3 #(
        .PROG_USR     ("FALSE"),
        .SIM_CCLK_FREQ(0.0)
    ) i_startupe3 (
        .CFGCLK    (),
        .CFGMCLK   (),
        .DI        (qspi_dq_i),     // 4-bit input from D03..D00
        .EOS       (),
        .PREQ      (),
        .DO        (qspi_dq_o),     // 4-bit output to D03..D00
        .DTS       (~qspi_dq_oe),   // 1 = input/high-Z, 0 = output
        .FCSBO     (qspi_cs_w),     // drives AA12 (QSPI_CS)
        .FCSBTS    (1'b0),          // 0 = output enabled for FCSBO
        .GSR       (1'b0),
        .GTS       (1'b0),
        .KEYCLEARB (1'b1),
        .PACK      (1'b0),
        .USRCCLKO  (qspi_sclk),     // user CCLK (Y11)
        // release CCLK while no user QSPI transfer runs: an idle design
        // must not hold the flash or JTAG flash programming fails
        .USRCCLKTS (~qspi_busy),
        .USRDONEO  (1'b1),
        .USRDONETS (1'b1)           // release DONE to its default behavior
    );

    // ------------------------------------------------------------------
    // DDR4 MIG (ddr4 v2.2). System_Clock = No Buffer: c0_sys_clk_i is
    // fed from the top's IBUFDS output (200 MHz); InputClockPeriod=4998
    // (the IP divides internally: MULT=15, DIV=2 -> VCO 1500 MHz,
    // /5 -> 300 MHz ui_clk).
    // ------------------------------------------------------------------
    ddr4_mig u_ddr4 (
        .c0_sys_clk_i (clk_ibuf),
        .sys_rst      (!rst_sys_n),     // active HIGH
        .c0_init_calib_complete (calib_done),
        .dbg_clk (), .dbg_bus (),

        .c0_ddr4_adr      (ddr4_adr),
        .c0_ddr4_ba       (ddr4_ba),
        .c0_ddr4_cke      (ddr4_cke),
        .c0_ddr4_cs_n     (ddr4_cs_n),
        .c0_ddr4_dm_dbi_n (ddr4_dm_dbi_n),
        .c0_ddr4_dq       (ddr4_dq),
        .c0_ddr4_dqs_c    (ddr4_dqs_c),
        .c0_ddr4_dqs_t    (ddr4_dqs_t),
        .c0_ddr4_odt      (ddr4_odt),
        .c0_ddr4_bg       (ddr4_bg),
        .c0_ddr4_reset_n  (ddr4_reset_n),
        .c0_ddr4_act_n    (ddr4_act_n),
        .c0_ddr4_ck_c     (ddr4_ck_c),
        .c0_ddr4_ck_t     (ddr4_ck_t),

        .c0_ddr4_ui_clk         (mig_ui_clk),
        .c0_ddr4_ui_clk_sync_rst(mig_ui_rst),
        .c0_ddr4_aresetn        (~mig_ui_rst),

        .c0_ddr4_s_axi_awid    (4'b0),
        .c0_ddr4_s_axi_awaddr  (mig_awaddr[29:0]),
        .c0_ddr4_s_axi_awlen   (mig_awlen),
        .c0_ddr4_s_axi_awsize  (mig_awsize),
        .c0_ddr4_s_axi_awburst (mig_awburst),
        .c0_ddr4_s_axi_awlock  (mig_awlock),
        .c0_ddr4_s_axi_awcache (mig_awcache),
        .c0_ddr4_s_axi_awprot  (mig_awprot),
        .c0_ddr4_s_axi_awqos   (mig_awqos),
        .c0_ddr4_s_axi_awvalid (mig_awvalid),
        .c0_ddr4_s_axi_awready (mig_awready),
        .c0_ddr4_s_axi_wdata   (mig_wdata),
        .c0_ddr4_s_axi_wstrb   (mig_wstrb),
        .c0_ddr4_s_axi_wlast   (mig_wlast),
        .c0_ddr4_s_axi_wvalid  (mig_wvalid),
        .c0_ddr4_s_axi_wready  (mig_wready),
        .c0_ddr4_s_axi_bid     (),
        .c0_ddr4_s_axi_bresp   (mig_bresp),
        .c0_ddr4_s_axi_bvalid  (mig_bvalid),
        .c0_ddr4_s_axi_bready  (mig_bready),
        .c0_ddr4_s_axi_arid    (4'b0),
        .c0_ddr4_s_axi_araddr  (mig_araddr[29:0]),
        .c0_ddr4_s_axi_arlen   (mig_arlen),
        .c0_ddr4_s_axi_arsize  (mig_arsize),
        .c0_ddr4_s_axi_arburst (mig_arburst),
        .c0_ddr4_s_axi_arlock  (mig_arlock),
        .c0_ddr4_s_axi_arcache (mig_arcache),
        .c0_ddr4_s_axi_arprot  (mig_arprot),
        .c0_ddr4_s_axi_arqos   (mig_arqos),
        .c0_ddr4_s_axi_arvalid (mig_arvalid),
        .c0_ddr4_s_axi_arready (mig_arready),
        .c0_ddr4_s_axi_rid     (),
        .c0_ddr4_s_axi_rdata   (mig_rdata),
        .c0_ddr4_s_axi_rresp   (mig_rresp),
        .c0_ddr4_s_axi_rlast   (mig_rlast),
        .c0_ddr4_s_axi_rvalid  (mig_rvalid),
        .c0_ddr4_s_axi_rready  (mig_rready)
    );

    assign rst_link2_n = ~mig_ui_rst;

    // LEDs: [0] = calibration done (synced to clk_sys), [1] = heartbeat
    logic calib_done_s1, calib_done_s2;
    always_ff @(posedge clk_sys or negedge locked) begin
        if (!locked) begin
            calib_done_s1 <= 1'b0;
            calib_done_s2 <= 1'b0;
        end else begin
            calib_done_s1 <= calib_done;
            calib_done_s2 <= calib_done_s1;
        end
    end
    assign led[0] = calib_done_s2;
    logic [24:0] hb_cnt;
    always_ff @(posedge clk_sys) hb_cnt <= hb_cnt + 25'd1;
    assign led[1] = ~hb_cnt[24];   // ~0.5 Hz at 30 MHz

endmodule
