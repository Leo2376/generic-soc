// Simple UART 8N1 with AXI4-Lite slave interface.
// Register map (byte addresses):
//   0x00 write: THR (transmit)   read: RBR (receive, clears rx irq)
//   0x08 read:  LSR (bit0 = rx data ready, bit5 = THR empty)
// Everything else reads 0. IRQ asserted while rx data is pending.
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
    input  logic [31:0] awaddr_i, input logic awvalid_i, output logic awready_o,
    input  logic [31:0] wdata_i,  input logic wvalid_i,  output logic wready_o,
    input  logic [3:0]  wstrb_i,
    output logic [1:0]  bresp_o,  output logic bvalid_o, input logic bready_i,
    input  logic [31:0] araddr_i,
    input  logic        arvalid_i, output logic arready_o,
    output logic [31:0] rdata_o, output logic [1:0] rresp_o,
    output logic        rvalid_o, input logic rready_i
);

    localparam int BIT_CYCLES = CLK_HZ / BAUD;
    // Wide enough for the RX initial half-bit offset (3*BIT_CYCLES/2 - 2),
    // which does NOT fit in $clog2(BIT_CYCLES) bits: 9-bit truncation turned
    // the 1.5-bit-time load into 0.3 bit, shifting every sample one bit early
    // and making the stop-bit check fail (RX silently dead).
    localparam int N = $clog2(3 * BIT_CYCLES / 2);

    // =================================================================
    // write channel: collect AW + W, produce single-cycle wr_pulse
    // =================================================================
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
                aw_q     <= 1'b1;
                awaddr_q <= awaddr_i;
            end
            if (wvalid_i && wready_o) begin
                w_q     <= 1'b1;
                wdata_q <= wdata_i;
                wstrb_q <= wstrb_i;
            end
            if (aw_q && w_q) begin
                aw_q     <= 1'b0;
                w_q      <= 1'b0;
                wr_pulse <= 1'b1;
            end
        end
    end

    assign bvalid_o = wr_pulse;
    assign bresp_o  = 2'b00;

    // =================================================================
    // read channel: collect AR, produce single-cycle rd_pulse
    // =================================================================
    logic        ar_q;
    logic [31:0] araddr_q;
    logic        rd_pulse;

    assign arready_o = ~ar_q;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            ar_q     <= 1'b0;
            araddr_q <= '0;
            rd_pulse <= 1'b0;
        end else begin
            rd_pulse <= 1'b0;
            if (arvalid_i && arready_o) begin
                ar_q     <= 1'b1;
                araddr_q <= araddr_i;
            end
            if (ar_q) begin
                ar_q     <= 1'b0;
                rd_pulse <= 1'b1;
            end
        end
    end

    assign rvalid_o = rd_pulse;
    assign rresp_o = 2'b00;

    // =================================================================
    // RX: 16x oversample, FSM with bit-aligned counter
    // =================================================================
    logic [7:0] rx_data_q;
    logic       rx_valid_q; // rx byte pending

    logic rx_ff_q, rx_ff_qq, rx_sync, rx_prev_q;
    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            rx_ff_q  <= 1'b1;
            rx_ff_qq <= 1'b1;
            rx_prev_q <= 1'b1;
        end else begin
            rx_ff_q   <= rx_i;
            rx_ff_qq  <= rx_ff_q;
            rx_prev_q <= rx_ff_qq;
        end
    end
    assign rx_sync = rx_ff_qq;

    typedef enum logic [1:0] {RX_IDLE, RX_DATA, RX_STOP} rx_state_t;
    rx_state_t rx_state;
    logic [N-1:0] rx_baud_cnt;
    logic [2:0]   rx_bit_cnt;
    logic [7:0]   rx_shift;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            rx_state    <= RX_IDLE;
            rx_baud_cnt <= '0;
            rx_bit_cnt  <= '0;
            rx_shift    <= '0;
            rx_data_q   <= '0;
            rx_valid_q  <= 1'b0;
        end else begin
            // rx flag: set on valid stop bit, cleared by RBR read (single driver)
            if (rd_pulse && (araddr_q[7:0] == 8'h00))
                rx_valid_q <= 1'b0;
            else if (rx_state == RX_STOP && &rx_baud_cnt && rx_sync)
                rx_valid_q <= 1'b1;
            unique case (rx_state)
                RX_IDLE: begin
                    if (rx_prev_q && !rx_sync) begin // falling edge: start bit
                        rx_state    <= RX_DATA;
                        // first data bit sample at 1.5 bit periods after the edge
                        rx_baud_cnt <= N'(3*BIT_CYCLES/2 - 2);
                        rx_bit_cnt  <= '0;
                    end
                end
                RX_DATA: begin
                    if (&rx_baud_cnt) begin
                        rx_baud_cnt <= N'(BIT_CYCLES - 1);
                        rx_shift    <= {rx_sync, rx_shift[7:1]};
                        if (rx_bit_cnt == 3'd7) begin
                            rx_state <= RX_STOP;
                        end else begin
                            rx_bit_cnt <= rx_bit_cnt + 1'b1;
                        end
                    end else begin
                        rx_baud_cnt <= rx_baud_cnt - 1'b1;
                    end
                end
                RX_STOP: begin
                    if (&rx_baud_cnt) begin
                        if (rx_sync) rx_data_q <= rx_shift; // valid stop bit
                        rx_state <= RX_IDLE;
                    end else begin
                        rx_baud_cnt <= rx_baud_cnt - 1'b1;
                    end
                end
                default: rx_state <= RX_IDLE;
            endcase
        end
    end

    // =================================================================
    // TX: FSM start / 8 data / stop
    // =================================================================
    logic [7:0]   tx_data_q;
    logic [3:0]   tx_bit_cnt;
    logic [N-1:0] tx_baud_cnt;
    typedef enum logic [1:0] {TX_IDLE, TX_START, TX_DATA, TX_STOP} tx_state_t;
    tx_state_t tx_state;

    always_ff @(posedge clk_i) begin
        if (!rst_ni) begin
            tx_state    <= TX_IDLE;
            tx_data_q   <= '0;
            tx_bit_cnt  <= '0;
            tx_baud_cnt <= '0;
            tx_o        <= 1'b1;
        end else begin
            unique case (tx_state)
                TX_IDLE: begin
                    tx_o <= 1'b1;
                    if (wr_pulse && (awaddr_q[7:0] == 8'h00) && wstrb_q[0]) begin
                        tx_data_q   <= wdata_q[7:0];
                        tx_state    <= TX_START;
                        tx_baud_cnt <= N'(BIT_CYCLES - 1);
                        tx_o        <= 1'b0; // start bit
                    end
                end
                TX_START: begin
                    if (&tx_baud_cnt) begin
                        tx_state    <= TX_DATA;
                        tx_baud_cnt <= N'(BIT_CYCLES - 1);
                        tx_bit_cnt  <= '0;
                        tx_o        <= tx_data_q[0];
                    end else begin
                        tx_baud_cnt <= tx_baud_cnt - 1'b1;
                    end
                end
                TX_DATA: begin
                    if (&tx_baud_cnt) begin
                        tx_baud_cnt <= N'(BIT_CYCLES - 1);
                        if (tx_bit_cnt == 3'd7) begin
                            tx_state <= TX_STOP;
                            tx_o     <= 1'b1;
                        end else begin
                            tx_bit_cnt <= tx_bit_cnt + 1'b1;
                            tx_o       <= tx_data_q[tx_bit_cnt + 1];
                        end
                    end else begin
                        tx_baud_cnt <= tx_baud_cnt - 1'b1;
                    end
                end
                TX_STOP: begin
                    if (&tx_baud_cnt) begin
                        tx_state <= TX_IDLE;
                        tx_o     <= 1'b1;
                    end else begin
                        tx_baud_cnt <= tx_baud_cnt - 1'b1;
                    end
                end
                default: begin
                    tx_state <= TX_IDLE;
                    tx_o     <= 1'b1;
                end
            endcase
        end
    end

    // =================================================================
    // reg read data & irq
    // =================================================================
    always_comb begin
        rdata_o = 32'h0;
        unique case (araddr_q[7:0])
            8'h00: rdata_o = {24'h0, rx_data_q};
            8'h08: rdata_o = (tx_state == TX_IDLE ? 32'h20 : 32'h0) | {31'h0, rx_valid_q}; // LSR: THRE(bit5)=TX idle, DR(bit0)=rx_valid_q
            default: rdata_o = 32'h0;
        endcase
    end

    assign irq_o = rx_valid_q;

endmodule
