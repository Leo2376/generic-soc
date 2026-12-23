// Standalone SD-card bring-up instrument (no SoC, no CPU).
// Every ~1.5 s: prints "R" + 16 hex chars (8 raw response bytes sampled
// during/after CMD0), then " D?" " C?" " K?" pad levels, then CRLF.
// Sequence per round: 80 clocks CS-high -> CS low -> CMD0 (40 00 00 00 00 95)
// -> 64 response clocks sampling DAT0 -> CS high, report, idle.
// UART 115200-8N1 on D4. Host python decodes: R1 = first byte != 0xFF.
`timescale 1ns/1ps

module top_sdtest (
    input  wire clk100,
    input  wire cpu_resetn,
    output wire sd_sck,          // B1
    inout  wire sd_cmd,          // C1
    inout  wire sd_dat0,         // C2
    inout  wire sd_dat3,         // D2  (CS)
    inout  wire sd_cd,           // A1
    inout  wire sd_reset,        // E2
    input  wire uart_rx,         // C4
    output wire uart_tx          // D4
);

    assign sd_reset = 1'b1;                    // socket powered

    // SCK: 100 MHz / 512 ≈ 195 kHz, idle high
    reg [8:0] sckdiv = 0;
    always @(posedge clk100) sckdiv <= sckdiv + 1;
    wire sck_en = (sckdiv == 9'd511);
    reg sck_r = 1'b1;
    always @(posedge clk100) if (sck_en) sck_r <= ~sck_r;
    assign sd_sck = sck_r;
    wire sck_fall = sck_en &  sck_r;
    wire sck_rise = sck_en & ~sck_r;

    wire dat0_v = sd_dat0;
    wire cmd_v  = sd_cmd;
    wire cd_v   = sd_cd;

    // CMD line driven only during the command phase
    reg  cmd_oe  = 1'b0;
    reg  cmd_out = 1'b1;
    assign sd_cmd  = cmd_oe ? cmd_out : 1'bz;
    reg  cs_low = 1'b0;
    assign sd_dat3 = cs_low ? 1'b0 : 1'b1;    // CS active low

    localparam [3:0]
        S_INIT80  = 4'd0,
        S_CMD     = 4'd1,
        S_RESP    = 4'd2,
        S_PADLINE = 4'd3,
        S_GAP     = 4'd4;

    reg [3:0]  state = S_INIT80;
    reg [7:0]  cnt;
    reg [5:0]  rcnt;
    reg [47:0] cmd_sr;
    reg [63:0] resp64;

    wire [47:0] CMD0 = {8'h40, 32'h00000000, 8'h95};

    always @(posedge clk100) begin
        if (sck_fall) begin
            case (state)
                S_INIT80: begin
                    cmd_oe <= 1'b0;
                    if (cnt == 8'd79) begin
                        cnt <= 0; state <= S_CMD;
                        cmd_sr <= CMD0; cmd_oe <= 1'b1; cs_low <= 1'b1;
                    end else cnt <= cnt + 1;
                end
                S_CMD: begin
                    cmd_out <= cmd_sr[47];
                    cmd_sr  <= {cmd_sr[46:0], 1'b1};
                    if (cnt == 6'd47) begin
                        cnt <= 0; state <= S_RESP; rcnt <= 0;
                    end else cnt <= cnt + 1;
                end
                S_RESP: begin
                    if (rcnt == 6'd63) begin
                        state <= S_PADLINE;
                        cmd_oe <= 1'b0; cs_low <= 1'b0;
                    end else rcnt <= rcnt + 1;
                end
                S_PADLINE: begin
                    if (uart_done) state <= S_GAP;
                end
                S_GAP: begin
                    if (cnt == 8'd20) begin
                        cnt <= 0; state <= S_INIT80;
                    end else cnt <= cnt + 1;
                end
            endcase
        end
    end

    // sample DAT0 on every SCK rise during RESP (64 bits, first sample = MSB)
    always @(posedge clk100) begin
        if (state == S_RESP && sck_rise)
            resp64 <= {resp64[62:0], dat0_v};
    end

    // ------------------------------------------------------------------
    // Report: "R" hhhhhhhhhhhhhhhh " D" x " C" x " K" x CRLF  = 26 bytes
    // ------------------------------------------------------------------
    function [7:0] hexc(input [3:0] n);
        hexc = (n < 10) ? (8'h30 + n) : (8'h41 + n - 10);
    endfunction

    reg [207:0] msg;   // 26 bytes
    always @(*) begin
        msg = {8'h52,
               hexc(resp64[63:60]), hexc(resp64[59:56]),
               hexc(resp64[55:52]), hexc(resp64[51:48]),
               hexc(resp64[47:44]), hexc(resp64[43:40]),
               hexc(resp64[39:36]), hexc(resp64[35:32]),
               hexc(resp64[31:28]), hexc(resp64[27:24]),
               hexc(resp64[23:20]), hexc(resp64[19:16]),
               hexc(resp64[15:12]), hexc(resp64[11:8]),
               hexc(resp64[7:4]),   hexc(resp64[3:0]),
               8'h20, 8'h44, hexc({7'b0, dat0_v}),
               8'h20, 8'h43, hexc({7'b0, cmd_v}),
               8'h20, 8'h4B, hexc({7'b0, cd_v}),
               8'h0D, 8'h0A};
    end

    // 115200-8N1 TX: start, data LSB..MSB, stop — one byte at a time
    localparam int BIT_CYC = 868;
    reg [4:0]  ubyte;      // 0..26
    reg [3:0]  ubit;
    reg [9:0]  cyc;
    reg [9:0]  sh;
    reg        active = 0;
    reg        uart_done = 0;

    always @(posedge clk100) begin
        if (state != S_PADLINE) uart_done <= 0;
        if (!active) begin
            if (state == S_PADLINE) begin
                if (ubyte == 26) begin
                    ubyte <= 0;
                    uart_done <= 1;
                end else begin
                    sh     <= {1'b1, msg[ubyte*8 +: 8], 1'b0};
                    active <= 1;
                    ubit   <= 0;
                    cyc    <= 0;
                end
            end
        end else if (cyc == BIT_CYC-1) begin
            cyc <= 0;
            sh  <= {1'b1, sh[9:1]};
            if (ubit == 10) begin
                active <= 0;
                ubyte  <= ubyte + 1;
            end else ubit <= ubit + 1;
        end else cyc <= cyc + 1;
    end

    assign uart_tx = active ? sh[0] : 1'b1;

endmodule
