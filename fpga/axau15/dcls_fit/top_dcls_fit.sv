// Synthesis-only fit test: does the CVA6-Safe dual-core lockstep block
// (dcls_cva6_block, NUM_DCLS=1, LS mode) with RV64 / no FPU / SV39 /
// 16 KB EDAC caches fit the Alinx AXAU15 (xcau15p-ffvb676-2-i)?
//
// The AXI slave side is stubbed (ready=1, valid=0): this measures area
// only, it does not boot. Build: build_dcls_fit.tcl (synth only).
// Config: dcls_fit_cfg_pkg.sv (package cva6_config_pkg), derived with
// build_fpga_config() below, mirroring deps/cva6-safe/fpga/src/dcls_soc.sv.
module top_dcls_fit (
    input logic clk_i,
    input logic rst_ni,
    // Outputs so synthesis keeps the design (a top with no outputs is
    // pruned to empty): DCLS/ECC error flags and AXI master activity.
    output logic dcls_error_o,
    output logic ecc_error_o,
    output logic axi_aw_valid_o,
    output logic [7:0] axi_aw_addr_o
);

  // CVA6 Xilinx configuration (adapted from dcls_soc.sv build_fpga_config)
  function automatic config_pkg::cva6_cfg_t build_fpga_config(
      config_pkg::cva6_user_cfg_t CVA6UserCfg);
    config_pkg::cva6_user_cfg_t cfg = CVA6UserCfg;
    cfg.ZiCondExtEn = bit'(0);
    cfg.NrNonIdempotentRules = unsigned'(1);
    cfg.NonIdempotentAddrBase = 1024'({64'b0});
    cfg.NonIdempotentLength = 1024'({64'h1_0000});
    // Define execution regions: DRAM, Boot ROM, Debug Module
    cfg.NrExecuteRegionRules = unsigned'(3);
    cfg.ExecuteRegionAddrBase = 1024'({64'h8000_0000, 64'h1_0000, 64'h0});
    cfg.ExecuteRegionLength = 1024'({64'h4000_0000, 64'h10000, 64'h1000});
    // TLB configuration
    cfg.InstrTlbEntries = int'(16);
    cfg.DataTlbEntries = int'(16);
    cfg.UseSharedTlb = bit'(0);
    cfg.SharedTlbDepth = int'(64);

    return build_config_pkg::build_config(cfg);
  endfunction

  localparam config_pkg::cva6_cfg_t CVA6_CFG =
      build_fpga_config(cva6_config_pkg::cva6_cfg);

  localparam type rvfi_probes_instr_t = `RVFI_PROBES_INSTR_T(CVA6_CFG);
  localparam type rvfi_probes_csr_t = `RVFI_PROBES_CSR_T(CVA6_CFG);
  localparam type rvfi_probes_t = struct packed {
    logic csr;
    logic instr;
  };

  localparam int unsigned AXI_ADDR_WIDTH = CVA6_CFG.AxiAddrWidth;
  localparam int unsigned AXI_DATA_WIDTH = CVA6_CFG.AxiDataWidth;
  localparam int unsigned AXI_ID_WIDTH = CVA6_CFG.AxiIdWidth;
  localparam int unsigned AXI_USER_WIDTH = CVA6_CFG.AxiUserWidth;

  // One DCLS pair (2 cores). AXI master side driven by the block; the
  // slave side is stubbed for synthesis.
  AXI_BUS #(
      .AXI_ADDR_WIDTH (AXI_ADDR_WIDTH),
      .AXI_DATA_WIDTH (AXI_DATA_WIDTH),
      .AXI_ID_WIDTH   (AXI_ID_WIDTH),
      .AXI_USER_WIDTH (AXI_USER_WIDTH)
  ) ext_slave_bus[1:0]();

  // AXI slave stubs: toggling signals (not constants!) so synthesis
  // cannot constant-propagate the cache fill paths away. This measures
  // the real block area; constant stubs pruned the cache RAMs to 0 BRAM.
  logic [15:0] stub_cnt;
  always_ff @(posedge clk_i) stub_cnt <= stub_cnt + 1'b1;
  genvar gi;
  generate for (gi = 0; gi < 2; gi++) begin : axi_stub
    assign ext_slave_bus[gi].aw_ready = stub_cnt[gi];
    assign ext_slave_bus[gi].w_ready = stub_cnt[gi + 1];
    assign ext_slave_bus[gi].b_valid = stub_cnt[gi + 2];
    assign ext_slave_bus[gi].b_id = stub_cnt[7:4];
    assign ext_slave_bus[gi].b_resp = stub_cnt[9:8];
    assign ext_slave_bus[gi].ar_ready = stub_cnt[gi + 3];
    assign ext_slave_bus[gi].r_valid = stub_cnt[gi + 4];
    assign ext_slave_bus[gi].r_id = stub_cnt[11:8];
    assign ext_slave_bus[gi].r_data = {stub_cnt, stub_cnt, stub_cnt, stub_cnt};
    assign ext_slave_bus[gi].r_resp = stub_cnt[13:12];
    assign ext_slave_bus[gi].r_last = stub_cnt[gi + 5];
  end endgenerate

  logic dcls_error_arr [0:0];
  logic ecc_error_arr [0:0];

  dcls_cva6_block #(
      .CVA6_CFG          (CVA6_CFG),
      .NUM_DCLS          (1),
      .LS_STEPS          (1),
      .rvfi_probes_instr_t (rvfi_probes_instr_t),
      .rvfi_probes_csr_t   (rvfi_probes_csr_t),
      .rvfi_probes_t       (rvfi_probes_t)
  ) i_dcls_block (
      .clk_i           (clk_i),
      .rst_ni          (rst_ni),
      .boot_addr_i     (64'h1_0000),
      .boot_addr_c1_i  (64'h1_0000),
      .hart_id_i       ('{63'd0}),
      .irq_i           ('{default: 2'b00}),
      .ipi_i           (2'b00),
      .time_irq_i      (2'b00),
      .debug_req_i     ('{default: 2'b00}),
      .rvfi_probes_o   (),
      .dcls_mode_i     (1'b1),  // lockstep
      .dcls_error_o    (dcls_error_arr),
      .ecc_error_o     (ecc_error_arr),
      .ext_slave_bus   (ext_slave_bus)
  );

  assign dcls_error_o  = dcls_error_arr[0];
  assign ecc_error_o   = ecc_error_arr[0];
  assign axi_aw_valid_o = ext_slave_bus[0].aw_valid;
  assign axi_aw_addr_o  = ext_slave_bus[0].aw_addr[7:0];

endmodule
