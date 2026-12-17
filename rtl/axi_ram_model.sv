// AXI4 slave RAM model used in simulation in place of the DDR3 MIG.
// Same struct ports as the MIG AXI shim in the FPGA top (soc_axi_pkg types).
// Supports INCR bursts, 32-bit data.
module axi_ram_model
    import generic_soc_pkg::*;
#(
    parameter int unsigned NUM_WORDS = 1 << 27   // 128 MB (matches the real DDR window)
) (
    input  logic clk_i,
    input  logic rst_ni,
    input  soc_axi_req_t  req_i,
    output soc_axi_resp_t rsp_o
);

    logic [7:0] mem [NUM_WORDS];

    // ---------------- read channel ----------------
    logic        rd_active;
    logic [AxiIdWidthSoC-1:0]  rd_id_q;
    logic [31:0] rd_addr_q;
    logic [7:0]  rd_len_q;
    logic [7:0]  rd_beat_q;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            rd_active <= 1'b0;
            rd_id_q   <= '0;
            rd_addr_q <= '0;
            rd_len_q  <= '0;
            rd_beat_q <= '0;
        end else begin
            if (rsp_o.r_valid && req_i.r_ready) begin
                if (rd_beat_q == rd_len_q) begin
                    rd_active <= 1'b0;
                end else begin
                    rd_beat_q <= rd_beat_q + 1'b1;
                end
            end
            if (!rd_active) begin
                if (req_i.ar_valid && rsp_o.ar_ready) begin
                    rd_active <= 1'b1;
                    rd_id_q   <= req_i.ar.id;
                    rd_addr_q <= req_i.ar.addr;
                    rd_len_q  <= req_i.ar.len;
                    rd_beat_q <= '0;
                end
            end
        end
    end

    // accept a new AR whenever idle
    assign rsp_o.ar_ready = ~rd_active;

    // r channel: one beat presented at a time, 1-cycle latency after AR
    logic r_valid_q;
    logic [31:0] r_data_q;
    logic [AxiIdWidthSoC-1:0]  r_id_q;
    logic        r_last_q;

    // byte address masked into the model array so read and write paths
    // alias identically (the real DDR is larger; sim model is small)
    localparam logic [31:0] ADDR_MASK = NUM_WORDS - 1;
    logic [31:0] beat_addr;
    assign beat_addr = (rd_addr_q + ({{24{1'b0}}, rd_beat_q} << 2)) & ADDR_MASK & ~32'h3;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            r_valid_q <= 1'b0;
            r_data_q  <= '0;
            r_id_q    <= '0;
            r_last_q  <= 1'b0;
        end else begin
            if (rd_active && !r_valid_q) begin
                r_valid_q <= 1'b1;
                r_data_q  <= {mem[beat_addr+3], mem[beat_addr+2], mem[beat_addr+1], mem[beat_addr]};
                r_id_q    <= rd_id_q;
                r_last_q  <= (rd_beat_q == rd_len_q);
            end else if (r_valid_q && req_i.r_ready) begin
                r_valid_q <= 1'b0;
            end
        end
    end

    assign rsp_o.r_valid   = r_valid_q;
    assign rsp_o.r.data    = r_data_q;
    assign rsp_o.r.id      = r_id_q;
    assign rsp_o.r.last    = r_last_q;
    assign rsp_o.r.resp    = axi_pkg::RESP_OKAY;
    assign rsp_o.r.user    = '0;

    // ---------------- write channel ----------------
    logic [AxiIdWidthSoC-1:0]  wr_id_q;
    logic [31:0] wr_addr_q;
    logic [7:0]  wr_len_q;
    logic [7:0]  wr_beat_q;

    logic aw_accepted;
    logic w_last_hs;

    assign rsp_o.aw_ready = ~aw_accepted;
    // Only accept W beats while an AW is held. A W beat accepted before its
    // AW would land at the stale wr_addr_q (previous write's address) and
    // corrupt memory. Delaying w_ready until the AW arrives is AXI-legal:
    // masters must hold wvalid until the handshake completes.
    assign rsp_o.w_ready  = aw_accepted;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            aw_accepted <= 1'b0;
            wr_id_q     <= '0;
            wr_addr_q   <= '0;
            wr_len_q    <= '0;
            wr_beat_q   <= '0;
        end else begin
            if (!aw_accepted) begin
                if (req_i.aw_valid && rsp_o.aw_ready) begin
                    aw_accepted <= 1'b1;
                    wr_id_q     <= req_i.aw.id;
                    wr_addr_q   <= req_i.aw.addr;
                    wr_len_q    <= req_i.aw.len;
                    wr_beat_q   <= '0;
                end
            end else if (w_last_hs) begin
                aw_accepted <= 1'b0;
            end
        end
    end

    // write data beats into memory as they arrive
    logic [31:0] w_addr;
    assign w_addr = wr_addr_q + ({{24{1'b0}}, wr_beat_q} << 2);

    // advance the beat counter on every W handshake
    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            wr_beat_q <= '0;
        end else if (req_i.w_valid && rsp_o.w_ready) begin
            wr_beat_q <= wr_beat_q + 1'b1;
        end
    end

    always_ff @(posedge clk_i) begin
        if (rst_ni && req_i.w_valid && rsp_o.w_ready) begin
            for (int b = 0; b < 4; b++) begin
                if (req_i.w.strb[b])
                    mem[((w_addr & ADDR_MASK) & ~32'h3) + b] <= req_i.w.data[8*b +: 8];
            end
        end
    end

    // track beat count on W handshake
    logic [7:0] w_beat_cnt;
    logic       w_last_q;
    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            w_beat_cnt <= '0;
            w_last_q   <= 1'b0;
        end else begin
            if (req_i.w_valid && rsp_o.w_ready) begin
                w_beat_cnt <= w_beat_cnt + 1'b1;
                w_last_q   <= req_i.w.last;
            end
        end
    end

    assign w_last_hs = req_i.w_valid && rsp_o.w_ready && req_i.w.last;

    // B response: after last W beat of an accepted AW
    logic b_valid_q;
    logic [AxiIdWidthSoC-1:0] b_id_q;
    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            b_valid_q <= 1'b0;
            b_id_q    <= '0;
        end else begin
            if (b_valid_q && req_i.b_ready) begin
                b_valid_q <= 1'b0;
            end else if (!b_valid_q && aw_accepted && w_last_hs) begin
                b_valid_q <= 1'b1;
                b_id_q    <= wr_id_q;
            end
        end
    end

    assign rsp_o.b_valid = b_valid_q;
    assign rsp_o.b.id    = b_id_q;
    assign rsp_o.b.resp  = axi_pkg::RESP_OKAY;
    assign rsp_o.b.user  = '0;

endmodule
