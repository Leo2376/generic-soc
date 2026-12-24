// Behavioral SPI-mode SD card (SDHC) model for simulation.
// Attaches to the 6-bit sd_gpio bank of tb_generic_soc:
//   bit0 SCK, bit1 CMD (host->card), bit2 DAT0 (card->host),
//   bit3 CS (host), bit4 CD (card, low = inserted), bit5 socket RESET.
// Supports CMD0/8/55/41/58/59/12/17/18/24/25 with SDHC (sector)
// addressing over a 1 MiB internal memory, enough to validate
// gpio-gsoc + spi-gpio + mmc_spi + the SD bank end-to-end in simulation.
`timescale 1ns/1ps

module sd_spi_model (
    inout wire [5:0] sd_io
);

    wire sck   = sd_io[0];
    wire cmd_i = sd_io[1];
    wire cs_n  = sd_io[3];

    // CD: card present (active low per DTB); socket RESET driven by host.
    assign sd_io[4] = 1'b0;
    assign sd_io[5] = 1'bz;

    // Card is alive when socket RESET is high.
    wire pwr = sd_io[5];

    localparam int NCR = 2;             // clocks before first response bit

    // ------------------------------------------------------------------
    // Card state
    // ------------------------------------------------------------------
    logic        hcs        = 1'b0;
    logic        ready      = 1'b0;   // ACMD41 polling finished
    logic        multiread  = 1'b0;
    logic        multiwrite = 1'b0;

    logic [7:0]  mem [0:2048*512-1];  // 1 MiB card

    // ------------------------------------------------------------------
    // Command capture on posedge sck (CS low). Sync on the start bit
    // (0) after at least 8 consecutive idle 1s. Format:
    //   start(0) tx(1) cmd[5:0] arg[31:0] crc[6:0] stop(1)
    // ------------------------------------------------------------------
    logic [47:0] cmd_sr;
    logic [6:0]  cmd_bitcnt;
    logic [3:0]  idle_ones;
    logic        cmd_now;
    logic [31:0] sck_cnt = 0;

    always_ff @(posedge sck or negedge pwr) begin
        if (!pwr) begin
            cmd_bitcnt <= '0;
            idle_ones  <= '0;
            cmd_now    <= 1'b0;
        end else if (cs_n) begin
            cmd_bitcnt <= '0;
            idle_ones  <= '0;
            cmd_now    <= 1'b0;
            sck_cnt <= sck_cnt + 1;
            cmd_bitcnt <= '0;
            idle_ones  <= '0;
            cmd_now    <= 1'b0;
        end else begin
            cmd_now <= 1'b0;
            if (idle_ones < 4'd8)
                idle_ones <= idle_ones + (cmd_i ? 4'd1 : 4'd0);
            else if (cmd_bitcnt == 0 && !cmd_i) begin
                cmd_sr    <= {cmd_sr[46:0], 1'b0};        // start bit
                cmd_bitcnt <= 7'd1;
            end else if (cmd_bitcnt != 0) begin
                cmd_sr     <= {cmd_sr[46:0], cmd_i};
                cmd_bitcnt <= cmd_bitcnt + 7'd1;
                if (cmd_bitcnt == 7'd47)
                    cmd_now <= 1'b1;                      // 48th bit captured
            end
        end
    end

    wire [5:0]  cmd_idx = cmd_sr[45:40];
    wire [31:0] cmd_arg = cmd_sr[39:8];

    // ------------------------------------------------------------------
    // Write capture (host -> card) on posedge sck
    // ------------------------------------------------------------------
    typedef enum logic [1:0] {RX_IDLE, RX_DATA, RX_CRC} rx_e;
    rx_e         rx_state = RX_IDLE;
    logic [31:0] rx_sector;
    logic [9:0]  rx_byte;
    logic [2:0]  rx_bit;
    logic [2:0]  rx_token_ones;
    logic [7:0]  rx_shift;

    // ------------------------------------------------------------------
    // Response + read data phase (card -> host) on negedge sck
    // ------------------------------------------------------------------
    typedef enum logic [2:0] {TX_IDLE, TX_RESP, TX_TOKEN, TX_DATA, TX_CRC} tx_e;
    tx_e         tx_state = TX_IDLE;
    logic [79:0] resp_sr;
    logic [7:0]  resp_bits;             // bits left in the response
    logic [2:0]  ncr_cnt;
    logic        read_queued;           // a read data phase follows the R1
    logic [31:0] tx_sector;
    logic [9:0]  tx_byte;
    logic [2:0]  tx_bit;
    logic [7:0]  tx_byte_val;

    logic dat0_oe = 1'b0, dat0_out = 1'b1;
    assign sd_io[2] = dat0_oe ? dat0_out : 1'bz;

    // ---- posedge sck: decode commands, capture write data -------------
    always_ff @(posedge sck or negedge pwr) begin
        if (!pwr) begin
            hcs        <= 1'b0;
            ready      <= 1'b0;
            multiread  <= 1'b0;
            multiwrite <= 1'b0;
            rx_state   <= RX_IDLE;
        end else begin
            // ---- write-data capture ----
            if (!cs_n && rx_state == RX_IDLE) begin
                // hunt for the data token (0xFE single / 0xFC multi):
                // seven 1s then a 0
                if (cmd_i == 1'b0) begin
                    if (rx_token_ones == 3'd6) begin
                        rx_state      <= RX_DATA;
                        rx_byte       <= 10'd0;
                        rx_bit        <= 3'd0;
                        rx_token_ones <= 3'd0;
                    end else begin
                        rx_token_ones <= 3'd0;
                    end
                end else begin
                    rx_token_ones <= rx_token_ones + 3'd1;
                end
            end else if (!cs_n && rx_state == RX_DATA) begin
                rx_shift <= {rx_shift[6:0], cmd_i};
                if (rx_bit == 3'd7) begin
                    mem[rx_sector*512 + rx_byte] <= {rx_shift[6:0], cmd_i};
                    if (rx_byte == 10'd511)
                        rx_state <= RX_CRC;
                    else
                        rx_byte <= rx_byte + 10'd1;
                end
                rx_bit <= rx_bit + 3'd1;
            end else if (rx_state == RX_CRC) begin
                if (!cs_n && rx_bit != 3'd7) begin
                    rx_bit <= rx_bit + 3'd1;
                end else begin
                    rx_state <= RX_IDLE;  // CRC done; DAT0 released = ready
                end
            end

            // ---- command decode ----
            if (cmd_now) begin
                $display("[SDM] t=%0t CMD%0d arg=%08h cs=%b (sck#%0d)",
                         $time, cmd_idx, cmd_arg, cs_n, sck_cnt);
                case (cmd_idx)
                    6'd0: begin // GO_IDLE_STATE -> enter SPI mode
                        ready      <= 1'b0;
                        multiread  <= 1'b0;
                        multiwrite <= 1'b0;
                        resp_sr[79:72] <= 8'h01;
                        resp_bits  <= 8'd8;
                    end
                    6'd8: begin // SEND_IF_COND -> R7 echo
                        resp_sr[79:72] <= 8'h01;
                        resp_sr[71:40] <= cmd_arg;
                        resp_bits  <= 8'd40;
                    end
                    6'd55: begin // APP_CMD
                        resp_sr[79:72] <= 8'h01;
                        resp_bits  <= 8'd8;
                    end
                    6'd41: begin // SD_SEND_OP_COND
                        hcs <= cmd_arg[30];
                        if (ready) begin
                            resp_sr[79:72] <= 8'h00;
                        end else begin
                            resp_sr[79:72] <= 8'h01; // busy for one poll
                            ready <= 1'b1;
                        end
                        resp_bits <= 8'd8;
                    end
                    6'd58: begin // READ_OCR -> R3 (powered up, SDHC)
                        resp_sr[79:72] <= 8'h00;
                        resp_sr[71:64] <= 8'hC0;      // 0x40 | CCS
                        resp_sr[63:40] <= 24'hFF8000;
                        resp_bits  <= 8'd40;
                    end
                    6'd12: begin // STOP_TRANSMISSION
                        multiread  <= 1'b0;
                        multiwrite <= 1'b0;
                        resp_sr[79:72] <= 8'h00;
                        resp_bits  <= 8'd8;
                    end
                    6'd17, 6'd18: begin // READ_SINGLE / READ_MULTIPLE
                        tx_sector   <= cmd_arg;       // SDHC: sector address
                        multiread   <= (cmd_idx == 6'd18);
                        read_queued <= 1'b1;
                        resp_sr[79:72] <= 8'h00;
                        resp_bits  <= 8'd8;
                    end
                    6'd24, 6'd25: begin // WRITE_SINGLE / WRITE_MULTIPLE
                        rx_sector  <= cmd_arg;        // SDHC: sector address
                        multiwrite <= (cmd_idx == 6'd25);
                        resp_sr[79:72] <= 8'h00;
                        resp_bits  <= 8'd8;
                    end
                    default: begin
                        resp_sr[79:72] <= 8'h04;      // illegal command
                        resp_bits  <= 8'd8;
                    end
                endcase
            end
        end
    end

    // ---- negedge sck: single DAT0 output driver ------------------------
    always_ff @(negedge sck or negedge pwr) begin
        if (!pwr) begin
            dat0_oe  <= 1'b0;
            dat0_out <= 1'b1;
            tx_state <= TX_IDLE;
            ncr_cnt  <= '0;
        end else begin
            case (tx_state)
                TX_IDLE: begin
                    dat0_oe <= 1'b0;
                    if (resp_bits != 0 && !cs_n) begin
                        tx_state <= TX_RESP;
                        ncr_cnt  <= '0;
                    end
                end
                TX_RESP: begin
                    if (ncr_cnt < NCR[2:0]) begin
                        ncr_cnt <= ncr_cnt + 3'd1;
                    end else begin
                        dat0_oe  <= 1'b1;
                        dat0_out <= resp_sr[79];
                        resp_sr  <= {resp_sr[78:0], 1'b1};
                        resp_bits <= resp_bits - 8'd1;
                        if (resp_bits == 8'd1) begin
                            // response complete: read data follows?
                            if (read_queued) begin
                                read_queued <= 1'b0;
                                tx_state    <= TX_TOKEN;
                                tx_byte     <= 10'd0;
                                tx_bit      <= 3'd0;
                                tx_byte_val <= 8'hFE;
                            end else begin
                                tx_state <= TX_IDLE;
                                dat0_oe  <= 1'b0;
                            end
                        end
                    end
                end
                TX_TOKEN: begin
                    dat0_out <= tx_byte_val[7 - tx_bit];
                    if (tx_bit == 3'd7) begin
                        tx_bit      <= 3'd0;
                        tx_byte_val <= mem[tx_sector*512];
                        tx_state    <= TX_DATA;
                    end else begin
                        tx_bit <= tx_bit + 3'd1;
                    end
                end
                TX_DATA: begin
                    dat0_out <= tx_byte_val[7 - tx_bit];
                    if (tx_bit == 3'd7) begin
                        tx_bit <= 3'd0;
                        if (tx_byte == 10'd511) begin
                            tx_state <= TX_CRC;
                            tx_byte  <= 10'd0;
                        end else begin
                            tx_byte     <= tx_byte + 10'd1;
                            tx_byte_val <= mem[tx_sector*512 + tx_byte + 1];
                        end
                    end else begin
                        tx_bit <= tx_bit + 3'd1;
                    end
                end
                TX_CRC: begin
                    dat0_out <= 1'b1; // CRC16 = 0xFFFF
                    if (tx_bit == 3'd7) begin
                        tx_bit <= 3'd0;
                        if (tx_byte == 10'd1) begin
                            if (multiread) begin
                                tx_sector   <= tx_sector + 1;
                                tx_byte     <= 10'd0;
                                tx_byte_val <= 8'hFE;
                                tx_state    <= TX_TOKEN;
                            end else begin
                                tx_state <= TX_IDLE;
                                dat0_oe  <= 1'b0;
                            end
                        end else begin
                            tx_byte <= tx_byte + 10'd1;
                        end
                    end else begin
                        tx_bit <= tx_bit + 3'd1;
                    end
                end
                default: begin
                    tx_state <= TX_IDLE;
                    dat0_oe  <= 1'b0;
                end
            endcase
        end
    end

endmodule
