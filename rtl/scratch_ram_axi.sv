// 16 KB scratch BRAM, AXI4-Lite slave (single-beat).
// Uncached scratch space for FreeRTOS data / debug peek-poke without DDR.
module scratch_ram_axi #(
    parameter int WORDS = 16384 // 64 KB
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic [31:0] awaddr_i, input logic awvalid_i, output logic awready_o,
    input  logic [31:0] wdata_i,  input logic wvalid_i,  output logic wready_o,
    input  logic [3:0]  wstrb_i,
    output logic [1:0]  bresp_o,  output logic bvalid_o, input logic bready_i,
    input  logic [31:0] araddr_i,
    input  logic        arvalid_i, output logic arready_o,
    output logic [31:0] rdata_o, output logic [1:0] rresp_o,
    output logic        rvalid_o, input logic rready_i
);

    logic [31:0] mem [WORDS];

    logic        aw_q, w_q;
    logic [31:0] awaddr_q, wdata_q;
    logic [3:0]  wstrb_q;

    assign awready_o = ~aw_q;
    assign wready_o  = ~w_q;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            aw_q <= 1'b0; awaddr_q <= '0;
            w_q  <= 1'b0; wdata_q <= '0; wstrb_q <= '0;
        end else begin
            if (awvalid_i && awready_o) begin
                aw_q <= 1'b1; awaddr_q <= awaddr_i;
            end
            if (wvalid_i && wready_o) begin
                w_q <= 1'b1; wdata_q <= wdata_i; wstrb_q <= wstrb_i;
            end
            if (aw_q && w_q) begin
                aw_q <= 1'b0;
                w_q  <= 1'b0;
                for (int b = 0; b < 4; b++) begin
                    if (wstrb_q[b])
                        mem[awaddr_q[$clog2(WORDS)+1:2]][8*b +: 8] <= wdata_q[8*b +: 8];
                end
            end
        end
    end

    assign bvalid_o = aw_q & w_q;
    assign bresp_o  = 2'b00;

    // read side: registered (synchronous) read so the array infers BRAM
    // instead of 16Kx32 distributed RAM, which exceeds the A7-35T.
    logic        ar_q;
    logic        rd_q, rd2_q;
    logic [31:0] araddr_q;
    logic [31:0] rdata_q;

    assign arready_o = ~ar_q & ~rd_q;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            ar_q     <= 1'b0;
            araddr_q <= '0;
        end else if (arvalid_i && arready_o) begin
            ar_q     <= 1'b1;
            araddr_q <= araddr_i;
        end else begin
            ar_q <= 1'b0;
        end

        rd_q  <= ar_q;
        rdata_q <= mem[araddr_q[$clog2(WORDS)+1:2]];

        if (rd_q)
            rd2_q <= 1'b1;
        else if (rvalid_o && rready_i)
            rd2_q <= 1'b0;
    end

    assign rdata_o  = rdata_q;
    assign rresp_o  = 2'b00;
    assign rvalid_o = rd2_q;

endmodule
