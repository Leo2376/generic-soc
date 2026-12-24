// FPGA top for Alinx AXAU15 (XCAU15P-2FFVB676I) — first board bring-up test.
//
// Validates, before any MIG/SoC work:
//   * part + XDC extraction from AXAU15_User_Manual_V1.0.pdf (deps/)
//   * 200 MHz differential SYS_CLK (T24/U24, BANK65 MRCC) -> MMCM -> 50 MHz
//   * UART echo on CP2102GM (BANK86: RX A12 / TX A13, LVCMOS33, 115200 8N1)
//   * LED1 (W21, BANK65 1.8V): 1 Hz blink, held while KEY2 pressed
//   * LED2 (AC16, BANK64 1.8V): follows KEY1 (active-low)
//   * JTAG programming path (10-pin header, BANK65 AE12/AB12/AB10/Y10)
//
// On reset release a banner is sent over UART; every received byte is echoed.
// Program with JTAG only (no flash boot in this test).
module top_axau15_test (
    input  logic sys_clk_p,   // 200 MHz differential, BANK65 MRCC T24/U24
    input  logic sys_clk_n,   // U24

    input  logic uart_rx_i,   // CP2102 TX -> FPGA, BANK86 A12 (3.3 V)
    output logic uart_tx_o,   // FPGA -> CP2102 RX, BANK86 A13 (3.3 V)

    input  logic key1_i,      // active-low, BANK65 N26 (1.8 V)
    input  logic key2_i,      // active-low, BANK65 AA23 (1.8 V)

    output logic led1_o,      // BANK65 W21 (1.8 V)
    output logic led2_o       // BANK64 AC16 (1.8 V)
);

    // ------------------------------------------------------------------
    // Clock: 200 MHz in -> MMCM (x8 VCO = 1600 MHz) -> 50 MHz logic clk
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

    // clk_wiz IP (MMCM): 200 MHz in -> 50 MHz out, locked flag out.
    mmcm_50mhz mmcm_i (
        .clk_out1 (clk50),
        .locked   (mmcm_locked),
        .clk_in1  (clk_ibuf)
    );

    // Power-on reset: released ~2 ms after MMCM lock.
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

    // ------------------------------------------------------------------
    // LEDs / keys
    // ------------------------------------------------------------------
    // LED1: 1 Hz toggle (25 MHz half-period at 50 MHz clk), held while
    // KEY2 is pressed.
    logic [24:0] led1_cnt;
    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            led1_cnt <= '0;
            led1_o   <= 1'b0;
        end else if (key2_i) begin            // KEY2 released (active-low)
            if (led1_cnt == 25_000_000 - 1) begin
                led1_cnt <= '0;
                led1_o   <= ~led1_o;
            end else begin
                led1_cnt <= led1_cnt + 1'b1;
            end
        end
    end

    // LED2: on while KEY1 is pressed.
    assign led2_o = ~key1_i;

    // ------------------------------------------------------------------
    // UART 115200 8N1, 16x oversampling, Bresenham baud tick from 50 MHz
    // ------------------------------------------------------------------
    localparam logic [31:0] CLK_HZ  = 32'd50_000_000;
    localparam logic [31:0] BAUD_16 = 32'd1_843_200;  // 16 * 115200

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

    // ---- TX ----
    // tx_shift[0] = bit currently on the wire; tx_shift[1] = next bit.
    // Frame loaded as {stop, d7..d0, start} so bit 0 (start) goes first.
    logic        tx_busy;
    logic [9:0]  tx_shift;
    logic [3:0]  tx_cnt;      // oversample ticks in current bit
    logic [3:0]  tx_bit;      // bit position 0..9 (start .. stop)

    // ---- RX ----
    logic        rx_sync1, rx_sync2;
    logic [7:0]  rx_data;
    logic        rx_valid;
    typedef enum logic [2:0] {RX_IDLE, RX_START, RX_DATA, RX_STOP} rx_state_e;
    rx_state_e   rx_state;
    logic [3:0]  rx_cnt;      // oversample ticks in current bit
    logic [2:0]  rx_bit;

    // Echo path: received byte -> TX (1-deep pending register; TX drains a
    // byte in ~87 us, far faster than any host can type).
    logic        echo_pending;
    logic [7:0]  echo_data;

    // Banner, sent once after reset release.
    localparam int BANNER_LEN = 16;  // "AXAU15 test OK\r\n"
    function automatic logic [7:0] banner_byte(input logic [4:0] idx);
        case (idx)
            5'd0:  banner_byte = "A";
            5'd1:  banner_byte = "X";
            5'd2:  banner_byte = "A";
            5'd3:  banner_byte = "U";
            5'd4:  banner_byte = "1";
            5'd5:  banner_byte = "5";
            5'd6:  banner_byte = " ";
            5'd7:  banner_byte = "t";
            5'd8:  banner_byte = "e";
            5'd9:  banner_byte = "s";
            5'd10: banner_byte = "t";
            5'd11: banner_byte = " ";
            5'd12: banner_byte = "O";
            5'd13: banner_byte = "K";
            5'd14: banner_byte = "\r";
            5'd15: banner_byte = "\n";
            default: banner_byte = 8'h00;
        endcase
    endfunction
    logic        banner_sent;
    logic [4:0]  banner_idx;
    logic        banner_req;

    // TX start request mux: banner has priority, then echo.
    logic        tx_start;
    logic [7:0]  tx_data_in;
    always_comb begin
        tx_start   = 1'b0;
        tx_data_in = 8'h00;
        if (!banner_sent && banner_req) begin
            tx_start   = 1'b1;
            tx_data_in = banner_byte(banner_idx);
        end else if (echo_pending) begin
            tx_start   = 1'b1;
            tx_data_in = echo_data;
        end
    end

    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            tx_busy      <= 1'b0;
            tx_shift     <= 10'b1111111111;
            tx_cnt       <= '0;
            tx_bit       <= '0;
            uart_tx_o    <= 1'b1;
            banner_sent  <= 1'b0;
            banner_idx   <= '0;
            banner_req   <= 1'b0;
        end else begin
            // Banner sequencer: re-arm request whenever idle and unsent.
            if (!banner_sent && !tx_busy)
                banner_req <= 1'b1;

            if (tx_start && !tx_busy) begin
                tx_busy    <= 1'b1;
                tx_shift   <= {1'b1, tx_data_in, 1'b0};
                tx_cnt     <= '0;
                tx_bit     <= '0;
                uart_tx_o  <= 1'b0;          // start bit, immediately
                if (!banner_sent) begin
                    banner_req <= 1'b0;
                    if (banner_idx == BANNER_LEN - 1)
                        banner_sent <= 1'b1;
                    else
                        banner_idx <= banner_idx + 1'b1;
                end
            end else if (tx_busy && tick16) begin
                if (tx_cnt == 4'd15) begin
                    tx_cnt <= '0;
                    if (tx_bit == 4'd9) begin
                        tx_busy   <= 1'b0;
                        uart_tx_o <= 1'b1;   // idle / stop
                    end else begin
                        tx_bit    <= tx_bit + 1'b1;
                        uart_tx_o <= tx_shift[1];   // next bit
                        tx_shift  <= {1'b1, tx_shift[9:1]};
                    end
                end else begin
                    tx_cnt <= tx_cnt + 1'b1;
                end
            end
        end
    end

    // ---- RX ----
    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            rx_sync1 <= 1'b1;
            rx_sync2 <= 1'b1;
            rx_state <= RX_IDLE;
            rx_cnt   <= '0;
            rx_bit   <= '0;
            rx_data  <= 8'h00;
            rx_valid <= 1'b0;
        end else begin
            rx_sync1 <= uart_rx_i;
            rx_sync2 <= rx_sync1;
            rx_valid <= 1'b0;
            if (tick16) begin
                case (rx_state)
                    RX_IDLE: begin
                        if (!rx_sync2) begin
                            rx_state <= RX_START;
                            rx_cnt   <= '0;
                        end
                    end
                    RX_START: begin
                        if (rx_cnt == 4'd7) begin  // mid start-bit
                            if (rx_sync2) begin
                                rx_state <= RX_IDLE;  // false start
                            end else begin
                                rx_state <= RX_DATA;
                                rx_cnt   <= '0;
                                rx_bit   <= '0;
                            end
                        end else begin
                            rx_cnt <= rx_cnt + 1'b1;
                        end
                    end
                    RX_DATA: begin
                        if (rx_cnt == 4'd15) begin
                            rx_cnt    <= '0;
                            rx_data[rx_bit] <= rx_sync2;
                            if (rx_bit == 3'd7) begin
                                rx_state <= RX_STOP;
                            end else begin
                                rx_bit <= rx_bit + 1'b1;
                            end
                        end else begin
                            rx_cnt <= rx_cnt + 1'b1;
                        end
                    end
                    RX_STOP: begin
                        if (rx_cnt == 4'd7) begin
                            rx_state <= RX_IDLE;
                            rx_cnt   <= '0;
                            if (rx_sync2) rx_valid <= 1'b1;
                        end else begin
                            rx_cnt <= rx_cnt + 1'b1;
                        end
                    end
                    default: rx_state <= RX_IDLE;
                endcase
            end
        end
    end

    // RX -> echo pending (single driver for echo_pending/echo_data).
    // Cleared when the TX unit accepts the echo byte.
    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            echo_pending <= 1'b0;
            echo_data    <= 8'h00;
        end else if (rx_valid && !echo_pending) begin
            echo_pending <= 1'b1;
            echo_data    <= rx_data;
        end else if (tx_start && !tx_busy && echo_pending && banner_sent) begin
            echo_pending <= 1'b0;
        end
    end

endmodule
