// -----------------------------------------------------------------------------
// qspi_axi.sv -- AXI-Lite QSPI flash controller for the config flash
// (Spansion S25FL128S, 16 MB) on the Nexys4 DDR.
//
// Register map (word-aligned, 32-bit):
//   0x00 CTRL     : [8] QUAD_EN, [9] START (self-clearing)
//   0x04 ADDR     : [23:0] flash byte address
//   0x08 LEN      : number of bytes to stream (pad to multiple of 4)
//   0x0C STATUS   : [0] busy, [1] rx_avail (a 32-bit word can be read)
//   0x10 DATA     : read -> next 32-bit word of the stream (auto-advance)
//
// Protocol after START: CS# low, 8b command (0x6B quad fast read or 0x03
// slow read), 24b address MSB first, 8 dummy cycles (quad only), then LEN
// bytes sampled on DQ[3:0] (2 cycles/byte) or DQ[0] (8 cycles/byte). Bytes
// accumulate into 32-bit words exposed on DATA; the word is padded to 32
// bits if LEN is not a multiple of 4.
//
// SCK = clk_sys / 8 (about 4.2 MHz at 33.33 MHz clk_sys), routed through the
// STARTUPE2 USRCCLKO path. CS# drives the FCS_B package pin; DQ[3:0] use the
// shared config data pins (free for user IO after configuration).
// -----------------------------------------------------------------------------
module qspi_axi #(
    parameter int unsigned AXI_ADDR_WIDTH = 32,
    parameter int unsigned AXI_DATA_WIDTH = 32,
    // clk_sys ticks per SCK phase (4 -> SCK = clk_sys/8). Sim builds may
    // lower it to speed up long flash copies; FPGA keeps the default.
    parameter int unsigned SCK_DIV = 4
) (
    input  logic                       clk_i,
    input  logic                       rst_ni,

    // AXI-Lite slave (read-only engine; register writes are accepted)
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

    // flash pins (I/O split for explicit IOBUF primitives in the tops;
    // UltraScale+ config pins take PACKAGE_PIN on the cell, not on a port)
    output logic                       qspi_cs_o,     // to FCS_B pin (active low); idle high
    output logic                       qspi_sclk_o,   // to STARTUPE2 USRCCLKO
    output logic                       qspi_busy_o,   // high while a sequence runs
    output logic [3:0]                 qspi_dq_o,     // DQ[3:0] output data
    output logic [3:0]                 qspi_dq_oe,    // DQ[3:0] output enable
    input  logic [3:0]                 qspi_dq_i,     // DQ[3:0] input data
    output logic                       irq_o          // sequence done (pulse)
);
    localparam logic [7:0] CMD_READ      = 8'h03;
    localparam logic [7:0] CMD_QUAD_READ = 8'h6B;

    // ---------------------------------------------------------------------
    // sequencer
    // ---------------------------------------------------------------------
    typedef enum logic [2:0] {
        S_IDLE, S_CMD, S_ADDR, S_DUMMY, S_DATA
    } state_e;
    state_e state_q;

    logic        busy_q;          // sequence in progress (drives divider/CS)
    logic        quad_q;
    logic [31:0] len_q;           // bytes remaining
    logic [31:0] xfer_q;          // bytes transferred
    logic [31:0] tx_shift_q;      // command+address shift (MSB first)
    logic [31:0] rx_shift_q;      // RX bit/nibble shift (streaming)
    logic [31:0] rx_hold_q;       // completed word, held for the CPU read
    logic [7:0]  rx_byte_q;       // byte being assembled from bits/nibbles
    logic [4:0]  bit_cnt_q;       // bits/nibbles within the current field
    logic [1:0]  byte_cnt_q;      // bytes accumulated in the current word
    logic        rx_avail_q;      // a full word sits in rx_hold_q
    logic        rx_stall;        // freeze SCK while the CPU has not read

    // flow control: pause the transfer while an unread word is held, so no
    // byte is ever lost regardless of how slow the consumer polls.
    assign rx_stall = (state_q == S_DATA) && rx_avail_q;

    // register file view
    logic [31:0] ctrl_q;
    logic [31:0] addr_q_reg;
    logic [31:0] len_q_reg;
    logic        start_pulse;

    // SCK divider: 4 clk_sys ticks per SCK phase, 8 per SCK period.
    // tick_end: last tick of a phase -> SCK toggles; flash samples on the
    // rising edge (tick where SCK goes 0->1).
    logic [2:0] div_q;
    logic       div_end;
    // div_end: last tick of a phase (SCK_DIV=4 -> div_q == 3)
    logic [2:0] div_last;
    assign div_last = 3'(SCK_DIV - 1);
    assign div_end = (div_q == div_last);
    logic sck_q;
    logic sck_rise;               // rising edge of SCK occurs now
    assign sck_rise = busy_q && div_end && !sck_q;
    logic sck_fall;               // falling edge of SCK occurs now
    assign sck_fall = busy_q && div_end && sck_q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            div_q <= '0;
            sck_q <= 1'b0;
        end else if (busy_q && !rx_stall) begin
            if (div_end) begin
                div_q <= '0;
                sck_q <= ~sck_q;
            end else begin
                div_q <= div_q + 3'd1;
            end
        end else begin
            div_q <= '0;
            sck_q <= 1'b0;
        end
    end
    assign qspi_sclk_o = sck_q;
    assign qspi_busy_o = busy_q;

    // TX pin drive: data changes while SCK is low (i.e. on sck fall or at
    // phase start), flash samples on SCK rising edge.
    logic [3:0] dq_oe_q;
    logic [3:0] dq_out_q;
    logic [3:0] dq_in;
    assign qspi_dq_o  = dq_out_q;
    assign qspi_dq_oe = dq_oe_q;
    assign dq_in      = qspi_dq_i;

    // state update: advance on SCK rising edges
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            state_q     <= S_IDLE;
            busy_q      <= 1'b0;
            quad_q      <= 1'b0;
            len_q       <= '0;
            xfer_q      <= '0;
            tx_shift_q  <= '0;
            rx_shift_q  <= '0;
            rx_hold_q   <= '0;
            rx_byte_q   <= '0;
            bit_cnt_q   <= '0;
            byte_cnt_q  <= '0;
            rx_avail_q  <= 1'b0;
        end else begin
            // word consumption by the software
            if (rx_avail_q && reg_re && araddr_q[7:0] == 8'h10) begin
                rx_avail_q  <= 1'b0;
            end

            case (state_q)
                S_IDLE: begin
                    if (start_pulse) begin
                        busy_q     <= 1'b1;
                        quad_q     <= ctrl_q[8];
                        len_q      <= len_q_reg;
                        xfer_q     <= 32'd0;
                        tx_shift_q <= {(ctrl_q[8] ? CMD_QUAD_READ : CMD_READ),
                                       addr_q_reg[23:0]};
                        bit_cnt_q  <= 3'd0;
                        byte_cnt_q <= 2'd0;
                        state_q    <= S_CMD;
                    end
                end

                // TX bits are driven on the SCK FALLING edge so that the
                // data is stable a full half period before the rising edge
                // the flash samples on. The CCLK pin is reached through the
                // STARTUPE2 (long route, ~20-30 ns skew vs the DQ IOBs):
                // driving on the rise itself let the flash latch stale bits.
                // Bit counting / state transitions stay on the rises (the
                // sampled bits).
                S_CMD: begin
                    if (sck_rise) begin
                        bit_cnt_q  <= bit_cnt_q + 5'd1;
                        if (bit_cnt_q == 5'd7) begin
                            bit_cnt_q <= 5'd0;
                            state_q   <= S_ADDR;
                        end
                    end
                    if (sck_fall)
                        tx_shift_q <= {tx_shift_q[30:0], 1'b0};
                end

                S_ADDR: begin
                    if (sck_rise) begin
                        // one command/address bit per rise (x1), 4 per rise
                        // (quad); the field is complete when the last bit
                        // has been sampled
                        if (quad_q) begin
                            if (bit_cnt_q == 5'd5) begin
                                bit_cnt_q <= 5'd0;
                                state_q   <= S_DUMMY;
                            end else begin
                                bit_cnt_q <= bit_cnt_q + 5'd1;
                            end
                        end else begin
                            // full 24-bit address (3 bytes), one bit per SCK
                            if (bit_cnt_q == 5'd23) begin
                                bit_cnt_q <= 5'd0;
                                state_q   <= S_DATA;
                            end else begin
                                bit_cnt_q <= bit_cnt_q + 5'd1;
                            end
                        end
                    end
                    if (sck_fall) begin
                        // shift out the next bit(s) for the following rise.
                        // The first S_ADDR fall only shifts 1 bit: S_CMD
                        // shifted 7 bits (bit0 is present without a prior
                        // shift), and the quad 4-bit shift needs the field
                        // back on a nibble boundary (7+1 = 8).
                        if (bit_cnt_q == 5'd0 || !quad_q)
                            tx_shift_q <= {tx_shift_q[30:0], 1'b0};
                        else
                            tx_shift_q <= {tx_shift_q[27:0], 4'b0000};
                    end
                end

                S_DUMMY: if (sck_rise) begin
                    if (bit_cnt_q == 5'd7) begin
                        bit_cnt_q <= 5'd0;
                        state_q   <= S_DATA;
                    end else begin
                        bit_cnt_q <= bit_cnt_q + 5'd1;
                    end
                end

                S_DATA: if (sck_rise && !rx_stall) begin
                    // assemble bits/nibbles into rx_byte_q, completed bytes
                    // into rx_hold_q (first byte -> LSB lane, little endian)
                    if (quad_q) begin
                        bit_cnt_q <= bit_cnt_q + 3'd1;
                        if (bit_cnt_q[0]) begin
                            // second nibble: rx_byte_q[3:0] = first nibble
                            rx_shift_q <= {rx_byte_q[3:0], dq_in, rx_shift_q[31:8]};
                            xfer_q     <= xfer_q + 32'd1;
                            if (byte_cnt_q == 2'd3 || xfer_q + 32'd1 >= len_q) begin
                                rx_hold_q  <= {rx_byte_q[3:0], dq_in, rx_shift_q[31:8]};
                                rx_avail_q <= 1'b1;
                                byte_cnt_q <= 2'd0;
                            end else begin
                                byte_cnt_q <= byte_cnt_q + 2'd1;
                            end
                            if (xfer_q + 32'd1 >= len_q) begin
                                busy_q  <= 1'b0;
                                state_q <= S_IDLE;
                            end
                        end else begin
                            rx_byte_q[3:0] <= dq_in;
                        end
                    end else begin
                        rx_byte_q <= {rx_byte_q[6:0], dq_in[1]};
                        bit_cnt_q <= bit_cnt_q + 3'd1;
                        if (bit_cnt_q == 3'd7) begin
                            bit_cnt_q  <= 3'd0;
                            rx_shift_q <= {rx_byte_q[6:0], dq_in[1], rx_shift_q[31:8]};
                            xfer_q     <= xfer_q + 32'd1;
                            if (xfer_q + 32'd1 >= len_q) begin
                                rx_hold_q  <= {rx_byte_q[6:0], dq_in[1], rx_shift_q[31:8]};
                                rx_avail_q <= 1'b1;
                                busy_q     <= 1'b0;
                                state_q    <= S_IDLE;
                            end else if (byte_cnt_q == 2'd3) begin
                                rx_hold_q  <= {rx_byte_q[6:0], dq_in[1], rx_shift_q[31:8]};
                                rx_avail_q <= 1'b1;
                                byte_cnt_q <= 2'd0;
                            end else begin
                                byte_cnt_q <= byte_cnt_q + 2'd1;
                            end
                        end
                    end
                end

                default: state_q <= S_IDLE;
            endcase
        end
    end

    // pad the final partial word: when the flash data stops arriving,
    // rx_shift keeps shifting zeros in; acceptable for the loader.

    // DQ pin control
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            dq_oe_q  <= 4'h0;
            dq_out_q <= 4'h0;
        end else begin
            case (state_q)
                S_CMD: begin
                    // instruction byte always goes out on DQ0 (x1), even in
                    // quad mode -- only address/data phase uses DQ[3:0].
                    // DQ1..3 must stay HiZ: on the real flash they are
                    // WP#/HOLD# -- driving them low with CS# low puts the
                    // device in HOLD and corrupts the transfer.
                    dq_oe_q  <= 4'b0001;
                    dq_out_q <= {3'b000, tx_shift_q[31]};
                end
                S_ADDR: begin
                    dq_oe_q  <= quad_q ? 4'b1111 : 4'b0001;
                    if (quad_q) dq_out_q <= tx_shift_q[31:28];
                    else        dq_out_q <= {3'b000, tx_shift_q[31]};
                end
                S_DUMMY: begin
                    dq_oe_q  <= 4'b1111;
                    dq_out_q <= 4'h0;
                end
                S_DATA:  dq_oe_q <= 4'b0000; // release the bus to the flash
                default: begin
                    dq_oe_q  <= 4'h0;
                    dq_out_q <= 4'h0;
                end
            endcase
        end
    end

    // CS: driven low only while a sequence runs; HiZ when idle so that
    // JTAG flash programming / FPGA config are not fought by user logic.
    logic done_pulse_q;
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni)
            done_pulse_q <= 1'b0;
        else
            done_pulse_q <= (state_q == S_DATA) && sck_rise &&
                            (xfer_q + 32'd1 >= len_q);
    end
    // CS is a push-pull output: low for the whole transfer, high when
    // idle. (JTAG flash programming via openFPGALoader temporarily
    // replaces the fabric with its spiOverJtag design, so there is no
    // competing user logic; a HiZ CS would float and leave the flash CS
    // undefined.)
    assign qspi_cs_o = ~busy_q;
    assign irq_o = done_pulse_q;

    // ---------------------------------------------------------------------
    // AXI-Lite register file
    // ---------------------------------------------------------------------
    logic reg_we, reg_re;
    logic awpend_q, wpend_q, arpend_q;
    logic [AXI_ADDR_WIDTH-1:0] araddr_q;
    logic [AXI_ADDR_WIDTH-1:0] awaddr_q;

    assign reg_we = awpend_q && wpend_q;
    assign reg_re = arpend_q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            awpend_q <= 1'b0;
            wpend_q  <= 1'b0;
            arpend_q <= 1'b0;
        end else begin
            if (awvalid_i && awready_o) begin
                awpend_q <= 1'b1;
                awaddr_q <= awaddr_i;
            end else if (reg_we) awpend_q <= 1'b0;

            if (wvalid_i && wready_o) wpend_q <= 1'b1;
            else if (reg_we)          wpend_q <= 1'b0;

            if (arvalid_i && arready_o) begin
                arpend_q <= 1'b1;
                araddr_q <= araddr_i;
            end else if (reg_re) arpend_q <= 1'b0;
        end
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            ctrl_q      <= '0;
            addr_q_reg  <= '0;
            len_q_reg   <= '0;
            start_pulse <= 1'b0;
        end else begin
            start_pulse <= 1'b0;
            if (reg_we) begin
                case (awaddr_q[7:0])
                    8'h00: begin
                        ctrl_q      <= wdata_i;
                        if (wdata_i[9] && !busy_q) start_pulse <= 1'b1;
                    end
                    8'h04: addr_q_reg <= wdata_i;
                    8'h08: len_q_reg  <= wdata_i;
                    default: ;
                endcase
            end
        end
    end

    // read mux
    logic [31:0] rdata_mux;
    always_comb begin
        unique case (araddr_q[7:0])
            8'h00:   rdata_mux = ctrl_q;
            8'h04:   rdata_mux = addr_q_reg;
            8'h08:   rdata_mux = len_q_reg;
            8'h0C:   rdata_mux = {30'b0, rx_avail_q, busy_q};
            8'h10:   rdata_mux = rx_hold_q;
            default: rdata_mux = 32'hdeadbeef;
        endcase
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
