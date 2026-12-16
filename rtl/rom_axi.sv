// AXI-Lite boot ROM, read-only, 16 KB, image loaded with $readmemh.
// The hex file path can be overridden with ROM_HEX_FILE (Vivado build.tcl
// sets an absolute path because $readmemh resolves relative to the run dir).
module rom_axi #(
    parameter int unsigned WORDS    = 16384,  // 32-bit words = 64 KB
    parameter              MEM_FILE = "rom.hex"
) (
    input  logic        clk_i,
    input  logic        rst_ni,

    input  logic [31:0] araddr_i,  input logic arvalid_i, output logic arready_o,
    output logic [31:0] rdata_o,   output logic [1:0] rresp_o,
    output logic        rvalid_o,  input logic rready_i,
    // AXI-Lite write: silently accepted (DECERR-free) so early code probing
    // the ROM region does not hang
    input  logic [31:0] awaddr_i,  input logic awvalid_i, output logic awready_o,
    input  logic [31:0] wdata_i,   input logic wvalid_i,  output logic wready_o,
    input  logic [3:0]  wstrb_i,
    output logic [1:0]  bresp_o,   output logic bvalid_o, input logic bready_i
);

`ifndef ROM_HEX_FILE
`define ROM_HEX_FILE "rom.hex"
`endif

    logic [31:0] rom [WORDS];

    initial begin
        $readmemh(`ROM_HEX_FILE, rom);
    end

    // read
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
                rdata_q <= rom[araddr_i[31:2] % WORDS];
                r_q     <= 1'b1;
            end else if (r_q && rready_i) begin
                r_q <= 1'b0;
            end
        end
    end
    assign arready_o = ~ar_q;
    assign rvalid_o  = r_q;
    assign rdata_o   = rdata_q;
    assign rresp_o   = 2'b00;

    // write: swallow, respond ok
    logic aw_q, w_q, b_q;
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            aw_q <= 1'b0; w_q <= 1'b0; b_q <= 1'b0;
        end else begin
            aw_q <= awvalid_i && aw_q == 1'b0 ? 1'b1 : (b_q && bready_i ? 1'b0 : aw_q);
            w_q  <= wvalid_i  && w_q  == 1'b0 ? 1'b1 : (b_q && bready_i ? 1'b0 : w_q);
            if (aw_q && w_q && !b_q) b_q <= 1'b1;
            else if (b_q && bready_i) b_q <= 1'b0;
        end
    end
    assign awready_o = ~aw_q;
    assign wready_o  = ~w_q;
    assign bvalid_o  = b_q;
    assign bresp_o   = 2'b00;

endmodule
