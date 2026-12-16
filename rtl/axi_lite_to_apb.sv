// Minimal AXI4-Lite master to APB4 slave bridge (same clock domain).
// Used to reach the serial_link APB config registers from the CPU peripheral bus.
module axi_lite_to_apb #(
    parameter int ADDR_WIDTH = 32
) (
    input  logic clk_i,
    input  logic rst_ni,
    // AXI4-Lite master (from CPU peripheral decoder)
    input  logic [31:0] awaddr_i, input logic awvalid_i, output logic awready_o,
    input  logic [31:0] wdata_i,  input logic wvalid_i,  output logic wready_o,
    input  logic [3:0]  wstrb_i,
    output logic [1:0]  bresp_o,  output logic bvalid_o, input logic bready_i,
    input  logic [31:0] araddr_i,
    input  logic        arvalid_i, output logic arready_o,
    output logic [31:0] rdata_o, output logic [1:0] rresp_o,
    output logic        rvalid_o, input logic rready_i,
    // APB4 slave
    output logic [ADDR_WIDTH-1:0] paddr_o,
    output logic                  psel_o,
    output logic                  penable_o,
    output logic                  pwrite_o,
    output logic [31:0]           pwdata_o,
    output logic [3:0]            pstrb_o,
    input  logic [31:0]           prdata_i,
    input  logic                  pready_i,
    input  logic                  pslverr_i
);

    typedef enum logic [1:0] {S_IDLE, S_SETUP, S_ACCESS, S_RESP} state_t;
    state_t state_q, state_d;
    logic   is_write_q;
    logic [ADDR_WIDTH-1:0] addr_q;

    // write collection
    logic aw_q, w_q;
    logic [31:0] awaddr_q, wdata_q;
    logic [3:0] wstrb_q;
    logic wr_start;
    assign awready_o = ~aw_q;
    assign wready_o  = ~w_q;
    assign wr_start  = aw_q & w_q;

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
            if (wr_start && state_q == S_IDLE) begin
                aw_q <= 1'b0;
                w_q  <= 1'b0;
            end
        end
    end

    // read collection
    logic ar_q;
    logic [31:0] araddr_q;
    logic rd_start;
    assign arready_o = ~ar_q;
    assign rd_start  = ar_q;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) ar_q <= 1'b0;
        else if (arvalid_i && arready_o) ar_q <= 1'b1;
        else if (rd_start && state_q == S_IDLE) ar_q <= 1'b0;
    end

    // FSM
    always_comb begin
        state_d = state_q;
        unique case (state_q)
            S_IDLE:   if (wr_start || rd_start) state_d = S_SETUP;
            S_SETUP:  state_d = S_ACCESS;
            S_ACCESS: if (pready_i) state_d = S_RESP;
            S_RESP:   state_d = S_IDLE;
            default:  state_d = S_IDLE;
        endcase
    end

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            state_q    <= S_IDLE;
            is_write_q <= 1'b0;
            addr_q     <= '0;
        end else begin
            state_q <= state_d;
            unique case (state_q)
                S_IDLE: begin
                    if (wr_start) begin
                        is_write_q <= 1'b1;
                        addr_q     <= awaddr_q;
                    end else if (rd_start) begin
                        is_write_q <= 1'b0;
                        addr_q     <= araddr_q;
                    end
                end
                default: ;
            endcase
        end
    end

    // capture wdata at wr_start issue time (when leaving S_IDLE)
    logic [31:0] wdata_c;
    logic [3:0]  wstrb_c;
    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            wdata_c <= '0; wstrb_c <= '0;
        end else if (wr_start && state_q == S_IDLE) begin
            wdata_c <= wdata_q;
            wstrb_c <= wstrb_q;
        end
    end

    assign psel_o    = (state_q == S_SETUP) || (state_q == S_ACCESS);
    assign penable_o = (state_q == S_ACCESS);
    assign pwrite_o  = is_write_q;
    assign paddr_o   = addr_q;
    assign pwdata_o  = wdata_c;
    assign pstrb_o   = wstrb_c;

    // response
    logic bvalid_q, rvalid_q;
    logic [1:0] resp_err;
    assign resp_err = {1'b0, pslverr_i};

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            bvalid_q <= 1'b0;
            rvalid_q <= 1'b0;
        end else begin
            if (state_q == S_ACCESS && pready_i) begin
                bvalid_q <= is_write_q;
                rvalid_q <= ~is_write_q;
            end else begin
                if (bvalid_q && bready_i) bvalid_q <= 1'b0;
                if (rvalid_q && rready_i) rvalid_q <= 1'b0;
            end
        end
    end

    assign bvalid_o = bvalid_q;
    assign rvalid_o = rvalid_q;
    assign bresp_o  = resp_err;
    assign rresp_o  = resp_err;
    assign rdata_o  = prdata_i;

endmodule
