// AXI-Lite GPIO: 8 pins with output latch, output enable and input sync.
// Register map (byte addresses):
//   0x00 GPIO_OUT   (rw) output latch
//   0x04 GPIO_OE    (rw) output enable, 1 = drive the pin
//   0x08 GPIO_IN    (ro) synchronized pin input
module gpio_axi #(
    parameter int unsigned WIDTH = 8
) (
    input  logic        clk_i,
    input  logic        rst_ni,

    inout  wire [WIDTH-1:0] gpio_io,

    input  logic [31:0] awaddr_i,  input logic awvalid_i, output logic awready_o,
    input  logic [31:0] wdata_i,   input logic wvalid_i,  output logic wready_o,
    input  logic [3:0]  wstrb_i,
    output logic [1:0]  bresp_o,   output logic bvalid_o, input logic bready_i,
    input  logic [31:0] araddr_i,  input logic arvalid_i, output logic arready_o,
    output logic [31:0] rdata_o,   output logic [1:0] rresp_o,
    output logic        rvalid_o,  input logic rready_i
);

    logic [WIDTH-1:0] out_q, oe_q;
    logic [WIDTH-1:0] in_sync;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) in_sync <= '0;
        else         in_sync <= gpio_io;
    end

    // pad control
    for (genvar i = 0; i < WIDTH; i++) begin : g_pad
        assign gpio_io[i] = oe_q[i] ? out_q[i] : 1'bz;
    end

    // AXI-Lite write
    logic aw_q, w_q, b_q;
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            out_q  <= '0;
            oe_q   <= '0;
            aw_q   <= 1'b0;
            w_q    <= 1'b0;
            b_q    <= 1'b0;
        end else begin
            aw_q <= awvalid_i && aw_q == 1'b0 ? 1'b1 : (b_q && bready_i ? 1'b0 : aw_q);
            w_q  <= wvalid_i  && w_q  == 1'b0 ? 1'b1 : (b_q && bready_i ? 1'b0 : w_q);
            if (aw_q && w_q && !b_q) begin
                if (awaddr_i[7:0] == 8'h00) out_q <= wdata_i[WIDTH-1:0];
                if (awaddr_i[7:0] == 8'h04) oe_q  <= wdata_i[WIDTH-1:0];
                b_q <= 1'b1;
            end else if (b_q && bready_i) begin
                b_q <= 1'b0;
            end
        end
    end
    assign awready_o = ~aw_q;
    assign wready_o  = ~w_q;
    assign bvalid_o  = b_q;
    assign bresp_o   = 2'b00;

    // AXI-Lite read
    logic ar_q, r_q;
    logic [31:0] rdata_q;
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            ar_q    <= 1'b0;
            r_q     <= 1'b0;
            rdata_q <= '0;
        end else begin
            ar_q <= arvalid_i && ar_q == 1'b0 ? 1'b1 : (r_q && rready_i ? 1'b0 : ar_q);
            if (ar_q && !r_q) begin
                unique case (araddr_i[7:0])
                    8'h00: rdata_q <= {{(32-WIDTH){1'b0}}, out_q};
                    8'h04: rdata_q <= {{(32-WIDTH){1'b0}}, oe_q};
                    8'h08: rdata_q <= {{(32-WIDTH){1'b0}}, in_sync};
                    default: rdata_q <= 32'h0;
                endcase
                r_q <= 1'b1;
            end else if (r_q && rready_i) begin
                r_q <= 1'b0;
            end
        end
    end
    assign arready_o = ~ar_q;
    assign rvalid_o  = r_q;
    assign rdata_o   = rdata_q;
    assign rresp_o   = 2'b00;

endmodule
