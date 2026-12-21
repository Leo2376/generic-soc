// FPGA top for Digilent Nexys4 DDR (xc7a100tcsg324-1) — generic SoC.
// CVA6 (RV64GC) + 32-bit AXI system bus + serial link pair (4ch x 8 lanes,
// 72 IF wires) + DDR2 via Xilinx AXI width converter + MIG.
//
// Clock plan (same as the validated serial-test bring-up):
//   clk100 (board osc) -> PLL -> clk_sys 50 MHz (CPU/peripherals/slink1)
//   clk_link2_i = MIG ui_clk: serial link #2's link clock AND the DDR AXI
//   domain -> axi_dwc (32<->128) -> MIG S_AXI, all in ui_clk.
// The two serial_link instances share no clock: only their 72 IF wires and
// the forwarded ddr_rcv_clk cross between them.
module top_n4ddr
    import generic_soc_pkg::*;
(
    input  logic        clk100,
    input  logic        cpu_resetn,   // active-low push button

    input  logic        uart_rx_i,
    output logic        uart_tx_o,

    output logic [15:0] led,

    // GPIO bank (8 pins on Pmod JA)
    inout  wire [7:0]   gpio_io,

    // QSPI config flash (user access after configuration)
    output logic        qspi_cs_o,        // to FCS_B pin (idle high)
    inout  wire [3:0]  qspi_dq_io,       // DQ[3:0] on the shared config pins

    // Ethernet (RMII, LAN8720A PHY)
    output wire        eth_refclk,       // 50 MHz to the PHY
    output wire [1:0]  eth_txd,
    output wire        eth_txen,
    input  wire [1:0]  eth_rxd,
    input  wire        eth_crsdv,
    output wire        eth_rstn,
    output wire        eth_mdc,
    inout  wire        eth_mdio,
    input  wire        eth_intn,

    // DDR2 physical interface (MIG; pin constraints from the MIG XDC)
    inout  wire [15:0] ddr2_dq,
    inout  wire [1:0]  ddr2_dqs_n,
    inout  wire [1:0]  ddr2_dqs_p,
    output wire [12:0] ddr2_addr,   // DDR2 MT47H64M16: 13-bit row address
    output wire [2:0]  ddr2_ba,
    output wire        ddr2_ras_n,
    output wire        ddr2_cas_n,
    output wire        ddr2_we_n,
    output wire [0:0]  ddr2_ck_p,
    output wire [0:0]  ddr2_ck_n,
    output wire [0:0]  ddr2_cke,
    output wire [0:0]  ddr2_cs_n,
    output wire [1:0]  ddr2_dm,
    output wire        ddr2_odt
);

    logic        clk_sys, locked;
    logic        clkfb;            // MMCM feedback loop
    logic        clk_ref200;       // 200 MHz MIG iodelay reference clock
    logic        rst_sys_n, rst_link2_n;
    logic        mig_ui_clk;       // MIG user interface clock
    logic        mig_mmcm_locked;  // MIG-internal MMCM lock status
    logic        mig_ui_rst;       // active high, ui_clk domain
    logic        calib_done;

    // ------------------------------------------------------------------
    // 33.33 MHz system clock from the 100 MHz board oscillator
    // (50 MHz missed timing on the -1 grade Artix-7: worst CVA6
    //  lsu_bypass path ~24.6 ns; 40 MHz still had ~0.7 ns violations)
    // ------------------------------------------------------------------
    MMCME2_BASE #(
        .BANDWIDTH          ("OPTIMIZED"),
        .CLKIN1_PERIOD      (10.000),
        .CLKFBOUT_MULT_F    (6.000),   // 100 -> 600 MHz VCO
        .DIVCLK_DIVIDE      (1),
        .CLKOUT0_DIVIDE_F   (20.000),  // -> 30 MHz
        .CLKOUT1_DIVIDE     (3),       // -> 200 MHz (MIG clk_ref)
        .CLKOUT2_DIVIDE     (12),      // -> 50 MHz (RMII reference clock)
        .CLKFBOUT_PHASE     (0.0)
    ) pll_sys (
        .CLKFBOUT   (clkfb),
        .CLKOUT0    (clk_sys),
        .CLKOUT1    (clk_ref200),
        .CLKOUT2    (eth_refclk_int),
        .CLKOUT3    (),
        .CLKOUT4    (),
        .CLKOUT5    (),
        .CLKOUT6    (),
        .LOCKED     (locked),
        .CLKIN1     (clk100),
        .PWRDWN     (1'b0),
        .RST        (1'b0),
        .CLKFBIN    (clkfb)
    );

    // reset synchronizer for clk_sys (active-low release)
    logic [2:0] rst_ff;
    always_ff @(posedge clk_sys or negedge locked) begin
        if (!locked)
            rst_ff <= 3'b000;
        else
            rst_ff <= {1'b1, rst_ff[2:1]};
    end
    assign rst_sys_n = rst_ff[0];

    // ------------------------------------------------------------------
    // Ethernet RMII reference clock: 50 MHz = pll_sys VCO (600) / 12.
    // Buffered for the MAC, forwarded to the PHY through an ODDR (a
    // regular IO pin cannot be driven directly by a BUFG).
    // ------------------------------------------------------------------
    logic eth_refclk_int;
    logic eth_refclk_g;
    BUFG u_buf_eth_refclk (.I(eth_refclk_int), .O(eth_refclk_g));
    ODDR #(
        .DDR_CLK_EDGE ("SAME_EDGE")
    ) u_oddr_ethclk (
        .Q  (eth_refclk),
        .C  (eth_refclk_g),
        .CE (1'b1),
        .D1 (1'b1),   // high on the rising edge
        .D2 (1'b0),   // low on the falling edge
        .R  (1'b0),
        .S  (1'b0)
    );

    // ------------------------------------------------------------------
    // SoC
    // ------------------------------------------------------------------
    soc_axi_req_t  ddr_req;
    soc_axi_resp_t ddr_rsp;
    logic          uart_irq, mtip, msip;
    logic [63:0]   mtime;
    logic          qspi_sclk;     // from the SoC, into STARTUPE2 (CCLK)
    logic          qspi_busy;     // three-state CCLK when the engine idles
    logic          dbg_shim_aw_s, dbg_shim_aw_m, dbg_shim_b_m, dbg_p0_aw;

    generic_soc u_soc (
        .clk_sys_i    (clk_sys),
        .rst_sys_ni   (rst_sys_n),
        .clk_link2_i  (mig_ui_clk),
        .rst_link2_ni (rst_link2_n),
        .ddr_req_o    (ddr_req),
        .ddr_rsp_i    (ddr_rsp),
        .uart_rx_i    (uart_rx_i),
        .uart_tx_o    (uart_tx_o),
        .uart_irq_o   (uart_irq),
        .gpio_io      (gpio_io),
        .qspi_cs_o    (qspi_cs_o),
        .qspi_sclk_o  (qspi_sclk),
        .qspi_busy_o  (qspi_busy),
        .qspi_dq_io   (qspi_dq_io),
        .eth_ref_clk_i (eth_refclk_g),
        .eth_refclk_o  (),
        .eth_txd_o     (eth_txd),
        .eth_txen_o    (eth_txen),
        .eth_rxd_i     (eth_rxd),
        .eth_crsdv_i   (eth_crsdv),
        .eth_rst_no    (eth_rstn),
        .eth_mdc_o     (eth_mdc),
        .eth_mdio_io   (eth_mdio),
        .eth_int_n_i   (eth_intn),
        .mtime_o      (mtime),
        .mtip_o       (mtip),
        .msip_o       (msip),
        .dbg_alive_led  (),
        .dbg_banner_led (),
        .dbg_ddr_aw_hs  (dbg_ddr_aw),
        .dbg_ddr_w_last (dbg_ddr_wl),
        .dbg_ddr_b_hs   (dbg_ddr_b),
        .dbg_ddr1_r_hs  (dbg_ddr_r),
        .dbg_shim_aw_s  (dbg_shim_aw_s),
        .dbg_shim_aw_m  (dbg_shim_aw_m),
        .dbg_shim_b_m   (dbg_shim_b_m),
        .dbg_p0_aw_hs   (dbg_p0_aw)
    );

    // ------------------------------------------------------------------
    // QSPI flash user path: SCK through STARTUPE2 (the CCLK pin is
    // dedicated and cannot be driven as user IO); the DQ pins are shared
    // config pins driven tri-state directly by the SoC (IOBUF inferred).
    // ------------------------------------------------------------------
    STARTUPE2 i_startupe2 (
        .USRCCLKO  (qspi_sclk),   // user CCLK
        // release CCLK while no user QSPI transfer runs: an idle design
        // must not hold the flash or JTAG flash programming fails
        .USRCCLKTS (~qspi_busy),
        .USRDONEO  (1'b1),
        .USRDONETS (1'b1),        // release DONE to its default behavior
        .CFGCLK    (),
        .CFGMCLK   (),
        .EOS       (),
        .GSR       (),
        .GTS       (),
        .KEYCLEARB (1'b1),
        .PACK      (1'b0),
        .PREQ      ()
    );

    // ------------------------------------------------------------------
    // AXI data width converter: 32-bit SoC AXI4 <-> 128-bit MIG native AXI4
    // (both sides in the ui_clk domain; slave-side ID width 5 = CVA6)
    // ------------------------------------------------------------------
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

    axi_dwc u_dwc (
        .s_axi_aclk     (mig_ui_clk),
        .s_axi_aresetn  (~mig_ui_rst),
        .s_axi_awid     (ddr_req.aw.id),
        .s_axi_awaddr   (ddr_req.aw.addr),
        .s_axi_awlen    (ddr_req.aw.len),
        .s_axi_awsize   (ddr_req.aw.size),
        .s_axi_awburst  (ddr_req.aw.burst),
        .s_axi_awlock   ({{1'b0}, ddr_req.aw.lock}),
        .s_axi_awcache  (ddr_req.aw.cache),
        .s_axi_awprot   (3'b000),
        .s_axi_awregion (4'b0000),
        .s_axi_awqos    (4'b0000),
        .s_axi_awvalid  (ddr_req.aw_valid),
        .s_axi_awready  (ddr_rsp.aw_ready),
        .s_axi_wdata    (ddr_req.w.data),
        .s_axi_wstrb    (ddr_req.w.strb),
        .s_axi_wlast    (ddr_req.w.last),
        .s_axi_wvalid   (ddr_req.w_valid),
        .s_axi_wready   (ddr_rsp.w_ready),
        .s_axi_bid      (ddr_rsp.b.id),
        .s_axi_bresp    (ddr_rsp.b.resp),
        .s_axi_bvalid   (ddr_rsp.b_valid),
        .s_axi_bready   (ddr_req.b_ready),
        .s_axi_arid     (ddr_req.ar.id),
        .s_axi_araddr   (ddr_req.ar.addr),
        .s_axi_arlen    (ddr_req.ar.len),
        .s_axi_arsize   (ddr_req.ar.size),
        .s_axi_arburst  (ddr_req.ar.burst),
        .s_axi_arlock   ({{1'b0}, ddr_req.ar.lock}),
        .s_axi_arcache  (ddr_req.ar.cache),
        .s_axi_arprot   (3'b000),
        .s_axi_arregion (4'b0000),
        .s_axi_arqos    (4'b0000),
        .s_axi_arvalid  (ddr_req.ar_valid),
        .s_axi_arready  (ddr_rsp.ar_ready),
        .s_axi_rid      (ddr_rsp.r.id),
        .s_axi_rdata    (ddr_rsp.r.data),
        .s_axi_rresp    (ddr_rsp.r.resp),
        .s_axi_rlast    (ddr_rsp.r.last),
        .s_axi_rvalid   (ddr_rsp.r_valid),
        .s_axi_rready   (ddr_req.r_ready),
        .m_axi_awaddr   (mig_awaddr),
        .m_axi_awlen    (mig_awlen),
        .m_axi_awsize   (mig_awsize),
        .m_axi_awburst  (mig_awburst),
        .m_axi_awlock   (mig_awlock),
        .m_axi_awcache  (mig_awcache),
        .m_axi_awprot   (mig_awprot),
        .m_axi_awregion (),
        .m_axi_awqos    (mig_awqos),
        .m_axi_awvalid  (mig_awvalid),
        .m_axi_awready  (mig_awready),
        .m_axi_wdata    (mig_wdata),
        .m_axi_wstrb    (mig_wstrb),
        .m_axi_wlast    (mig_wlast),
        .m_axi_wvalid   (mig_wvalid),
        .m_axi_wready   (mig_wready),
        .m_axi_bresp    (mig_bresp),
        .m_axi_bvalid   (mig_bvalid),
        .m_axi_bready   (mig_bready),
        .m_axi_araddr   (mig_araddr),
        .m_axi_arlen    (mig_arlen),
        .m_axi_arsize   (mig_arsize),
        .m_axi_arburst  (mig_arburst),
        .m_axi_arlock   (mig_arlock),
        .m_axi_arcache  (mig_arcache),
        .m_axi_arprot   (mig_arprot),
        .m_axi_arregion (),
        .m_axi_arqos    (mig_arqos),
        .m_axi_arvalid  (mig_arvalid),
        .m_axi_arready  (mig_arready),
        .m_axi_rdata    (mig_rdata),
        .m_axi_rresp    (mig_rresp),
        .m_axi_rlast    (mig_rlast),
        .m_axi_rvalid   (mig_rvalid),
        .m_axi_rready   (mig_rready)
    );

    ddr2_mig u_ddr2 (
        .ddr2_dq        (ddr2_dq),
        .ddr2_dqs_n     (ddr2_dqs_n),
        .ddr2_dqs_p     (ddr2_dqs_p),
        .ddr2_addr      (ddr2_addr),
        .ddr2_ba        (ddr2_ba),
        .ddr2_ras_n     (ddr2_ras_n),
        .ddr2_cas_n     (ddr2_cas_n),
        .ddr2_we_n      (ddr2_we_n),
        .ddr2_ck_p      (ddr2_ck_p),
        .ddr2_ck_n      (ddr2_ck_n),
        .ddr2_cke       (ddr2_cke),
        .ddr2_cs_n      (ddr2_cs_n),
        .ddr2_dm        (ddr2_dm),
        .ddr2_odt       (ddr2_odt),

        .sys_clk_i      (clk100),
        .clk_ref_i      (clk_ref200),
        .sys_rst        (cpu_resetn),   // MIG sys_rst is ACTIVE LOW

        .ui_clk         (mig_ui_clk),
        .ui_clk_sync_rst(mig_ui_rst),
        .aresetn        (~mig_ui_rst),
        .init_calib_complete(calib_done),

        // 128-bit AXI4 from the width converter
        .s_axi_awid     (4'b0),
        .s_axi_awaddr   (mig_awaddr),
        .s_axi_awlen    (mig_awlen),
        .s_axi_awsize   (mig_awsize),
        .s_axi_awburst  (mig_awburst),
        .s_axi_awlock   (mig_awlock),
        .s_axi_awcache  (mig_awcache),
        .s_axi_awprot   (mig_awprot),
        .s_axi_awqos    (mig_awqos),
        .s_axi_awvalid  (mig_awvalid),
        .s_axi_awready  (mig_awready),
        .s_axi_wdata    (mig_wdata),
        .s_axi_wstrb    (mig_wstrb),
        .s_axi_wlast    (mig_wlast),
        .s_axi_wvalid   (mig_wvalid),
        .s_axi_wready   (mig_wready),
        .s_axi_bid      (),
        .s_axi_bresp    (mig_bresp),
        .s_axi_bvalid   (mig_bvalid),
        .s_axi_bready   (mig_bready),
        .s_axi_arid     (4'b0),
        .s_axi_araddr   (mig_araddr),
        .s_axi_arlen    (mig_arlen),
        .s_axi_arsize   (mig_arsize),
        .s_axi_arburst  (mig_arburst),
        .s_axi_arlock   (mig_arlock),
        .s_axi_arcache  (mig_arcache),
        .s_axi_arprot   (mig_arprot),
        .s_axi_arqos    (mig_arqos),
        .s_axi_arvalid  (mig_arvalid),
        .s_axi_arready  (mig_arready),
        .s_axi_rid      (),
        .s_axi_rdata    (mig_rdata),
        .s_axi_rresp    (mig_rresp),
        .s_axi_rlast    (mig_rlast),
        .s_axi_rvalid   (mig_rvalid),
        .s_axi_rready   (mig_rready),
        // unused ancillary
        .mmcm_locked    (mig_mmcm_locked),
        .app_sr_req     (1'b0),
        .app_ref_req    (1'b0),
        .app_zq_req     (1'b0),
        .app_sr_active  (),
        .app_ref_ack    (),
        .app_zq_ack     ()
    );

    assign rst_link2_n = ~mig_ui_rst;

    // LEDs: 15:8 = GPIO mirror, 7:0 = status
    assign led[0] = calib_done;
    logic [24:0] hb_cnt;
    always_ff @(posedge clk_sys) hb_cnt <= hb_cnt + 25'd1;
    assign led[1] = ~hb_cnt[24];
    assign led[2] = rst_sys_n;        // CPU reset released
    assign led[3] = mig_mmcm_locked;  // MIG's internal MMCM locked
    // sticky DDR-path bring-up LEDs (clk_link2 domain for aw/w/b):
    // 4: an AW handshake reached the DDR port
    // 5: a W burst completed (last beat accepted)
    // 6: a write B response came back
    // 7: read data returned through the host link (clk_sys)
    logic dbg_ddr_aw, dbg_ddr_wl, dbg_ddr_b, dbg_ddr_r;
    logic ddr_aw_seen, ddr_wl_seen, ddr_b_seen, ddr_r_seen;
    always_ff @(posedge mig_ui_clk or negedge rst_link2_n) begin
        if (!rst_link2_n) begin
            ddr_aw_seen <= 1'b0; ddr_wl_seen <= 1'b0; ddr_b_seen <= 1'b0;
        end else begin
            if (dbg_ddr_aw) ddr_aw_seen <= 1'b1;
            if (dbg_ddr_wl) ddr_wl_seen <= 1'b1;
            if (dbg_ddr_b)  ddr_b_seen  <= 1'b1;
        end
    end
    always_ff @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) ddr_r_seen <= 1'b0;
        else if (dbg_ddr_r) ddr_r_seen <= 1'b1;
    end
    assign led[4] = ddr_aw_seen;
    assign led[5] = ddr_wl_seen;
    assign led[6] = ddr_b_seen;
    assign led[7] = ddr_r_seen;

    // GPIO mirror on LEDs 11:8 (drive with the output latch value)
    logic [7:0] gpio_out_mirror;
    logic [7:0] gpio_oe_mirror;
    always_ff @(posedge clk_sys) begin
        gpio_out_mirror <= u_soc.u_gpio.out_q;
        gpio_oe_mirror  <= u_soc.u_gpio.oe_q;
    end
    assign led[11:8] = gpio_oe_mirror & gpio_out_mirror;

    // sticky write-path ladder on LEDs 15:12 (clk_sys domain):
    // 15: amo shim slave AW handshake (CVA6 store accepted by shim)
    // 14: amo shim master AW handshake (shim AW accepted downstream)
    // 13: demux DDR-port AW handshake (AW accepted into serial link)
    // 12: amo shim slave B handshake (a write B response returned to core)
    logic st_aw_s, st_aw_m, st_p0_aw, st_b_s;
    always_ff @(posedge clk_sys or negedge rst_sys_n) begin
        if (!rst_sys_n) begin
            st_aw_s <= 1'b0; st_aw_m <= 1'b0;
            st_p0_aw <= 1'b0; st_b_s <= 1'b0;
        end else begin
            if (dbg_shim_aw_s) st_aw_s <= 1'b1;
            if (dbg_shim_aw_m) st_aw_m <= 1'b1;
            if (dbg_p0_aw)     st_p0_aw <= 1'b1;
            if (dbg_shim_b_m)  st_b_s <= 1'b1;
        end
    end
    assign led[15] = st_aw_s;
    assign led[14] = st_aw_m;
    assign led[13] = st_p0_aw;
    assign led[12] = st_b_s;

endmodule
