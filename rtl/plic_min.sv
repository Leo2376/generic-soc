// -----------------------------------------------------------------------------
// plic_min.sv -- Minimal RISC-V PLIC (AXI-Lite register interface).
// Targets: 2 (context 0 = M-mode, context 1 = S-mode). Sources: 8
// (1..7 usable, 0 reserved per the PLIC spec).
//
// Register layout (RISC-V PLIC spec):
//   0x000000 + 4*src      priority (src 1..7)
//   0x002000              enable bits for context 0 (M)  [31:0] bits 1..7
//   0x002080              enable bits for context 1 (S)
//   0x200000              threshold, context 0 (M)
//   0x200004              claim/complete, context 0 (M)
//   0x201000              threshold, context 1 (S)
//   0x201004              claim/complete, context 1 (S)
// -----------------------------------------------------------------------------
module plic_min #(
    parameter int unsigned AXI_ADDR_WIDTH = 32,
    parameter int unsigned AXI_DATA_WIDTH = 32
) (
    input  logic                       clk_i,
    input  logic                       rst_ni,

    input  logic [AXI_ADDR_WIDTH-1:0]  awaddr_i,
    input  logic                       awvalid_i,
    output logic                       awready_o,
    input  logic [AXI_DATA_WIDTH-1:0]  wdata_i,
    input  logic                       wvalid_i,
    output logic                       wready_o,
    output logic [1:0]                 bresp_o,
    output logic                       bvalid_o,
    input  logic                       bready_i,
    input  logic [AXI_ADDR_WIDTH-1:0]  araddr_i,
    input  logic                       arvalid_i,
    output logic                       arready_o,
    output logic [AXI_DATA_WIDTH-1:0]  rdata_o,
    output logic [1:0]                 rresp_o,
    input  logic                       rready_i,
    output logic                       rvalid_o,

    input  logic [7:0]                 irq_sources_i, // source 1..7 = bits 1..7
    output logic                       irq_m_o,       // M external interrupt
    output logic                       irq_s_o        // S external interrupt
);
    localparam int unsigned NUM_SRC = 8;

    // ---------------- state ----------------
    logic [2:0] prio_q [NUM_SRC];       // priority per source (src 0 unused)
    logic [7:0] ie_m_q, ie_s_q;         // enables
    logic [2:0] th_m_q, th_s_q;         // thresholds
    logic [7:0] pend_q;                 // pending (level-based gateway)
    logic [2:0] claim_m_q, claim_s_q;   // currently claimed source id (0=none)

    // level gateway: pending follows the input level (with capture)
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            pend_q <= '0;
        end else begin
            for (int s = 1; s < NUM_SRC; s++) begin
                if (irq_sources_i[s]) pend_q[s] <= 1'b1;
                // clear pending when the source is claimed by its context
                if ((claim_m_q == 3'(s) || claim_s_q == 3'(s)) && !irq_sources_i[s])
                    pend_q[s] <= 1'b0;
            end
        end
    end

    // ---------------- arbitration ----------------
    logic [2:0] best_m, best_s;
    always_comb begin
        best_m = 3'd0;
        for (int s = 1; s < NUM_SRC; s++) begin
            if (ie_m_q[s] && pend_q[s] && (prio_q[s] > th_m_q) &&
                ((best_m == 3'd0) || (prio_q[s] > prio_q[best_m])))
                best_m = 3'(s);
        end
        best_s = 3'd0;
        for (int s = 1; s < NUM_SRC; s++) begin
            if (ie_s_q[s] && pend_q[s] && (prio_q[s] > th_s_q) &&
                ((best_s == 3'd0) || (prio_q[s] > prio_q[best_s])))
                best_s = 3'(s);
        end
    end

    assign irq_m_o = (best_m != 3'd0) && (prio_q[best_m] != 3'd0);
    assign irq_s_o = (best_s != 3'd0) && (prio_q[best_s] != 3'd0);

    // claim: reads of claim regs return the best source and lock it
    logic        reg_we, reg_re;
    logic [31:0] rdata_mux;
    logic [AXI_ADDR_WIDTH-1:0] awaddr_q, araddr_q;

    logic claim_m_re, claim_s_re, claim_m_wc, claim_s_wc;
    assign claim_m_re = reg_re && (araddr_q[23:0] == 24'h20_0004);
    assign claim_s_re = reg_re && (araddr_q[23:0] == 24'h20_1004);

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            claim_m_q <= '0;
            claim_s_q <= '0;
        end else begin
            if (claim_m_re)      claim_m_q <= best_m;
            else if (claim_m_wc) claim_m_q <= '0;
            if (claim_s_re)      claim_s_q <= best_s;
            else if (claim_s_wc) claim_s_q <= '0;
        end
    end
    // completion: write of the claimed source id to the claim reg
    assign claim_m_wc = reg_we && (awaddr_q[23:0] == 24'h20_0004) && (wdata_i[7:0] != 8'h0);
    assign claim_s_wc = reg_we && (awaddr_q[23:0] == 24'h20_1004) && (wdata_i[7:0] != 8'h0);

    // ---------------- registers ----------------
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            for (int s = 0; s < NUM_SRC; s++) prio_q[s] <= 3'd0;
            ie_m_q <= '0;
            ie_s_q <= '0;
            th_m_q <= '0;
            th_s_q <= '0;
        end else if (reg_we) begin
            if (awaddr_q[19:16] == 4'h0) begin // priority block 0x000000..0x000FFF
                if (awaddr_q[4:2] != 3'd0)     // src 1..7 (3-bit idx, NUM_SRC=8)
                    prio_q[awaddr_q[4:2]] <= wdata_i[2:0];
            end
            case (awaddr_q[23:0])
                24'h20_0000: th_m_q <= wdata_i[2:0];
                24'h20_1000: th_s_q <= wdata_i[2:0];
                default: ;
            endcase
            // enables: context 0 at 0x2000, context 1 at 0x2080 (per spec
            // 0x2000 + 0x80*ctx); accept both the plain and the spec layout
            if (awaddr_q[23:12] == 12'h002) begin
                if (awaddr_q[7] == 1'b0) ie_m_q <= wdata_i[7:0];
                else                     ie_s_q <= wdata_i[7:0];
            end
        end
    end

    always_comb begin
        rdata_mux = 32'h0;
        if (araddr_q[19:16] == 4'h0) begin
            if (araddr_q[4:2] < 3'(NUM_SRC)) rdata_mux = {29'b0, prio_q[araddr_q[4:2]]};
        end
        case (araddr_q[23:0])
            24'h20_0000: rdata_mux = {29'b0, th_m_q};
            24'h20_0004: rdata_mux = {29'b0, claim_m_re ? best_m : claim_m_q};
            24'h20_1000: rdata_mux = {29'b0, th_s_q};
            24'h20_1004: rdata_mux = {29'b0, claim_s_re ? best_s : claim_s_q};
            default: ;
        endcase
        if (araddr_q[23:12] == 12'h002) begin
            rdata_mux = araddr_q[7] ? {24'b0, ie_s_q} : {24'b0, ie_m_q};
        end
    end

    // ---------------- AXI-Lite plumbing ----------------
    logic awpend_q, wpend_q, arpend_q;
    assign reg_we = awpend_q && wpend_q;
    assign reg_re = arpend_q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            awpend_q <= 1'b0; wpend_q <= 1'b0; arpend_q <= 1'b0;
        end else begin
            if (awvalid_i && awready_o) begin
                awpend_q <= 1'b1; awaddr_q <= awaddr_i;
            end else if (reg_we) awpend_q <= 1'b0;

            if (wvalid_i && wready_o) wpend_q <= 1'b1;
            else if (reg_we)          wpend_q <= 1'b0;

            if (arvalid_i && arready_o) begin
                arpend_q <= 1'b1; araddr_q <= araddr_i;
            end else if (reg_re) arpend_q <= 1'b0;
        end
    end

    assign awready_o = ~awpend_q;
    assign wready_o  = ~wpend_q;
    assign arready_o = ~arpend_q;
    assign bvalid_o  = reg_we;
    assign bresp_o   = 2'b00;
    assign rvalid_o  = reg_re;
    assign rdata_o   = rdata_mux;
    assign rresp_o   = 2'b00;

endmodule
