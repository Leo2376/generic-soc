// FPGA top for Alinx AXAU15 (XCAU15P-2FFVB676I) — QSPI flash ID probe.
//
// Vivado's program_hw_cfgmem fails with Labtools 27-3347 ("Failure to set
// flash parameters") for both mt25qu02g-spi-x1_x2_x4 and
// mt25qu256-spi-x1_x2_x4. This design reads the flash's actual JEDEC ID
// (RDID, opcode 0x9F) through STARTUPE3 and prints it on UART, so the
// correct Vivado part can be selected from evidence, not the manual.
//
// Sequence: reset-enable (0x66) / reset (0x99) -> 20 ms wait -> RDID.
// SPI clock ~1.25 MHz, mode 0 (sample on rising edge).
// Prints "QSPI ID: XX XX XX\r\n" every 2 s. JTAG-programmed only.
module top_axau15_flashid (
    input  logic sys_clk_p,   // 200 MHz differential, BANK65 MRCC T24/U24
    input  logic sys_clk_n,   // U24

    output logic uart_tx_o,   // FPGA -> CP2102 RX, BANK86 A13 (3.3 V)

    output logic led1_o,      // BANK65 W21 (1.8 V) 1 Hz blink
    output logic led2_o       // BANK64 AC16 (1.8 V) solid while SPI busy
);

    // ------------------------------------------------------------------
    // Clock: 200 MHz in -> MMCM -> 50 MHz logic clk
    // ------------------------------------------------------------------
    logic clk_ibuf, clk50, mmcm_locked;
    IBUFDS #(
        .DIFF_TERM ("TRUE"),
        .IOSTANDARD ("LVDS")
    ) sys_clk_ibuf (
        .I  (sys_clk_p),
        .IB (sys_clk_n),
        .O  (clk_ibuf)
    );

    mmcm_50mhz mmcm_i (
        .clk_out1 (clk50),
        .locked   (mmcm_locked),
        .clk_in1  (clk_ibuf)
    );

    localparam POR_CYCLES = 100_000;  // 50 MHz -> 2 ms
    logic rst_n;
    logic [16:0] por_cnt;
    always_ff @(posedge clk50 or negedge mmcm_locked) begin
        if (!mmcm_locked) begin
            por_cnt <= '0;
            rst_n   <= 1'b0;
        end else if (por_cnt < POR_CYCLES) begin
            por_cnt <= por_cnt + 1'b1;
            rst_n   <= 1'b0;
        end else begin
            rst_n <= 1'b1;
        end
    end

    // LED1: 1 Hz toggle
    logic [24:0] led1_cnt;
    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            led1_cnt <= '0;
            led1_o   <= 1'b0;
        end else if (led1_cnt == 25_000_000 - 1) begin
            led1_cnt <= '0;
            led1_o   <= ~led1_o;
        end else begin
            led1_cnt <= led1_cnt + 1'b1;
        end
    end

    // ------------------------------------------------------------------
    // UART TX 115200 8N1 (same tick/TX scheme as top_axau15_test)
    // ------------------------------------------------------------------
    localparam logic [31:0] CLK_HZ  = 32'd50_000_000;
    localparam logic [31:0] BAUD_16 = 32'd1_843_200;

    logic tick16;
    logic [31:0] tick_acc;
    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            tick_acc <= '0;
            tick16   <= 1'b0;
        end else begin
            tick16 <= 1'b0;
            if (tick_acc >= CLK_HZ - BAUD_16) begin
                tick_acc <= tick_acc + BAUD_16 - CLK_HZ;
                tick16   <= 1'b1;
            end else begin
                tick_acc <= tick_acc + BAUD_16;
            end
        end
    end

    logic        tx_busy;
    logic [9:0]  tx_shift;
    logic [3:0]  tx_cnt;
    logic [3:0]  tx_bit;
    logic        tx_start;     // single-cycle request (driven by printer)
    logic [7:0]  tx_data_in;

    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            tx_busy     <= 1'b0;
            tx_shift    <= 10'b1111111111;
            tx_cnt      <= '0;
            tx_bit      <= '0;
            uart_tx_o   <= 1'b1;
        end else if (tx_start && !tx_busy) begin
            tx_busy   <= 1'b1;
            tx_shift  <= {1'b1, tx_data_in, 1'b0};
            tx_cnt    <= '0;
            tx_bit    <= '0;
            uart_tx_o <= 1'b0;
        end else if (tx_busy && tick16) begin
            if (tx_cnt == 4'd15) begin
                tx_cnt <= '0;
                if (tx_bit == 4'd9) begin
                    tx_busy   <= 1'b0;
                    uart_tx_o <= 1'b1;
                end else begin
                    tx_bit    <= tx_bit + 1'b1;
                    uart_tx_o <= tx_shift[1];
                    tx_shift  <= {1'b1, tx_shift[9:1]};
                end
            end else begin
                tx_cnt <= tx_cnt + 1'b1;
            end
        end
    end

    // ------------------------------------------------------------------
    // STARTUPE3 QSPI interface (BANK0 config pins, no XDC needed):
    //   CS   = FCSBO     (AA12)
    //   SCK  = USRCCLKO  (Y11)
    //   DQ[3:0] = DO/DI/DTS (AD11/AC12/AC11/AE11)
    // Only DQ0 is used (single-data SPI, mode 0).
    // ------------------------------------------------------------------
    logic        qspi_cs_n;
    logic        qspi_sclk;
    logic [3:0]  qspi_dq_o, qspi_dq_oe, qspi_dq_i;
    logic        spi_busy;     // high while a transfer is clocking

    STARTUPE3 #(
        .PROG_USR     ("FALSE"),
        .SIM_CCLK_FREQ(0.0)
    ) i_startupe3 (
        .CFGCLK    (),
        .CFGMCLK   (),
        .DI        (qspi_dq_i),
        .EOS       (),
        .PREQ      (),
        .DO        (qspi_dq_o),
        .DTS       (~qspi_dq_oe),
        .FCSBO     (qspi_cs_n),
        .FCSBTS    (1'b0),
        .GSR       (1'b0),
        .GTS       (1'b0),
        .KEYCLEARB (1'b1),
        .PACK      (1'b0),
        .USRCCLKO  (qspi_sclk),
        .USRCCLKTS (~spi_busy),
        .USRDONEO  (1'b1),
        .USRDONETS (1'b1)
    );

    assign led2_o = spi_busy;

    // ------------------------------------------------------------------
    // SPI micro-sequencer.
    // Divider: div 0..39, sclk = (div >= 20) -> 1.25 MHz.
    // Rising edge detected at div==19, falling edge at div==39.
    // ------------------------------------------------------------------
    typedef enum logic [1:0] { T_IDLE, T_CMD, T_READ, T_CS_HI } t_state_e;
    t_state_e t_state;
    logic [5:0] div;
    logic [2:0] bit_cnt;
    logic [1:0] byte_idx;
    logic [7:0] tx_shift_r, rx_shift;
    logic       rdid_mode;
    logic       t_start;       // pulse from top FSM
    logic [7:0] t_opcode;      // opcode from top FSM
    logic       t_done;        // pulse when a transfer completes
    logic [23:0] id_reg;       // {byte0, byte1, byte2} from RDID
    logic [31:0] samp_reg;     // diagnostic: DI[3:0] sampled per rising edge
                               // during byte 0 of RDID (first sample in MSB)

    assign qspi_sclk = (t_state == T_CMD || t_state == T_READ) && (div >= 6'd20);

    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            t_state   <= T_IDLE;
            div       <= '0;
            bit_cnt   <= '0;
            byte_idx  <= '0;
            tx_shift_r<= '0;
            rx_shift  <= '0;
            rdid_mode <= 1'b0;
            qspi_cs_n <= 1'b1;
            qspi_dq_o <= 4'b0000;
            qspi_dq_oe<= 4'b0000;
            spi_busy  <= 1'b0;
            t_done    <= 1'b0;
            id_reg    <= '0;
            samp_reg  <= '0;
        end else begin
            t_done <= 1'b0;
            case (t_state)
                T_IDLE: begin
                    qspi_cs_n <= 1'b1;
                    qspi_dq_oe <= 4'b0000;
                    spi_busy  <= 1'b0;
                    div       <= '0;
                    if (t_start) begin
                        tx_shift_r <= t_opcode;
                        rdid_mode  <= (t_opcode == 8'h9F);
                        bit_cnt    <= '0;
                        byte_idx   <= '0;
                        qspi_dq_o  <= {3'b000, t_opcode[7]};
                        qspi_dq_oe <= 4'b0001;
                        qspi_cs_n  <= 1'b0;
                        spi_busy   <= 1'b1;
                        t_state    <= T_CMD;
                    end
                end
                T_CMD: begin
                    if (div == 6'd39) begin            // falling edge
                        div <= '0;
                        if (bit_cnt == 3'd7) begin
                            if (rdid_mode) begin
                                bit_cnt   <= '0;
                                rx_shift  <= '0;
                                qspi_dq_oe<= 4'b0000;
                                t_state   <= T_READ;
                            end else begin
                                t_state <= T_CS_HI;
                            end
                        end else begin
                            bit_cnt   <= bit_cnt + 1'b1;
                            qspi_dq_o <= {3'b000, tx_shift_r[6]};
                            tx_shift_r<= {tx_shift_r[6:0], 1'b0};
                        end
                    end else begin
                        div <= div + 1'b1;
                    end
                end
                T_READ: begin
                    if (div == 6'd39) div <= '0;       // wrap divider
                    else div <= div + 1'b1;
                    if (div == 6'd19) begin            // rising edge
                        rx_shift <= {rx_shift[6:0], qspi_dq_i[0]};
                        if (byte_idx == 2'd0)
                            samp_reg <= {samp_reg[27:0], qspi_dq_i};
                        if (bit_cnt == 3'd7) begin
                            bit_cnt <= '0;
                            div     <= '0;
                            case (byte_idx)
                                2'd0: id_reg[23:16] <= {rx_shift[6:0], qspi_dq_i[0]};
                                2'd1: id_reg[15:8]  <= {rx_shift[6:0], qspi_dq_i[0]};
                                default: id_reg[7:0] <= {rx_shift[6:0], qspi_dq_i[0]};
                            endcase
                            if (byte_idx == 2'd2) begin
                                t_state <= T_CS_HI;
                            end else begin
                                byte_idx <= byte_idx + 1'b1;
                                rx_shift <= '0;
                            end
                        end else begin
                            bit_cnt <= bit_cnt + 1'b1;
                        end
                    end
                end
                T_CS_HI: begin
                    qspi_cs_n <= 1'b1;
                    qspi_dq_oe<= 4'b0000;
                    spi_busy  <= 1'b0;
                    div       <= '0;
                    t_state   <= T_IDLE;
                    t_done    <= 1'b1;
                end
                default: t_state <= T_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Top-level sequencer: reset flash, read ID, print, repeat.
    // ------------------------------------------------------------------
    typedef enum logic [3:0] {
        S_WAIT_POR, S_RST_EN, S_GAP1, S_RST, S_WAIT_RST,
        S_RDID, S_PRINT, S_REPEAT
    } s_state_e;
    s_state_e s_state;
    logic [27:0] wait_cnt;
    logic [4:0]  print_idx;
    logic        print_req;
    // One-shot transfer request: set on entry to a transfer state, cleared
    // when the SPI FSM accepts it in T_IDLE. (A level t_start re-triggers
    // the transfer the cycle the SPI FSM returns to T_IDLE, before the top
    // FSM advances on t_done -- the original hang.)
    logic        kick;

    function automatic logic [7:0] hex_ascii(input logic [3:0] n);
        hex_ascii = (n < 10) ? ("0" + n) : ("A" - 10 + n);
    endfunction

    // Message buffer: "ID: XX XX XX S: XXXXXXXX\r\n" (26 bytes).
    // S: = raw DI[3:0] samples during byte 0 of RDID, first sample in MSB.
    // If the flash drives DQ0 on DI[0], the ID bits appear in the LSB of
    // each sample nibble; if on another lane, in that lane's bit position.
    function automatic logic [7:0] msg_byte(input logic [4:0] idx);
        case (idx)
            5'd0:  msg_byte = "I";
            5'd1:  msg_byte = "D";
            5'd2:  msg_byte = ":";
            5'd3:  msg_byte = " ";
            5'd4:  msg_byte = hex_ascii(id_reg[23:20]);
            5'd5:  msg_byte = hex_ascii(id_reg[19:16]);
            5'd6:  msg_byte = " ";
            5'd7:  msg_byte = hex_ascii(id_reg[15:12]);
            5'd8:  msg_byte = hex_ascii(id_reg[11:8]);
            5'd9:  msg_byte = " ";
            5'd10: msg_byte = hex_ascii(id_reg[7:4]);
            5'd11: msg_byte = hex_ascii(id_reg[3:0]);
            5'd12: msg_byte = " ";
            5'd13: msg_byte = "S";
            5'd14: msg_byte = ":";
            5'd15: msg_byte = " ";
            5'd16: msg_byte = hex_ascii(samp_reg[31:28]);
            5'd17: msg_byte = hex_ascii(samp_reg[27:24]);
            5'd18: msg_byte = hex_ascii(samp_reg[23:20]);
            5'd19: msg_byte = hex_ascii(samp_reg[19:16]);
            5'd20: msg_byte = hex_ascii(samp_reg[15:12]);
            5'd21: msg_byte = hex_ascii(samp_reg[11:8]);
            5'd22: msg_byte = hex_ascii(samp_reg[7:4]);
            5'd23: msg_byte = hex_ascii(samp_reg[3:0]);
            5'd24: msg_byte = "\r";
            5'd25: msg_byte = "\n";
            default: msg_byte = 8'h00;
        endcase
    endfunction

    always_comb begin
        t_start   = 1'b0;
        t_opcode  = 8'h00;
        tx_start  = 1'b0;
        tx_data_in= 8'h00;
        case (s_state)
            S_RST_EN: begin t_start = kick && (t_state == T_IDLE); t_opcode = 8'h66; end
            S_RST:    begin t_start = kick && (t_state == T_IDLE); t_opcode = 8'h99; end
            S_RDID:   begin t_start = kick && (t_state == T_IDLE); t_opcode = 8'h9F; end
            S_PRINT:  begin
                if (print_req && !tx_busy) begin
                    tx_start   = 1'b1;
                    tx_data_in = msg_byte(print_idx);
                end
            end
            default: begin end
        endcase
    end

    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            s_state   <= S_WAIT_POR;
            wait_cnt  <= '0;
            print_idx <= '0;
            print_req <= 1'b0;
            kick      <= 1'b0;
        end else begin
            if (t_start) kick <= 1'b0;  // SPI FSM accepted the request
            case (s_state)
                S_WAIT_POR: begin
                    if (wait_cnt == 28'd5_000_000 - 1) begin  // 100 ms
                        wait_cnt <= '0;
                        s_state  <= S_RST_EN;
                        kick     <= 1'b1;
                    end else begin
                        wait_cnt <= wait_cnt + 1'b1;
                    end
                end
                S_RST_EN: if (t_done) s_state <= S_GAP1;
                S_GAP1:   if (wait_cnt == 28'd100 - 1) begin
                              wait_cnt <= '0;
                              s_state  <= S_RST;
                              kick     <= 1'b1;
                          end else begin
                              wait_cnt <= wait_cnt + 1'b1;
                          end
                S_RST: if (t_done) begin
                           wait_cnt <= '0;
                           s_state  <= S_WAIT_RST;
                       end
                S_WAIT_RST: begin
                    if (wait_cnt == 28'd1_000_000 - 1) begin  // 20 ms
                        wait_cnt <= '0;
                        s_state  <= S_RDID;
                        kick     <= 1'b1;
                    end else begin
                        wait_cnt <= wait_cnt + 1'b1;
                    end
                end
                S_RDID: if (t_done) begin
                            print_idx <= '0;
                            print_req <= 1'b1;
                            s_state   <= S_PRINT;
                        end
                S_PRINT: begin
                    if (print_req && !tx_busy && tx_start) begin
                        print_req <= 1'b0;
                        if (print_idx == 5'd25) begin
                            wait_cnt <= '0;
                            s_state  <= S_REPEAT;
                        end else begin
                            print_idx <= print_idx + 1'b1;
                        end
                    end else if (!tx_busy && print_idx != 5'd25) begin
                        print_req <= 1'b1;
                    end
                end
                S_REPEAT: begin
                    if (wait_cnt == 28'd100_000_000 - 1) begin  // 2 s
                        wait_cnt <= '0;
                        s_state  <= S_WAIT_POR;
                    end else begin
                        wait_cnt <= wait_cnt + 1'b1;
                    end
                end
                default: s_state <= S_WAIT_POR;
            endcase
        end
    end

endmodule
