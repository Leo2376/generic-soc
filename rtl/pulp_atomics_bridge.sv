// PULP AXI5 AMO plus LR/SC to AXI4 adapter for the CVA6 AXI structs.
// This is a thin port-mapping wrapper; the atomic implementation remains the
// unmodified PULP axi_riscv_atomics module (AMOS + LRSC).
module pulp_atomics_bridge #(
    parameter type axi_req_t  = logic,
    parameter type axi_resp_t = logic,
    parameter int unsigned AxiIdWidth     = 5,
    parameter int unsigned AxiAddrWidth   = 32,
    parameter int unsigned AxiDataWidth   = 64,
    parameter int unsigned AxiUserWidth   = 1,
    parameter int unsigned AxiMaxWriteTxns = 1,
    parameter int unsigned RiscvWordWidth = 64
) (
    input  logic      clk_i,
    input  logic      rst_ni,
    input  axi_req_t  slv_req_i,
    output axi_resp_t slv_resp_o,
    output axi_req_t  mst_req_o,
    input  axi_resp_t mst_resp_i
);

  axi_riscv_atomics #(
      .AXI_ADDR_WIDTH     (AxiAddrWidth),
      .AXI_DATA_WIDTH     (AxiDataWidth),
      .AXI_ID_WIDTH       (AxiIdWidth),
      .AXI_USER_WIDTH     (AxiUserWidth),
      .AXI_MAX_WRITE_TXNS (AxiMaxWriteTxns),
      .RISCV_WORD_WIDTH   (RiscvWordWidth)
  ) i_axi_riscv_atomics (
      .clk_i             (clk_i),
      .rst_ni            (rst_ni),

      .slv_aw_addr_i     (slv_req_i.aw.addr),
      .slv_aw_prot_i     (slv_req_i.aw.prot),
      .slv_aw_region_i   (slv_req_i.aw.region),
      .slv_aw_atop_i     (slv_req_i.aw.atop),
      .slv_aw_len_i      (slv_req_i.aw.len),
      .slv_aw_size_i     (slv_req_i.aw.size),
      .slv_aw_burst_i    (slv_req_i.aw.burst),
      .slv_aw_lock_i     (slv_req_i.aw.lock),
      .slv_aw_cache_i    (slv_req_i.aw.cache),
      .slv_aw_qos_i      (slv_req_i.aw.qos),
      .slv_aw_id_i       (slv_req_i.aw.id),
      .slv_aw_user_i     (slv_req_i.aw.user),
      .slv_aw_ready_o    (slv_resp_o.aw_ready),
      .slv_aw_valid_i    (slv_req_i.aw_valid),

      .slv_ar_addr_i     (slv_req_i.ar.addr),
      .slv_ar_prot_i     (slv_req_i.ar.prot),
      .slv_ar_region_i   (slv_req_i.ar.region),
      .slv_ar_len_i      (slv_req_i.ar.len),
      .slv_ar_size_i     (slv_req_i.ar.size),
      .slv_ar_burst_i    (slv_req_i.ar.burst),
      .slv_ar_lock_i     (slv_req_i.ar.lock),
      .slv_ar_cache_i    (slv_req_i.ar.cache),
      .slv_ar_qos_i      (slv_req_i.ar.qos),
      .slv_ar_id_i       (slv_req_i.ar.id),
      .slv_ar_user_i     (slv_req_i.ar.user),
      .slv_ar_ready_o    (slv_resp_o.ar_ready),
      .slv_ar_valid_i    (slv_req_i.ar_valid),

      .slv_w_data_i      (slv_req_i.w.data),
      .slv_w_strb_i      (slv_req_i.w.strb),
      .slv_w_user_i      (slv_req_i.w.user),
      .slv_w_last_i      (slv_req_i.w.last),
      .slv_w_ready_o     (slv_resp_o.w_ready),
      .slv_w_valid_i     (slv_req_i.w_valid),

      .slv_r_data_o      (slv_resp_o.r.data),
      .slv_r_resp_o      (slv_resp_o.r.resp),
      .slv_r_last_o      (slv_resp_o.r.last),
      .slv_r_id_o        (slv_resp_o.r.id),
      .slv_r_user_o      (slv_resp_o.r.user),
      .slv_r_ready_i     (slv_req_i.r_ready),
      .slv_r_valid_o     (slv_resp_o.r_valid),

      .slv_b_resp_o      (slv_resp_o.b.resp),
      .slv_b_id_o        (slv_resp_o.b.id),
      .slv_b_user_o      (slv_resp_o.b.user),
      .slv_b_ready_i     (slv_req_i.b_ready),
      .slv_b_valid_o     (slv_resp_o.b_valid),

      .mst_aw_addr_o     (mst_req_o.aw.addr),
      .mst_aw_prot_o     (mst_req_o.aw.prot),
      .mst_aw_region_o   (mst_req_o.aw.region),
      .mst_aw_atop_o     (mst_req_o.aw.atop),
      .mst_aw_len_o      (mst_req_o.aw.len),
      .mst_aw_size_o     (mst_req_o.aw.size),
      .mst_aw_burst_o    (mst_req_o.aw.burst),
      .mst_aw_lock_o     (mst_req_o.aw.lock),
      .mst_aw_cache_o    (mst_req_o.aw.cache),
      .mst_aw_qos_o      (mst_req_o.aw.qos),
      .mst_aw_id_o       (mst_req_o.aw.id),
      .mst_aw_user_o     (mst_req_o.aw.user),
      .mst_aw_ready_i    (mst_resp_i.aw_ready),
      .mst_aw_valid_o    (mst_req_o.aw_valid),

      .mst_ar_addr_o     (mst_req_o.ar.addr),
      .mst_ar_prot_o     (mst_req_o.ar.prot),
      .mst_ar_region_o   (mst_req_o.ar.region),
      .mst_ar_len_o      (mst_req_o.ar.len),
      .mst_ar_size_o     (mst_req_o.ar.size),
      .mst_ar_burst_o    (mst_req_o.ar.burst),
      .mst_ar_lock_o     (mst_req_o.ar.lock),
      .mst_ar_cache_o    (mst_req_o.ar.cache),
      .mst_ar_qos_o      (mst_req_o.ar.qos),
      .mst_ar_id_o       (mst_req_o.ar.id),
      .mst_ar_user_o     (mst_req_o.ar.user),
      .mst_ar_ready_i    (mst_resp_i.ar_ready),
      .mst_ar_valid_o    (mst_req_o.ar_valid),

      .mst_w_data_o      (mst_req_o.w.data),
      .mst_w_strb_o      (mst_req_o.w.strb),
      .mst_w_user_o      (mst_req_o.w.user),
      .mst_w_last_o      (mst_req_o.w.last),
      .mst_w_ready_i     (mst_resp_i.w_ready),
      .mst_w_valid_o     (mst_req_o.w_valid),

      .mst_r_data_i      (mst_resp_i.r.data),
      .mst_r_resp_i      (mst_resp_i.r.resp),
      .mst_r_last_i      (mst_resp_i.r.last),
      .mst_r_id_i        (mst_resp_i.r.id),
      .mst_r_user_i      (mst_resp_i.r.user),
      .mst_r_ready_o     (mst_req_o.r_ready),
      .mst_r_valid_i     (mst_resp_i.r_valid),

      .mst_b_resp_i      (mst_resp_i.b.resp),
      .mst_b_id_i        (mst_resp_i.b.id),
      .mst_b_user_i      (mst_resp_i.b.user),
      .mst_b_ready_o     (mst_req_o.b_ready),
      .mst_b_valid_i     (mst_resp_i.b_valid)
  );

endmodule
