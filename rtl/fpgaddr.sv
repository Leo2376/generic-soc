// -----------------------------------------------------------------------------
// generic-soc "fpgaddr" die: serial link #2 (remote) + AXI data width bridge
// to the DDR controller.
//
// FPGA-side companion of the "core" die: receives DDR AXI traffic over the
// off-chip serial link, converts 32-bit SoC AXI4 to the 128-bit native AXI4
// of the DDR controller (MIG), and serves the slink2 APB registers (reg
// domain = clk_sys_i, crossed inside the slink's own apb_cdc).
// -----------------------------------------------------------------------------
module fpgaddr
    import generic_soc_pkg::*;
    import slink_reg_pkg::*; // NumChannels=4, NumLanes=8, EnDdr=1
(
    input  logic        clk_link2_i,     // DDR controller user clock
    input  logic        rst_link2_ni,
    input  logic        clk_sys_i,       // slink2 APB reg domain
    input  logic        rst_sys_ni,
    // off-chip serial link from the core die
    input  logic [NumChannels-1:0][NumLanes-1:0] ddr_i,
    output logic [NumChannels-1:0][NumLanes-1:0] ddr_o,
    input  logic [NumChannels-1:0] ddr_rcv_clk_i,
    output logic [NumChannels-1:0] ddr_rcv_clk_o,
    // 128-bit AXI4 to the DDR controller (MIG), all in clk_link2_i domain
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
    // diagnostics
    output logic        dbg_ddr_aw_hs,    // slink2 out AW handshake (clk_link2)
    output logic        dbg_ddr_w_last,   // slink2 out W last beat
    output logic        dbg_ddr_b_hs,     // slink2 out B handshake (write resp)
    output logic        dbg_ddr_r_hs,     // slink2 out R handshake
    output logic [31:0] dbg_ddr_rdata,    // slink2 out R data
    output logic [31:0] dbg_ddr_raddr     // slink2 out last AR addr
);

    soc_axi_req_t  slink2_out_req;
    soc_axi_resp_t slink2_out_rsp;

    // the remote die has no local AXI masters: idle request into slink2;
    // its response port is unused
    soc_axi_req_t  slink2_in_req;
    soc_axi_resp_t slink2_in_rsp;
    assign slink2_in_req = '0;

    slink #(
        .NumCredits (8),
        .NoRegCdc   (1'b0),      // reg clk (clk_sys) crosses to clk_link2 via apb_cdc
        .axi_req_t  (soc_axi_req_t),
        .axi_rsp_t  (soc_axi_resp_t),
        .aw_chan_t  (soc_axi_aw_chan_t),
        .w_chan_t   (soc_axi_w_chan_t),
        .b_chan_t   (soc_axi_b_chan_t),
        .ar_chan_t  (soc_axi_ar_chan_t),
        .r_chan_t   (soc_axi_r_chan_t),
        .apb_req_t  (apb_req_t),
        .apb_rsp_t  (apb_resp_t),
        .apb_addr_t (apb_addr32_t),
        .apb_data_t (apb_data32_t),
        .apb_strb_t (apb_strb32_t)
    ) u_slink_remote (
        .clk_i        (clk_link2_i),
        .rst_ni       (rst_link2_ni),
        .clk_sl_i     (clk_link2_i),
        .rst_sl_ni    (rst_link2_ni),
        .clk_reg_i    (clk_sys_i),
        .rst_reg_ni   (rst_sys_ni),
        .testmode_i   (1'b0),
        .axi_in_req_i (slink2_in_req),
        .axi_in_rsp_o (slink2_in_rsp),
        .axi_out_req_o(slink2_out_req),
        .axi_out_rsp_i(slink2_out_rsp),
        // the 72-wire chip boundary carries no register bus: the remote
        // link runs on reset defaults (board reset, link clock always on)
        .apb_req_i    ('0),
        .apb_rsp_o    (),
        .ddr_rcv_clk_i(ddr_rcv_clk_i),
        .ddr_rcv_clk_o(ddr_rcv_clk_o),
        .ddr_i        (ddr_i),
        .ddr_o        (ddr_o),
        .isolated_i   (2'b00),
        .isolate_o    (),
        .clk_ena_o    (),
        .reset_no     ()
    );

    // AXI data width converter: 32-bit SoC AXI4 <-> 128-bit MIG native AXI4
    // (both sides in the clk_link2_i domain; slave-side ID width 5 = CVA6)
`ifndef GENERIC_SOC_SIM
    axi_dwc u_dwc (
        .s_axi_aclk     (clk_link2_i),
        .s_axi_aresetn  (rst_link2_ni),
        .s_axi_awid     (slink2_out_req.aw.id),
        .s_axi_awaddr   (slink2_out_req.aw.addr),
        .s_axi_awlen    (slink2_out_req.aw.len),
        .s_axi_awsize   (slink2_out_req.aw.size),
        .s_axi_awburst  (slink2_out_req.aw.burst),
        .s_axi_awlock   ({{1'b0}, slink2_out_req.aw.lock}),
        .s_axi_awcache  (slink2_out_req.aw.cache),
        .s_axi_awprot   (3'b000),
        .s_axi_awregion (4'b0000),
        .s_axi_awqos    (4'b0000),
        .s_axi_awvalid  (slink2_out_req.aw_valid),
        .s_axi_awready  (slink2_out_rsp.aw_ready),
        .s_axi_wdata    (slink2_out_req.w.data),
        .s_axi_wstrb    (slink2_out_req.w.strb),
        .s_axi_wlast    (slink2_out_req.w.last),
        .s_axi_wvalid   (slink2_out_req.w_valid),
        .s_axi_wready   (slink2_out_rsp.w_ready),
        .s_axi_bid      (slink2_out_rsp.b.id),
        .s_axi_bresp    (slink2_out_rsp.b.resp),
        .s_axi_bvalid   (slink2_out_rsp.b_valid),
        .s_axi_bready   (slink2_out_req.b_ready),
        .s_axi_arid     (slink2_out_req.ar.id),
        .s_axi_araddr   (slink2_out_req.ar.addr),
        .s_axi_arlen    (slink2_out_req.ar.len),
        .s_axi_arsize   (slink2_out_req.ar.size),
        .s_axi_arburst  (slink2_out_req.ar.burst),
        .s_axi_arlock   ({{1'b0}, slink2_out_req.ar.lock}),
        .s_axi_arcache  (slink2_out_req.ar.cache),
        .s_axi_arprot   (3'b000),
        .s_axi_arregion (4'b0000),
        .s_axi_arqos    (4'b0000),
        .s_axi_arvalid  (slink2_out_req.ar_valid),
        .s_axi_arready  (slink2_out_rsp.ar_ready),
        .s_axi_rid      (slink2_out_rsp.r.id),
        .s_axi_rdata    (slink2_out_rsp.r.data),
        .s_axi_rresp    (slink2_out_rsp.r.resp),
        .s_axi_rlast    (slink2_out_rsp.r.last),
        .s_axi_rvalid   (slink2_out_rsp.r_valid),
        .s_axi_rready   (slink2_out_req.r_ready),
        .m_axi_awaddr (mig_awaddr_o),
        .m_axi_awlen (mig_awlen_o),
        .m_axi_awsize (mig_awsize_o),
        .m_axi_awburst (mig_awburst_o),
        .m_axi_awlock (mig_awlock_o),
        .m_axi_awcache (mig_awcache_o),
        .m_axi_awprot (mig_awprot_o),
        .m_axi_awregion (),
        .m_axi_awqos (mig_awqos_o),
        .m_axi_awvalid (mig_awvalid_o),
        .m_axi_awready (mig_awready_i),
        .m_axi_wdata (mig_wdata_o),
        .m_axi_wstrb (mig_wstrb_o),
        .m_axi_wlast (mig_wlast_o),
        .m_axi_wvalid (mig_wvalid_o),
        .m_axi_wready (mig_wready_i),
        .m_axi_bresp (mig_bresp_i),
        .m_axi_bvalid (mig_bvalid_i),
        .m_axi_bready (mig_bready_o),
        .m_axi_araddr (mig_araddr_o),
        .m_axi_arlen (mig_arlen_o),
        .m_axi_arsize (mig_arsize_o),
        .m_axi_arburst (mig_arburst_o),
        .m_axi_arlock (mig_arlock_o),
        .m_axi_arcache (mig_arcache_o),
        .m_axi_arprot (mig_arprot_o),
        .m_axi_arregion (),
        .m_axi_arqos (mig_arqos_o),
        .m_axi_arvalid (mig_arvalid_o),
        .m_axi_arready (mig_arready_i),
        .m_axi_rdata (mig_rdata_i),
        .m_axi_rresp (mig_rresp_i),
        .m_axi_rlast (mig_rlast_i),
        .m_axi_rvalid (mig_rvalid_i),
        .m_axi_rready (mig_rready_o)
    );
`endif

    // diagnostics
    assign dbg_ddr_aw_hs  = slink2_out_req.aw_valid && slink2_out_rsp.aw_ready;
    assign dbg_ddr_w_last = slink2_out_req.w_valid && slink2_out_rsp.w_ready && slink2_out_req.w.last;
    assign dbg_ddr_b_hs   = slink2_out_rsp.b_valid && slink2_out_req.b_ready;
    assign dbg_ddr_r_hs   = slink2_out_rsp.r_valid && slink2_out_req.r_ready;
    assign dbg_ddr_rdata  = slink2_out_rsp.r.data;
    assign dbg_ddr_raddr  = slink2_out_req.ar.addr;

endmodule
