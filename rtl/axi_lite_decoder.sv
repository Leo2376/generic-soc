// AXI4-Lite address decoder for the serial-test peripheral region (base 0x6000_0000).
// Windows of 0x0001_0000 selected by addr[23:16]:
//   0x00 ROM (read-only AXI-Lite port)   0x01 UART
//   0x02 CLINT                           0x03 serial_link #1 APB regs
//   0x04 serial_link #2 APB regs         0x05 scratch BRAM
//   anything else -> DECERR response (internal dead slave, index 5)
module axi_lite_decoder (
    input  logic        clk_i,
    input  logic        rst_ni,
    // upstream (CPU peripheral AXI, treated as AXI-Lite)
    input  logic        awvalid_i, output logic awready_o,
    input  logic [31:0] awaddr_i,
    input  logic [31:0] wdata_i,  input logic wvalid_i,  output logic wready_o,
    input  logic [3:0]  wstrb_i,
    output logic [1:0]  bresp_o,  output logic bvalid_o, input logic bready_i,
    input  logic        arvalid_i, output logic arready_o,
    input  logic [31:0] araddr_i,
    output logic [31:0] rdata_o, output logic [1:0] rresp_o,
    output logic        rvalid_o, input logic rready_i,
    // 6 downstream AXI-Lite slaves (index 5 = internal DECERR)
    output logic [11:0] sel_o,                       // one-hot slave select (info)
    output logic [11:0][31:0] awaddr_o, output logic [11:0] awvalid_o, input logic [11:0] awready_i,
    output logic [11:0][31:0] wdata_o,  output logic [11:0] wvalid_o,  input logic [11:0] wready_i,
    output logic [11:0][3:0]  wstrb_o,
    input  logic [11:0]      bvalid_i,  output logic [11:0] bready_o,  input logic [11:0][1:0] bresp_i,
    output logic [11:0][31:0] araddr_o, output logic [11:0] arvalid_o, input logic [11:0] arready_i,
    input  logic [11:0][31:0] rdata_i,  input  logic [11:0] rvalid_i,  output logic [11:0] rready_o,
    input  logic [11:0][1:0]  rresp_i
);

    localparam int unsigned NUM_SLAVES = 12;
    localparam int unsigned ERR_SLAVE  = 11;

    // generic-soc map (see generic_soc_pkg):
    //   0x0010_0000 boot ROM   0x0200_0000 CLINT
    //   0x1000_0000 UART       0x1002_0000 GPIO
    //   0x6003_xxxx slink1     0x6004_xxxx slink2
    function automatic int unsigned slave_sel(logic [31:0] addr);
        if (addr[31:16] == 16'h6003) return 4; // slink1 regs
        if (addr[31:16] == 16'h6004) return 5; // slink2 regs
        if (addr[31:20] == 12'h100) begin
            // 1 MB bucket shared by UART/QSPI/GPIO/ETH: decode 64 KB windows
            case (addr[19:16])
                4'h0:    return 2; // UART     0x1000_0000
                4'h1:    return 6; // QSPI     0x1001_0000
                4'h2:    return 3; // GPIO     0x1002_0000
                4'h3:    return 10; // SD GPIO  0x1003_0000
                4'h4:    return 7; // Ethernet 0x1004_0000
                default: return ERR_SLAVE;
            endcase
        end
        unique case (addr[31:20])
            12'h000: return 0; // boot ROM at 0x0001_0000 (whole 0x000x_xxxx bucket)
            12'h001: return 0; // boot ROM continuation (0x0010_0000 bucket)
            12'h020: return 1; // CLINT
            // PLIC is 4 MB (0x0C00_0000..0x0C3F_FFFF): contexts live at
            // 0x0C20_0000+ (threshold/claim per hart, 0x1000 stride), which
            // spills past addr[31:20]==0x0C0.  Map the whole 4 MB window.
            12'h0C0, 12'h0C1, 12'h0C2, 12'h0C3: return 8; // PLIC
            12'h200: return 9; // OC SRAM scratch (0x2000_0000)
            default: return ERR_SLAVE;
        endcase
    endfunction

    logic [3:0] aw_sel, ar_sel;
    assign aw_sel = slave_sel(awaddr_i);
    assign ar_sel = slave_sel(araddr_i);

    // -------------------------------------------------------------
    // write routing
    // -------------------------------------------------------------
    typedef enum logic [1:0] {W_IDLE, W_RESP} w_state_t;
    w_state_t w_state_q;

    logic [31:0] awaddr_q, wdata_q;
    logic [3:0]  wstrb_q;
    logic [3:0]  wsel_q;
    logic [3:0]  awsel_q;
    logic        slave_wr_start;

    logic aw_q, w_q;
    assign awready_o = (w_state_q == W_IDLE) && ~aw_q;
    assign wready_o  = (w_state_q == W_IDLE) && ~w_q;

    logic aw_hs, w_hs;
    assign aw_hs = awvalid_i && awready_o;
    assign w_hs  = wvalid_i  && wready_o;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            aw_q <= 1'b0; w_q <= 1'b0;
            awaddr_q <= '0; wdata_q <= '0; wstrb_q <= '0;
        end else begin
            if (aw_hs) begin aw_q <= 1'b1; awaddr_q <= awaddr_i; end
            if (w_hs)  begin w_q  <= 1'b1; wdata_q  <= wdata_i;  wstrb_q <= wstrb_i; end
            if (slave_wr_start) begin
                aw_q <= 1'b0;
                w_q  <= 1'b0;
            end
        end
    end

    always_comb begin
        for (int i = 0; i < NUM_SLAVES; i++) begin
            awvalid_o[i] = (w_state_q == W_IDLE) && aw_q && (awsel_q == i[3:0]);
            awaddr_o[i]  = awaddr_q;
            wvalid_o[i]  = (w_state_q == W_IDLE) && w_q && (awsel_q == i[3:0]);
            wdata_o[i]   = wdata_q;
            wstrb_o[i]   = wstrb_q;
            bready_o[i]  = (w_state_q == W_RESP) && bready_i && (wsel_q == i[3:0]);
        end
    end

    assign slave_wr_start = (w_state_q == W_IDLE) && aw_q && w_q && awready_i[awsel_q] && wready_i[awsel_q];

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            w_state_q <= W_IDLE;
            wsel_q    <= '0;
            awsel_q   <= '0;
        end else begin
            unique case (w_state_q)
                W_IDLE: begin
                    if (aw_hs) awsel_q <= slave_sel(awaddr_i);
                    if (slave_wr_start) begin
                        w_state_q <= W_RESP;
                        wsel_q    <= awsel_q;
                    end
                end
                W_RESP: if (bready_i && bvalid_i[wsel_q]) w_state_q <= W_IDLE;
                default: w_state_q <= W_IDLE;
            endcase
        end
    end

    always_comb begin
        bvalid_o = 1'b0;
        bresp_o  = 2'b00;
        if (w_state_q == W_RESP) begin
            bvalid_o = bvalid_i[wsel_q];
            bresp_o  = bresp_i[wsel_q];
        end
    end

    // -------------------------------------------------------------
    // read routing
    // -------------------------------------------------------------
    typedef enum logic [1:0] {R_IDLE, R_READ} r_state_t;
    r_state_t r_state_q;
    logic [3:0] rsel_q;

    assign arready_o = (r_state_q == R_IDLE);

    always_comb begin
        for (int i = 0; i < NUM_SLAVES; i++) begin
            arvalid_o[i] = (r_state_q == R_IDLE) && arvalid_i && (ar_sel == i[3:0]);
            araddr_o[i]  = araddr_i;
            rready_o[i]  = (r_state_q == R_READ) && rready_i && (rsel_q == i[3:0]);
        end
    end

    logic slave_rd_hs;
    assign slave_rd_hs = (r_state_q == R_IDLE) && arvalid_i && arready_i[ar_sel];

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            r_state_q <= R_IDLE;
            rsel_q    <= '0;
        end else begin
            unique case (r_state_q)
                R_IDLE: if (slave_rd_hs) begin
                    r_state_q <= R_READ;
                    rsel_q    <= ar_sel;
                end
                R_READ: if (rready_i && rvalid_i[rsel_q]) r_state_q <= R_IDLE;
                default: r_state_q <= R_IDLE;
            endcase
        end
    end

    always_comb begin
        rvalid_o = 1'b0;
        rdata_o  = 32'h0;
        rresp_o  = 2'b00;
        if (r_state_q == R_READ) begin
            rvalid_o = rvalid_i[rsel_q];
            rdata_o  = rdata_i[rsel_q];
            rresp_o  = rresp_i[rsel_q];
        end
    end

    assign sel_o = 1'b1 << ((w_state_q != W_IDLE) ? wsel_q : rsel_q); // informational

endmodule
