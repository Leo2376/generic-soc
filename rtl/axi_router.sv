// AXI32 system-bus router for the generic SoC.
//
// One master in (CVA6 via 64->32 downsizer). Two egress paths:
//   - DDR window (full AXI4 bursts)  -> serial link #1 (cached region)
//   - everything else (AXI-Lite)     -> peripheral decoder (single beat)
//
// The CVA6 only issues single-beat AXI4 transactions for uncached accesses
// (AxiBurstWriteEn = 0, no write bursts), so the AXI-Lite egress needs no
// transaction splitting; awlen/arlen are forced to 0 defensively.
//
// Response routing is source-based: a 1-bit flag per ID records which egress
// the last AW/AR of that ID went to; B/R responses are routed back by their
// ID. Response selection uses *validity first* (only the egress that asserts
// valid owns the response for its ID).
module axi_router
    import generic_soc_pkg::*;
(
    input  logic          clk_i,
    input  logic          rst_ni,

    // master side
    input  soc_axi_req_t  req_i,
    output soc_axi_resp_t rsp_o,

    // DDR egress (full AXI4)
    output soc_axi_req_t  ddr_req_o,
    input  soc_axi_resp_t ddr_rsp_i,

    // peripheral egress (AXI-Lite: single beat)
    output soc_axi_req_t  lite_req_o,
    input  soc_axi_resp_t lite_rsp_i
);

    localparam soc_addr_t DdrHi = DdrBase + DdrSize - 1;

    function automatic logic in_ddr(soc_addr_t a);
        return (a >= DdrBase) && (a <= DdrHi);
    endfunction

    // ------------------------------------------------------------------
    // Write path: AW steering + W-target tracking
    // ------------------------------------------------------------------
    // AXI4 forbids interleaving W beats of different AWs, so W beats follow
    // AW acceptance order: a small FIFO of AW targets steers the W channel.
    logic aw_ddr, aw_lite, aw_hs;
    assign aw_ddr  = req_i.aw_valid && in_ddr(req_i.aw.addr);
    assign aw_lite = req_i.aw_valid && !in_ddr(req_i.aw.addr);
    assign aw_hs   = req_i.aw_valid && rsp_o.aw_ready;

    localparam int unsigned AwFifoDepth = 8;
    logic [3:0] aw_cnt;
    // target of W beat n: shift register, head = current W target
    logic [AwFifoDepth-1:0] aw_fifo;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            aw_cnt  <= '0;
            aw_fifo <= '0;
        end else begin
            if (aw_hs && !(req_i.w_valid && req_i.w.last && rsp_o.w_ready && (aw_cnt != 0))) begin
                // push only (no pop this cycle)
                if (aw_cnt < AwFifoDepth) begin
                    aw_fifo <= {aw_ddr, aw_fifo[AwFifoDepth-1:1]};
                    aw_cnt  <= aw_cnt + 1;
                end
            end else if (!(aw_hs) && (req_i.w_valid && req_i.w.last && rsp_o.w_ready && aw_cnt != 0)) begin
                // pop only
                aw_fifo <= {1'b0, aw_fifo[AwFifoDepth-1:1]};
                aw_cnt  <= aw_cnt - 1;
            end else if (aw_hs && (req_i.w_valid && req_i.w.last && rsp_o.w_ready) && aw_cnt == 0) begin
                // simultaneous push+pop with empty fifo: head becomes pushed value
                aw_fifo <= {aw_ddr, aw_fifo[AwFifoDepth-1:1]};
                aw_cnt  <= '0;
            end else if (aw_hs && (req_i.w_valid && req_i.w.last && rsp_o.w_ready) && aw_cnt != 0) begin
                // simultaneous push+pop: shift in new value
                aw_fifo <= {aw_ddr, aw_fifo[AwFifoDepth-1:1]};
                aw_cnt  <= aw_cnt;
            end
        end
    end

    logic w_to_ddr;
    assign w_to_ddr = (aw_cnt == 0) ? aw_ddr : aw_fifo[0];

    // ------------------------------------------------------------------
    // Response source tracking
    // ------------------------------------------------------------------
    // one flag per possible ID value
    logic [2**AxiIdWidthSoC-1:0] b_src_q, r_src_q; // 1 = from DDR
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            b_src_q <= '0;
            r_src_q <= '0;
        end else begin
            if (aw_hs) b_src_q[req_i.aw.id] <= aw_ddr;
            if (req_i.ar_valid && rsp_o.ar_ready) r_src_q[req_i.ar.id] <= in_ddr(req_i.ar.addr);
        end
    end

    // ------------------------------------------------------------------
    // Request steering
    // ------------------------------------------------------------------
    logic ddr_aw_en, ddr_ar_en, ddr_w_en;
    assign ddr_aw_en = aw_ddr;
    assign ddr_ar_en = req_i.ar_valid && in_ddr(req_i.ar.addr);
    assign ddr_w_en  = req_i.w_valid  && w_to_ddr;

    always_comb begin
        // ---- AW ----
        ddr_req_o.aw_valid  = ddr_aw_en;
        lite_req_o.aw_valid = aw_lite;
        ddr_req_o.aw        = req_i.aw;
        lite_req_o.aw       = req_i.aw;
        lite_req_o.aw.len   = '0;

        // ---- W ----
        ddr_req_o.w_valid  = ddr_w_en;
        ddr_req_o.w        = req_i.w;
        // the lite egress carries its single W beat with the AW
        lite_req_o.w_valid = req_i.w_valid && !w_to_ddr;
        lite_req_o.w       = req_i.w;

        // ---- AR ----
        ddr_req_o.ar_valid  = ddr_ar_en;
        lite_req_o.ar_valid = req_i.ar_valid && !in_ddr(req_i.ar.addr);
        ddr_req_o.ar        = req_i.ar;
        lite_req_o.ar       = req_i.ar;
        lite_req_o.ar.len   = '0;

        // ---- ready back to master ----
        rsp_o.aw_ready = aw_ddr   ? ddr_rsp_i.aw_ready  : lite_rsp_i.aw_ready;
        rsp_o.w_ready  = ddr_w_en ? ddr_rsp_i.w_ready   : lite_rsp_i.w_ready;
        rsp_o.ar_ready = ddr_ar_en ? ddr_rsp_i.ar_ready : lite_rsp_i.ar_ready;
    end

    // ------------------------------------------------------------------
    // Response steering (validity first; ID flags break ties for same ID)
    // ------------------------------------------------------------------
    logic use_ddr_b, use_ddr_r;
    assign use_ddr_b = ddr_rsp_i.b_valid && (!lite_rsp_i.b_valid || b_src_q[ddr_rsp_i.b.id]);
    assign use_ddr_r = ddr_rsp_i.r_valid && (!lite_rsp_i.r_valid || r_src_q[ddr_rsp_i.r.id]);

    always_comb begin
        rsp_o.b        = use_ddr_b ? ddr_rsp_i.b  : lite_rsp_i.b;
        rsp_o.b_valid  = ddr_rsp_i.b_valid || lite_rsp_i.b_valid;
        ddr_req_o.b_ready  = use_ddr_b  && req_i.b_ready;
        lite_req_o.b_ready = !use_ddr_b && req_i.b_ready;

        rsp_o.r        = use_ddr_r ? ddr_rsp_i.r  : lite_rsp_i.r;
        rsp_o.r_valid  = ddr_rsp_i.r_valid || lite_rsp_i.r_valid;
        ddr_req_o.r_ready  = use_ddr_r  && req_i.r_ready;
        lite_req_o.r_ready = !use_ddr_r && req_i.r_ready;
    end

endmodule
