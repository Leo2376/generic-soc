// Diagnostic top for the AXAU15 UART pin question (not the main test).
//
// TX: streams 0x55 ('U') continuously at 115200 8N1. If the host sees a
//     steady stream of 'U', the TX pin + baud generator are correct.
// RX: raw 2-flop synchronizer only; LED2 = !rx_sync2, so LED2 lights
//     whenever the RX pin goes low. Send bytes from the host and watch
//     LED2 blink -> the RX pin sees data.
// Pins: ORIGINAL assignment (RX A12 / TX A13) from manual §3.5.
module top_axau15_diag (
    input  logic sys_clk_p,
    input  logic sys_clk_n,

    input  logic uart_rx_i,
    output logic uart_tx_o,

    input  logic key1_i,
    input  logic key2_i,

    output logic led1_o,
    output logic led2_o
);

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

    localparam POR_CYCLES = 100_000;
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

    // LED1: 1 Hz blink (sanity).
    // LED2: KEY1 released -> tick16 heartbeat (~14.5 Hz, proves the baud
    //       tick generator pulses); KEY1 pressed -> RX pin mirror (low = on).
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

    logic rx_sync1, rx_sync2;
    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            rx_sync1 <= 1'b1;
            rx_sync2 <= 1'b1;
        end else begin
            rx_sync1 <= uart_rx_i;
            rx_sync2 <= rx_sync1;
        end
    end
    // 16x baud tick, Bresenham from 50 MHz.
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

    // tick16 heartbeat: toggle every 256 ticks (~14.5 Hz) to prove tick16.
    logic [7:0] hb_cnt;
    logic       hb;
    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            hb_cnt <= '0;
            hb     <= 1'b0;
        end else if (tick16) begin
            if (hb_cnt == 8'd255) begin
                hb_cnt <= '0;
                hb     <= ~hb;
            end else begin
                hb_cnt <= hb_cnt + 1'b1;
            end
        end
    end

    // LED2 mux: KEY1 released -> tick16 heartbeat; pressed -> RX mirror.
    assign led2_o = key1_i ? hb : ~rx_sync2;

    // TX: continuous 0x55 frame {stop, d7..d0, start}, back-to-back.
    logic [9:0] tx_shift;
    logic [3:0] tx_cnt;
    logic [3:0] tx_bit;
    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            tx_shift  <= 10'b1010101010;  // 0x55, bit0 = start
            tx_cnt    <= '0;
            tx_bit    <= '0;
            uart_tx_o <= 1'b0;
        end else if (tick16) begin
            if (tx_cnt == 4'd15) begin
                tx_cnt <= '0;
                if (tx_bit == 4'd9) begin
                    tx_bit   <= '0;
                    tx_shift <= 10'b1010101010;
                    uart_tx_o <= 1'b0;   // next frame's start bit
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

endmodule
