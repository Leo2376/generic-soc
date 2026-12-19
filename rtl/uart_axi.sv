// 16550-compatible UART on AXI4-Lite (32-bit bus, byte registers).
//
// Register map (standard 8250 offsets, divisor latch behind LCR[7]):
//   0x00 RBR (read) / THR (write) / DLL (write when LCR[7])
//   0x01 IER (rw)  / DLM (write when LCR[7])
//   0x02 IIR (read, no FIFO: 0x01 when no int) / FCR (write, ignored)
//   0x03 LCR (rw)
//   0x04 MCR (rw, stored, no effect)
//   0x05 LSR (read): DR (bit0), THRE (bit5), TEMT (bit6)
//   0x06 MSR (read, 0)
//   0x07 SCR (rw)
//
// Baud: bit period = 16 x divisor clock ticks (8250 convention). Reset
// divisor = CLK_HZ / 16 / BAUD so the ROM works without programming it.
// Set DT clock-frequency = 16 x CLK_HZ for the in-tree 8250 driver.
// IRQ (level) while rx data is pending and IER[0] is set.
module uart_axi #(
    parameter int CLK_HZ = 50_000_000,
    parameter int BAUD   = 115_200
) (
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic        rx_i,
    output logic        tx_o,
    output logic        irq_o,
    // AXI4-Lite slave (32-bit)
    input  logic [31:0] awaddr_i, input  logic awvalid_i, output logic awready_o,
    input  logic [31:0] wdata_i,  input  logic wvalid_i,  output logic wready_o,
    input  logic [3:0]  wstrb_i,
    output logic [1:0]  bresp_o,  output logic bvalid_o,  input  logic bready_i,
    input  logic [31:0] araddr_i,
    input  logic        arvalid_i, output logic arready_o,
    output logic [31:0] rdata_o,  output logic [1:0] rresp_o,
    output logic        rvalid_o, input  logic rready_i
);
    localparam int DIV_RESET = CLK_HZ / 16 / BAUD;

    // ------------------------------------------------------------------
    // write path
    // ------------------------------------------------------------------
    logic awpend_q, wpend_q, arpend_q;
    logic [31:0] awaddr_q, araddr_q, wdata_q;
    logic [3:0]  wstrb_q;
    logic        wr_pulse, rd_pulse;
    assign wr_pulse = awpend_q && wpend_q;
    assign rd_pulse = arpend_q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            awpend_q <= 1'b0; wpend_q <= 1'b0; arpend_q <= 1'b0;
        end else begin
            if (awvalid_i && awready_o) begin
                awpend_q <= 1'b1; awaddr_q <= awaddr_i;
            end else if (wr_pulse) awpend_q <= 1'b0;
            if (wvalid_i && wready_o) begin
                wpend_q <= 1'b1; wdata_q <= wdata_i; wstrb_q <= wstrb_i;
            end else if (wr_pulse) wpend_q <= 1'b0;
            if (arvalid_i && arready_o) begin
                arpend_q <= 1'b1; araddr_q <= araddr_i;
            end else if (rd_pulse) arpend_q <= 1'b0;
        end
    end
    assign awready_o = ~awpend_q;
    assign wready_o  = ~wpend_q;
    assign arready_o = ~arpend_q;
    assign bvalid_o  = wr_pulse;
    assign bresp_o   = 2'b00;

    // ------------------------------------------------------------------
    // registers
    // ------------------------------------------------------------------
    logic [7:0]  ier_q, lcr_q, mcr_q, scr_q, dll_q, dlm_q;
    logic [7:0]  rx_data_q;
    logic        rx_valid_q;

    wire dlab = lcr_q[7];

    // ------------------------------------------------------------------
    // TX engine (fixed baud from divisor)
    // ------------------------------------------------------------------
    typedef enum logic [1:0] {TX_IDLE, TX_BITS, TX_STOP} tx_state_t;
    tx_state_t tx_state;
    logic [7:0] tx_shift;
    logic [3:0] tx_bit_idx;
    logic [11:0] tx_baud_cnt;
    logic [11:0] divisor_q;
    wire [11:0] BIT_CYCLES_W = 12'(16 * divisor_q);

    logic tx_load;
    assign tx_load = wr_pulse && (awaddr_q[2:0] == 3'b000) && !dlab && wstrb_q[0];

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            tx_state     <= TX_IDLE;
            tx_shift     <= '0;
            tx_bit_idx   <= '0;
            tx_baud_cnt  <= '0;
            tx_o         <= 1'b1;
        end else begin
            case (tx_state)
                TX_IDLE: begin
                    tx_o <= 1'b1;
                    if (tx_load) begin
                        tx_shift    <= wdata_q[7:0];
                        tx_state    <= TX_BITS;
                        tx_bit_idx  <= 4'd0;
                        tx_baud_cnt <= '0;
                        tx_o        <= 1'b0; // start bit
                    end
                end
                TX_BITS: begin
                    if (tx_baud_cnt == BIT_CYCLES_W - 1) begin
                        tx_baud_cnt <= '0;
                        if (tx_bit_idx == 4'd7) begin
                            /* 8th (MSB) data bit leaves the shift register */
                            tx_o        <= tx_shift[0];
                            tx_shift    <= {1'b0, tx_shift[7:1]};
                            tx_bit_idx  <= 4'd8;
                        end else if (tx_bit_idx == 4'd8) begin
                            tx_o        <= 1'b1; /* stop bit */
                            tx_state    <= TX_STOP;
                        end else begin
                            tx_bit_idx <= tx_bit_idx + 4'd1;
                            tx_o       <= tx_shift[0];
                            tx_shift   <= {1'b0, tx_shift[7:1]};
                        end
                    end else begin
                        tx_baud_cnt <= tx_baud_cnt + 1'b1;
                    end
                end
                TX_STOP: begin
                    if (tx_baud_cnt == BIT_CYCLES_W - 1) begin
                        tx_baud_cnt <= '0;
                        tx_o        <= 1'b1;
                        tx_state    <= TX_IDLE;
                    end else begin
                        tx_baud_cnt <= tx_baud_cnt + 1'b1;
                        tx_o        <= 1'b1;
                    end
                end
                default: tx_state <= TX_IDLE;
            endcase
        end
    end

    // THRE: transmitter idle and nothing loaded; TEMT same (no FIFO)
    wire thre = (tx_state == TX_IDLE);

    // ------------------------------------------------------------------
    // RX engine
    // ------------------------------------------------------------------
    typedef enum logic [2:0] {RX_IDLE, RX_START, RX_BITS, RX_STOP} rx_state_t;
    rx_state_t rx_state;
    logic [3:0] rx_bit_idx;
    logic [11:0] rx_baud_cnt;
    logic rx_sync_q1, rx_sync_q2;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rx_sync_q1 <= 1'b1; rx_sync_q2 <= 1'b1;
            rx_state   <= RX_IDLE;
            rx_bit_idx <= '0;
            rx_baud_cnt<= '0;
            rx_data_q  <= '0;
            rx_valid_q <= 1'b0;
        end else begin
            rx_sync_q1 <= rx_i;
            rx_sync_q2 <= rx_sync_q1;
            case (rx_state)
                RX_IDLE: begin
                    rx_baud_cnt <= '0;
                    if (!rx_sync_q2) begin // falling edge -> start bit
                        rx_state    <= RX_START;
                        rx_baud_cnt <= (BIT_CYCLES_W / 2) - 1;
                    end
                end
                RX_START: begin
                    if (rx_baud_cnt == BIT_CYCLES_W - 1) begin
                        rx_baud_cnt <= '0;
                        if (rx_sync_q2) rx_state <= RX_IDLE; // glitch
                        else            rx_state <= RX_BITS;
                    end else rx_baud_cnt <= rx_baud_cnt + 1'b1;
                end
                RX_BITS: begin
                    if (rx_baud_cnt == BIT_CYCLES_W - 1) begin
                        rx_baud_cnt <= '0;
                        rx_data_q   <= {rx_sync_q2, rx_data_q[7:1]};
                        if (rx_bit_idx == 4'd7) rx_state <= RX_STOP;
                        else rx_bit_idx <= rx_bit_idx + 4'd1;
                    end else rx_baud_cnt <= rx_baud_cnt + 1'b1;
                end
                RX_STOP: begin
                    if (rx_baud_cnt == BIT_CYCLES_W - 1) begin
                        rx_baud_cnt <= '0;
                        rx_state    <= RX_IDLE;
                        if (rx_sync_q2) rx_valid_q <= 1'b1; // stop ok
                    end else rx_baud_cnt <= rx_baud_cnt + 1'b1;
                end
                default: rx_state <= RX_IDLE;
            endcase
        end
    end

    // register writes
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            ier_q <= 8'h0; lcr_q <= 8'h0; mcr_q <= 8'h0; scr_q <= 8'h0;
            dll_q <= 8'(DIV_RESET & 8'hFF);
            dlm_q <= 8'((DIV_RESET >> 8) & 8'hFF);
            divisor_q <= 12'(DIV_RESET);
        end else if (wr_pulse) begin
            case (awaddr_q[2:0])
                3'b000: if (dlab && wstrb_q[0]) begin
                    dll_q     <= wdata_q[7:0];
                    divisor_q <= {wdata_q[3:0], divisor_q[7:0]};
                end
                3'b001: if (dlab && wstrb_q[0]) begin
                    dlm_q     <= wdata_q[7:0];
                    divisor_q <= {divisor_q[11:4], wdata_q[3:0]};
                end else if (wstrb_q[0]) ier_q <= wdata_q[7:0];
                3'b011: if (wstrb_q[0]) lcr_q <= wdata_q[7:0];
                3'b100: if (wstrb_q[0]) mcr_q <= wdata_q[7:0];
                3'b111: if (wstrb_q[0]) scr_q <= wdata_q[7:0];
                default: ;
            endcase
        end
    end

    // RBR read clears the rx pending flag
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) rx_valid_q <= 1'b0;
        else if (rd_pulse && (araddr_q[2:0] == 3'b000) && !lcr_q[7]) rx_valid_q <= 1'b0;
    end

    // ------------------------------------------------------------------
    // read data: all registers are 8-bit-wide; replicate the byte across
    // all four lanes so the 64->32 downszier finds it in the lane selected
    // by (addr mod 4) for byte/halfword/word loads.
    logic [7:0] rbyte;
    always_comb begin
        rbyte = 8'h0;
        if (rd_pulse) begin
            case (araddr_q[2:0])
                3'b000: rbyte = dlab ? dll_q : rx_data_q;
                3'b001: rbyte = dlab ? dlm_q : ier_q;
                3'b010: rbyte = 8'h01; // IIR: no pending interrupt
                3'b011: rbyte = lcr_q;
                3'b100: rbyte = mcr_q;
                3'b101: rbyte = {1'b0, thre, thre, 4'b0, rx_valid_q}; // LSR: TEMT(bit6)=THRE, THRE(bit5), DR(bit0); Linux earlycon waits BOTH_EMPTY (0x60)
                3'b110: rbyte = 8'h0;  // MSR
                3'b111: rbyte = scr_q;
                default: rbyte = 8'h0;
            endcase
        end
    end
    assign rdata_o = {rbyte, rbyte, rbyte, rbyte};
    assign rvalid_o = rd_pulse;
    assign rresp_o  = 2'b00;

    assign irq_o = rx_valid_q & ier_q[0];

endmodule
