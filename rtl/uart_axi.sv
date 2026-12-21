// 16550A-compatible UART on AXI4-Lite (32-bit bus, byte registers).
//
// Register map (standard 8250 offsets, divisor latch behind LCR[7]):
//   0x00 RBR (read) / THR (write) / DLL (write when LCR[7])
//   0x01 IER (rw)  / DLM (write when LCR[7])
//   0x02 IIR (read) / FCR (write)
//   0x03 LCR (rw)
//   0x04 MCR (rw, stored, no effect)
//   0x05 LSR (read): DR(0), OE(1), THRE(5), TEMT(6)
//   0x06 MSR (read, 0)
//   0x07 SCR (rw)
//
// Baud: bit period = 16 x divisor clock ticks (8250 convention). Reset
// divisor = CLK_HZ / 16 / BAUD so the ROM works without programming it.
// Set DT clock-frequency = 16 x CLK_HZ for the in-tree 8250 driver.
//
// FIFOs: the DT declares "ns16550a", so the in-tree 8250 driver configures
// itself for a 16550A (fifosize=16, tx_loadsz=16) and BURSTS up to 16 chars
// per THRE interrupt.  Without real FIFOs every burst beyond the 2 chars in
// flight is dropped once MMIO stores are faster than one bit time - which is
// the case on the FPGA (sim hides it behind slow behavioral MMIO latency).
// Hence 16-deep TX and RX FIFOs, FCR handling and the FIFOEN bit in IIR.
//
// IRQ (level) while RX data is pending and IER[0] is set, or while the TX
// FIFO is empty and IER[1] is set.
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
    output logic [1:0]  bresp_o,  output logic bvalid_o,  input logic bready_i,
    input  logic [31:0] araddr_i,
    input  logic        arvalid_i, output logic arready_o,
    output logic [31:0] rdata_o,  output logic [1:0] rresp_o,
    output logic        rvalid_o, input logic rready_i
);
    localparam int DIV_RESET = CLK_HZ / 16 / BAUD;
    localparam int FIFO_DEPTH = 16;
    localparam int FIFO_PTR_W = $clog2(FIFO_DEPTH); // 4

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
    logic        fcr_en_q;

    wire dlab = lcr_q[7];

    // ------------------------------------------------------------------
    // TX path: 16-deep FIFO + shift engine
    // ------------------------------------------------------------------
    typedef enum logic [1:0] {TX_IDLE, TX_BITS, TX_STOP} tx_state_t;
    tx_state_t tx_state;
    logic [7:0] tx_shift;
    logic [3:0] tx_bit_idx;
    logic [11:0] tx_baud_cnt;
    logic [11:0] divisor_q;
    wire [11:0] BIT_CYCLES_W = 12'(16 * divisor_q);

    logic        tx_load;
    logic [7:0]  tx_fifo [FIFO_DEPTH];
    logic [FIFO_PTR_W-1:0] tx_wr_ptr, tx_rd_ptr;
    logic [FIFO_PTR_W:0]   tx_count;
    logic        tx_pop;

    assign tx_load = wr_pulse && (awaddr_q[2:0] == 3'b000) && !dlab && wstrb_q[0];

    // FCR write (offset 2) bits 1/2: FIFO reset pulses, applied inside the
    // blocks that own the pointers (keeps every variable single-driver).
    wire fcr_wr   = wr_pulse && (awaddr_q[2:0] == 3'b010) && wstrb_q[0];
    wire fcr_tx_rst = fcr_wr && wbyte[1];
    wire fcr_rx_rst = fcr_wr && wbyte[2];
    // LSR read: clears the overrun flag (single-driver: handled in the RX
    // engine block, so declare the read strobe here, before its use).
    wire lsr_read = rd_pulse && (araddr_q[2:0] == 3'b101);

    // NOTE: ONE always_ff drives the FIFO pointers together with the shift
    // engine (two processes on one variable = multiple-driver DRC error).
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            tx_state     <= TX_IDLE;
            tx_shift     <= '0;
            tx_bit_idx   <= '0;
            tx_baud_cnt  <= '0;
            tx_o         <= 1'b1;
            tx_wr_ptr    <= '0;
            tx_rd_ptr    <= '0;
            tx_count     <= '0;
        end else if (fcr_tx_rst) begin
            tx_wr_ptr    <= '0;
            tx_rd_ptr    <= '0;
            tx_count     <= '0;
            tx_state     <= TX_IDLE;
            tx_o         <= 1'b1;
        end else begin
            // FIFO push
            if (tx_load && tx_count < FIFO_DEPTH[FIFO_PTR_W:0]) begin
                tx_fifo[tx_wr_ptr] <= wdata_q[7:0];
                tx_wr_ptr <= tx_wr_ptr + 1'b1;
                tx_count  <= tx_count + 1'b1;
            end
            // shift engine
            case (tx_state)
                TX_IDLE: begin
                    tx_o <= 1'b1;
                    if (tx_count != '0) begin
                        tx_shift    <= tx_fifo[tx_rd_ptr];
                        tx_rd_ptr   <= tx_rd_ptr + 1'b1;
                        tx_count    <= tx_count - 1'b1;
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

    // THRE: TX FIFO empty (real 16550A semantics - the driver bursts up to
    // 16 chars per THRE event, which the FIFO always holds).
    // TEMT: FIFO empty AND nothing shifting.
    wire thre = (tx_count == '0);
    wire temt = (tx_count == '0) & (tx_state == TX_IDLE);

    // ------------------------------------------------------------------
    // RX engine
    // ------------------------------------------------------------------
    typedef enum logic [2:0] {RX_IDLE, RX_START, RX_BITS, RX_STOP} rx_state_t;
    rx_state_t rx_state;
    logic [3:0] rx_bit_idx;
    logic [11:0] rx_baud_cnt;
    logic rx_sync_q1, rx_sync_q2;

    logic [7:0]  rx_fifo [FIFO_DEPTH];
    logic [FIFO_PTR_W-1:0] rx_wr_ptr, rx_rd_ptr;
    logic [FIFO_PTR_W:0]   rx_count;
    logic        rx_frame_done;   // one-cycle pulse: a byte landed in the FIFO
    logic        rx_overrun_q;    // LSR bit1, cleared on LSR read
    logic [7:0]  rx_data_q;       // last byte received (shift register)
    logic        rx_valid_q;      // legacy single-deep valid (unused now)
    logic [7:0]  rx_out_data;      // FIFO head, returned by RBR reads
    assign rx_out_data = rx_fifo[rx_rd_ptr];

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rx_sync_q1 <= 1'b1; rx_sync_q2 <= 1'b1;
            rx_state   <= RX_IDLE;
            rx_bit_idx <= '0;
            rx_baud_cnt<= '0;
            rx_data_q  <= '0;
            rx_valid_q <= 1'b0;
            rx_overrun_q <= 1'b0;
            rx_frame_done <= 1'b0;
        end else if (fcr_rx_rst) begin
            rx_frame_done <= 1'b0;
            rx_overrun_q <= 1'b0;
        end else begin
            if (lsr_read) rx_overrun_q <= 1'b0;
            rx_sync_q1 <= rx_i;
            rx_sync_q2 <= rx_sync_q1;
            rx_frame_done <= 1'b0;
            case (rx_state)
                RX_IDLE: begin
                    rx_baud_cnt <= '0;
                    if (!rx_sync_q2) begin // falling edge -> start bit
                        rx_state    <= RX_START;
                        rx_baud_cnt <= (BIT_CYCLES_W / 2) - 1;
                        rx_bit_idx  <= 4'd0;   // restart the bit counter per frame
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
                        else rx_bit_idx <= rx_bit_idx + 1'b1;
                    end else rx_baud_cnt <= rx_baud_cnt + 1'b1;
                end
                RX_STOP: begin
                    if (rx_baud_cnt == BIT_CYCLES_W - 1) begin
                        rx_baud_cnt <= '0;
                        rx_state    <= RX_IDLE;
                        if (rx_sync_q2) begin // stop ok -> push into FIFO
                            rx_frame_done <= 1'b1;
                            if (rx_count >= FIFO_DEPTH[FIFO_PTR_W:0] && !lsr_read) begin
                                rx_overrun_q <= 1'b1;
                            end
                        end
                    end else rx_baud_cnt <= rx_baud_cnt + 1'b1;
                end
                default: rx_state <= RX_IDLE;
            endcase
        end
    end

    // register writes: accept the write regardless of which byte lane the
    // master strobes, and extract the data byte from that lane.
    wire [7:0] wbyte = wstrb_q[0] ? wdata_q[7:0]   :
                       wstrb_q[1] ? wdata_q[15:8] :
                       wstrb_q[2] ? wdata_q[23:16]:
                                    wdata_q[31:24];
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            ier_q <= 8'h0; lcr_q <= 8'h0; mcr_q <= 8'h0; scr_q <= 8'h0;
            fcr_en_q <= 1'b0;
            dll_q <= 8'(DIV_RESET & 8'hFF);
            dlm_q <= 8'((DIV_RESET >> 8) & 8'hFF);
            divisor_q <= 12'(DIV_RESET);
        end else if (wr_pulse) begin
            case (awaddr_q[2:0])
                3'b000: if (dlab && wstrb_q[0]) begin
                    dll_q     <= wbyte;
                    divisor_q <= {divisor_q[11:8], wbyte};
                end
                3'b001: if (dlab) begin
                    if (wstrb_q[0]) begin
                        dlm_q     <= wbyte;
                        divisor_q <= {wbyte[3:0], divisor_q[7:0]};
                    end
                end else if (wstrb_q[0] || wstrb_q[1]) ier_q <= wbyte;
                3'b011: if (wstrb_q[0]) lcr_q <= wbyte;
                3'b100: if (wstrb_q[0]) mcr_q <= wbyte;
                3'b111: if (wstrb_q[0]) scr_q <= wbyte;
                default: ;
            endcase
            // FCR (write, offset 2): bit0 = FIFO enable (bits 1/2 handled as
            // reset pulses in the FIFO pointer blocks)
            if (fcr_wr) begin
                fcr_en_q <= wbyte[0];
            end
        end
    end

    // RBR read pops the RX FIFO; completed bytes are pushed here too (the RX
    // engine only raises the one-cycle rx_frame_done pulse).  ONE block owns
    // all FIFO pointers/count (single-driver requirement).
    logic rx_pop;
    assign rx_pop = rd_pulse && (araddr_q[2:0] == 3'b000) && !lcr_q[7];
    logic rx_push;
    logic rx_full, rx_empty;
    assign rx_empty = (rx_count == '0);
    assign rx_full  = (rx_count == FIFO_DEPTH[FIFO_PTR_W:0]);
    assign rx_push  = rx_frame_done && !rx_full;
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rx_rd_ptr <= '0;
            rx_wr_ptr <= '0;
            rx_count  <= '0;
        end else if (fcr_rx_rst) begin
            rx_rd_ptr <= '0;
            rx_wr_ptr <= '0;
            rx_count  <= '0;
        end else begin
            if (rx_push) begin
                rx_fifo[rx_wr_ptr] <= rx_data_q;
                rx_wr_ptr <= rx_wr_ptr + 1'b1;
            end
            if (rx_pop && !rx_empty) begin
                rx_rd_ptr <= rx_rd_ptr + 1'b1;
            end
            if (rx_push && !rx_empty && rx_pop) begin
                // simultaneous push+pop: count unchanged
            end else if (rx_push && !rx_full) begin
                rx_count <= rx_count + 1'b1;
            end else if (rx_pop && !rx_empty) begin
                rx_count <= rx_count - 1'b1;
            end
        end
    end

    // ------------------------------------------------------------------
    // read data: all registers are 8-bit-wide; replicate the byte across
    // all four lanes so the 64->32 downszier finds it in the lane selected
    // by (addr mod 4) for byte/halfword/word loads.
    logic [7:0] rbyte;
    // 8250 IIR: bit0 = 1 when NO interrupt pending; bits[3:1] = source id
    // (UART_IIR_THRI = 0x02, UART_IIR_RDI = 0x04 in the Linux headers);
    // bit6 = FIFO enabled (16550A).
    wire irq_rx_data = (rx_count != '0) & ier_q[0];
    wire irq_tx_thre = thre & ier_q[1];
    logic [2:0] iir_id;
    always_comb begin
        if (irq_rx_data)      iir_id = 3'b010; // -> IIR 0x04 (RDI)
        else if (irq_tx_thre) iir_id = 3'b001; // -> IIR 0x02 (THRI)
        else                  iir_id = 3'b000;
    end
    always_comb begin
        rbyte = 8'h0;
        if (rd_pulse) begin
            case (araddr_q[2:0])
                3'b000: rbyte = dlab ? dll_q : rx_out_data;
                3'b001: rbyte = dlab ? dlm_q : ier_q;
                3'b010: rbyte = (irq_rx_data || irq_tx_thre)
                                ? {1'b0, fcr_en_q, 2'b00, iir_id, 1'b0}
                                : {1'b0, fcr_en_q, 2'b00, 3'b000, 1'b1};
                3'b011: rbyte = lcr_q;
                3'b100: rbyte = mcr_q;
                3'b101: rbyte = {1'b0, temt, thre, 3'b000, rx_overrun_q, (rx_count != '0)}; // LSR: TEMT(6), THRE(5), OE(1), DR(0); Linux earlycon waits BOTH_EMPTY (0x60)
                3'b110: rbyte = 8'h0;  // MSR
                3'b111: rbyte = scr_q;
                default: rbyte = 8'h0;
            endcase
        end
    end
    assign rdata_o = {rbyte, rbyte, rbyte, rbyte};
    assign rvalid_o = rd_pulse;
    assign rresp_o  = 2'b00;

    // Level interrupt: RX data ready, or TX FIFO empty while the kernel
    // enabled the TX interrupt (IER bit 1).  The tty-layer TX path of the
    // 8250 driver is interrupt-driven; without the THRE source every
    // userspace write to the console blocks forever.
    assign irq_o = irq_rx_data | irq_tx_thre;

endmodule
