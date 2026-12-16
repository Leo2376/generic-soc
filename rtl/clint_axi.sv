// Minimal CLINT: 64-bit mtime, per-hart mtimecmp, msip. AXI4-Lite slave.
// Map: 0x00 mtime lo, 0x04 mtime hi, 0x08 mtimecmp lo, 0x0C mtimecmp hi,
//      0x10 msip
// Machine timer interrupt asserted while (mtime >= mtimecmp) && (mtimecmp != 0).
module clint_axi #(
    parameter int CLK_HZ = 50_000_000
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    output logic        mtip_o,     // machine timer interrupt pending
    output logic        msip_o,     // machine software interrupt pending
    output logic [63:0] mtime_o,    // to CPU core
    input  logic [31:0] awaddr_i, input logic awvalid_i, output logic awready_o,
    input  logic [31:0] wdata_i,  input logic wvalid_i,  output logic wready_o,
    input  logic [3:0]  wstrb_i,
    output logic [1:0]  bresp_o,  output logic bvalid_o, input logic bready_i,
    input  logic [31:0] araddr_i,
    input  logic        arvalid_i, output logic arready_o,
    output logic [31:0] rdata_o, output logic [1:0] rresp_o,
    output logic        rvalid_o, input logic rready_i
);

    logic [63:0] mtime_q;
    logic [63:0] mtimecmp_q;
    logic        msip_q;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) mtime_q <= '0;
        else         mtime_q <= mtime_q + 64'd1;
    end
    assign mtime_o = mtime_q;

    assign mtip_o = (mtimecmp_q != '0) && (mtime_q >= mtimecmp_q);
    assign msip_o = msip_q;

    // ---- write channel ----
    logic        aw_q, w_q;
    logic [31:0] awaddr_q;
    logic [31:0] wdata_q;
    logic [3:0]  wstrb_q;
    logic        wr_pulse;

    assign awready_o = ~aw_q;
    assign wready_o  = ~w_q;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            aw_q <= 1'b0; awaddr_q <= '0;
            w_q  <= 1'b0; wdata_q <= '0; wstrb_q <= '0;
            wr_pulse <= 1'b0;
        end else begin
            wr_pulse <= 1'b0;
            if (awvalid_i && awready_o) begin
                aw_q <= 1'b1; awaddr_q <= awaddr_i;
            end
            if (wvalid_i && wready_o) begin
                w_q <= 1'b1; wdata_q <= wdata_i; wstrb_q <= wstrb_i;
            end
            if (aw_q && w_q) begin
                aw_q <= 1'b0; w_q <= 1'b0;
                wr_pulse <= 1'b1;
                unique case (awaddr_q[7:0])
                    8'h08: mtimecmp_q[31:0]  <= wdata_q;
                    8'h0C: mtimecmp_q[63:32] <= wdata_q;
                    8'h10: msip_q <= wdata_q[0];
                    default: ;
                endcase
            end
        end
    end

    assign bvalid_o = wr_pulse;
    assign bresp_o  = 2'b00;

    // ---- read channel ----
    logic        ar_q;
    logic [31:0] araddr_q;
    logic        rd_pulse;

    assign arready_o = ~ar_q;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            ar_q <= 1'b0; araddr_q <= '0; rd_pulse <= 1'b0;
        end else begin
            rd_pulse <= 1'b0;
            if (arvalid_i && arready_o) begin
                ar_q <= 1'b1; araddr_q <= araddr_i;
            end
            if (ar_q) begin
                ar_q <= 1'b0; rd_pulse <= 1'b1;
            end
        end
    end

    always_comb begin
        unique case (araddr_q[7:0])
            8'h00: rdata_o = mtime_q[31:0];
            8'h04: rdata_o = mtime_q[63:32];
            8'h08: rdata_o = mtimecmp_q[31:0];
            8'h0C: rdata_o = mtimecmp_q[63:32];
            8'h10: rdata_o = {31'h0, msip_q};
            default: rdata_o = 32'h0;
        endcase
    end

    assign rvalid_o = rd_pulse;
    assign rresp_o = 2'b00;

endmodule
