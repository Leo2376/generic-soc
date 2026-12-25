// FPGA top for Alinx AXAU15 (XCAU15P-2FFVB676I) — DDR4 MIG bring-up test.
//
// Validates the new Vivado 2025.2 `ddr4` v2.2 MIG (the mig_ultra successor)
// on the board's single 16-bit MT40A512M16LY-062EIT (BANK66), configured as
// the -075 timing model at 1200 MT/s, AXI 128-bit, ui_clk 300 MHz.
//   * sys_clk_p/n (T24/U24, 200 MHz LVDS) feed both the MIG's internal
//     clocking and a clk_wiz -> 50 MHz logic clock (double IBUFDS OK).
//   * Test FSM (ui_clk domain): wait init_calib_complete, then write+read
//     back 1 KiB at two regions (0x00000000 and 0x01000000) with a per-beat
//     pattern, comparing on the fly.
//   * Result reported over UART (banner, then "MIG PASS"/"MIG FAIL") and on
//     LED1 (calibration) / LED2 (pass).
//   * UART echo 115200 8N1 on CP2102GM (RX A12 / TX A13, BANK86, 3.3 V).
module top_axau15_migtest (
    input  logic sys_clk_p,   // 200 MHz differential, BANK65 MRCC T24/U24
    input  logic sys_clk_n,   // U24

    input  logic uart_rx_i,   // CP2102 TX -> FPGA, BANK86 A12 (3.3 V)
    output logic uart_tx_o,   // FPGA -> CP2102 RX, BANK86 A13 (3.3 V)

    input  logic key1_i,      // active-low, BANK65 N26 (1.8 V, unused)
    input  logic key2_i,      // active-low, BANK65 AA23 (1.8 V, unused)

    output logic led1_o,      // BANK65 W21 (1.8 V): calibration done
    output logic led2_o,      // BANK64 AC16 (1.8 V): test pass

    // DDR4 memory interface (BANK66), constrained in axau15_migtest.xdc.
    // adr[16:14] are the DDR4 command pins: adr[16]=RAS_B, adr[15]=CAS_B,
    // adr[14]=WE_B (DDR4 A14/A15/A16 encoding).
    output logic [16:0] ddr4_adr,
    output logic [1:0]  ddr4_ba,
    output logic [0:0]  ddr4_cke,
    output logic [0:0]  ddr4_cs_n,
    inout  wire  [1:0]  ddr4_dm_dbi_n,
    inout  wire  [15:0] ddr4_dq,
    inout  wire  [1:0]  ddr4_dqs_c,
    inout  wire  [1:0]  ddr4_dqs_t,
    output logic [0:0]  ddr4_odt,
    output logic [0:0]  ddr4_bg,
    output logic        ddr4_reset_n,
    output logic        ddr4_act_n,
    output logic [0:0]  ddr4_ck_c,
    output logic [0:0]  ddr4_ck_t
);

    // ------------------------------------------------------------------
    // 200 MHz -> clk_wiz (MMCM, PRIM_IN_FREQ=200) -> 50 MHz logic clk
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

    // Power-on reset: released ~2 ms after MMCM lock. sys_rst (MIG) is
    // active HIGH, asserted while rst_n is low.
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
    // DDR4 MIG (ddr4 v2.2, AXI 128-bit, 1200 MT/s)
    // ------------------------------------------------------------------
    logic        mig_ui_clk;
    logic        mig_ui_rst;        // active high, ui_clk domain
    logic        calib_done;

    logic [29:0] mig_awaddr, mig_araddr;
    logic [7:0]  mig_awlen, mig_arlen;
    logic [2:0]  mig_awsize, mig_arsize;
    logic [1:0]  mig_awburst, mig_arburst, mig_bresp, mig_rresp;
    logic        mig_awlock, mig_arlock;
    logic [3:0]  mig_awcache, mig_arcache;
    logic [2:0]  mig_awprot, mig_arprot;
    logic [3:0]  mig_awqos, mig_arqos;
    logic        mig_awvalid, mig_awready;
    logic        mig_wvalid, mig_wready;
    logic        mig_bvalid, mig_bready;
    logic        mig_arvalid, mig_arready;
    logic        mig_rvalid, mig_rready;
    logic        mig_wlast, mig_rlast;
    logic [127:0] mig_wdata, mig_rdata;
    logic [15:0]  mig_wstrb;

    ddr4_mig u_ddr4_mig (
        .c0_sys_clk_i (clk_ibuf),        // System_Clock = No Buffer: feed the
                                         // already-buffered 200 MHz clock
        .sys_rst      (!rst_n),          // active HIGH
        .c0_init_calib_complete (calib_done),
        .dbg_clk (), .dbg_bus (),

        .c0_ddr4_adr      (ddr4_adr),
        .c0_ddr4_ba       (ddr4_ba),
        .c0_ddr4_cke      (ddr4_cke),
        .c0_ddr4_cs_n     (ddr4_cs_n),
        .c0_ddr4_dm_dbi_n (ddr4_dm_dbi_n),
        .c0_ddr4_dq       (ddr4_dq),
        .c0_ddr4_dqs_c    (ddr4_dqs_c),
        .c0_ddr4_dqs_t    (ddr4_dqs_t),
        .c0_ddr4_odt      (ddr4_odt),
        .c0_ddr4_bg       (ddr4_bg),
        .c0_ddr4_reset_n  (ddr4_reset_n),
        .c0_ddr4_act_n    (ddr4_act_n),
        .c0_ddr4_ck_c     (ddr4_ck_c),
        .c0_ddr4_ck_t     (ddr4_ck_t),

        .c0_ddr4_ui_clk         (mig_ui_clk),
        .c0_ddr4_ui_clk_sync_rst(mig_ui_rst),
        .c0_ddr4_aresetn        (~mig_ui_rst),

        .c0_ddr4_s_axi_awid    (4'b0),
        .c0_ddr4_s_axi_awaddr  (mig_awaddr),
        .c0_ddr4_s_axi_awlen   (mig_awlen),
        .c0_ddr4_s_axi_awsize  (mig_awsize),
        .c0_ddr4_s_axi_awburst (mig_awburst),
        .c0_ddr4_s_axi_awlock  (mig_awlock),
        .c0_ddr4_s_axi_awcache (mig_awcache),
        .c0_ddr4_s_axi_awprot  (mig_awprot),
        .c0_ddr4_s_axi_awqos   (mig_awqos),
        .c0_ddr4_s_axi_awvalid (mig_awvalid),
        .c0_ddr4_s_axi_awready (mig_awready),
        .c0_ddr4_s_axi_wdata   (mig_wdata),
        .c0_ddr4_s_axi_wstrb   (mig_wstrb),
        .c0_ddr4_s_axi_wlast   (mig_wlast),
        .c0_ddr4_s_axi_wvalid  (mig_wvalid),
        .c0_ddr4_s_axi_wready  (mig_wready),
        .c0_ddr4_s_axi_bid     (),
        .c0_ddr4_s_axi_bresp   (mig_bresp),
        .c0_ddr4_s_axi_bvalid  (mig_bvalid),
        .c0_ddr4_s_axi_bready  (mig_bready),
        .c0_ddr4_s_axi_arid    (4'b0),
        .c0_ddr4_s_axi_araddr  (mig_araddr),
        .c0_ddr4_s_axi_arlen   (mig_arlen),
        .c0_ddr4_s_axi_arsize  (mig_arsize),
        .c0_ddr4_s_axi_arburst (mig_arburst),
        .c0_ddr4_s_axi_arlock  (mig_arlock),
        .c0_ddr4_s_axi_arcache (mig_arcache),
        .c0_ddr4_s_axi_arprot  (mig_arprot),
        .c0_ddr4_s_axi_arqos   (mig_arqos),
        .c0_ddr4_s_axi_arvalid (mig_arvalid),
        .c0_ddr4_s_axi_arready (mig_arready),
        .c0_ddr4_s_axi_rid     (),
        .c0_ddr4_s_axi_rdata   (mig_rdata),
        .c0_ddr4_s_axi_rresp   (mig_rresp),
        .c0_ddr4_s_axi_rlast   (mig_rlast),
        .c0_ddr4_s_axi_rvalid  (mig_rvalid),
        .c0_ddr4_s_axi_rready  (mig_rready)
    );

    // ------------------------------------------------------------------
    // AXI test FSM (ui_clk domain): 2 regions x 1 KiB write + read-back.
    // Pattern per 128-bit beat: {4{32'hC0DE_0000 | beat_idx}}.
    // ------------------------------------------------------------------
    localparam int BURST_BEATS = 64;
    localparam logic [29:0] REGION_BASE [0:1] = '{30'h0000_0000, 30'h0100_0000};

    typedef enum logic [3:0] {
        T_IDLE, T_WAIT_CAL, T_WR_AW, T_WR_W, T_WR_B,
        T_RD_AR, T_RD_R, T_DONE
    } test_state_e;
    test_state_e tstate;
    logic [1:0]  region_idx;
    logic [5:0]  beat_idx;
    logic [15:0] error_cnt;
    logic        test_done_r, test_pass_r;
    logic [1:0]  first_err_region;
    logic [5:0]  first_err_beat;
    logic [127:0] first_err_got;
    logic [127:0] first_err_exp;
    logic        first_err_valid;

    function automatic logic [127:0] expected_beat(input logic [5:0] idx);
        expected_beat = {4{32'hC0DE_0000 | {26'b0, idx}}};
    endfunction

    // Write data follows beat_idx combinationally; wstrb is full when valid.
    assign mig_wdata = expected_beat(beat_idx);
    assign mig_wstrb = 16'hFFFF;

    always_ff @(posedge mig_ui_clk or posedge mig_ui_rst) begin
        if (mig_ui_rst) begin
            tstate      <= T_IDLE;
            region_idx  <= '0;
            beat_idx    <= '0;
            error_cnt   <= '0;
            test_done_r <= 1'b0;
            test_pass_r <= 1'b0;
            first_err_region <= '0;
            first_err_beat   <= '0;
            first_err_got    <= '0;
            first_err_exp    <= '0;
            first_err_valid  <= 1'b0;
            mig_awaddr <= '0; mig_awlen <= '0; mig_awsize <= '0;
            mig_awburst <= '0; mig_awlock <= '0; mig_awcache <= '0;
            mig_awprot <= '0; mig_awqos <= '0; mig_awvalid <= 1'b0;
            mig_wlast <= 1'b0;
            mig_wvalid <= 1'b0; mig_bready <= 1'b0;
            mig_araddr <= '0; mig_arlen <= '0; mig_arsize <= '0;
            mig_arburst <= '0; mig_arlock <= '0; mig_arcache <= '0;
            mig_arprot <= '0; mig_arqos <= '0; mig_arvalid <= 1'b0;
            mig_rready <= 1'b0;
        end else begin
            // Defaults: deassert valids after their handshake.
            if (mig_awvalid && mig_awready) mig_awvalid <= 1'b0;
            if (mig_wvalid && mig_wready) begin
                mig_wvalid <= 1'b0;
                mig_wlast  <= 1'b0;
            end
            if (mig_bready && mig_bvalid) mig_bready <= 1'b0;
            if (mig_arvalid && mig_arready) mig_arvalid <= 1'b0;
            if (mig_rvalid && mig_rready) mig_rready <= 1'b0;

            case (tstate)
                T_IDLE: tstate <= T_WAIT_CAL;
                T_WAIT_CAL: if (calib_done) tstate <= T_WR_AW;

                T_WR_AW: begin
                    mig_awaddr  <= REGION_BASE[region_idx];
                    mig_awlen   <= 8'(BURST_BEATS - 1);
                    mig_awsize  <= 3'd4;      // 16 bytes/beat
                    mig_awburst <= 2'b01;     // INCR
                    mig_awlock  <= 1'b0;
                    mig_awcache <= 4'b0;
                    mig_awprot  <= 3'b0;
                    mig_awqos   <= 4'b0;
                    mig_awvalid <= 1'b1;
                    tstate      <= T_WR_W;
                end
                T_WR_W: begin
                    // mig_wdata/mig_wstrb are combinational from beat_idx
                    // (see below) so the handshake always captures the
                    // current beat's pattern.
                    mig_wvalid <= 1'b1;
                    mig_wlast  <= (beat_idx == BURST_BEATS - 1);
                    if (mig_wvalid && mig_wready) begin
                        if (beat_idx == BURST_BEATS - 1) begin
                            mig_wvalid <= 1'b0;
                            mig_wlast  <= 1'b0;
                            beat_idx   <= '0;
                            mig_bready <= 1'b1;
                            tstate <= T_WR_B;
                        end else begin
                            beat_idx <= beat_idx + 1'b1;
                        end
                    end
                end
                T_WR_B: begin
                    if (mig_bvalid && mig_bready)
                        tstate <= T_RD_AR;
                end

                T_RD_AR: begin
                    mig_araddr  <= REGION_BASE[region_idx];
                    mig_arlen   <= 8'(BURST_BEATS - 1);
                    mig_arsize  <= 3'd4;
                    mig_arburst <= 2'b01;
                    mig_arlock  <= 1'b0;
                    mig_arcache <= 4'b0;
                    mig_arprot  <= 3'b0;
                    mig_arqos   <= 4'b0;
                    mig_arvalid <= 1'b1;
                    tstate      <= T_RD_R;
                end
                T_RD_R: begin
                    mig_rready <= 1'b1;
                    if (mig_rvalid && mig_rready) begin
                        if (mig_rdata !== expected_beat(beat_idx)) begin
                            error_cnt <= error_cnt + 1'b1;
                            if (!first_err_valid) begin
                                first_err_valid  <= 1'b1;
                                first_err_region <= region_idx;
                                first_err_beat   <= beat_idx;
                                first_err_got    <= mig_rdata;
                                first_err_exp    <= expected_beat(beat_idx);
                            end
                        end
                        if (beat_idx == BURST_BEATS - 1) begin
                            beat_idx <= '0;
                            if (region_idx == 2'd1) begin
                                test_done_r <= 1'b1;
                                // Account for this (last) beat's error too.
                                test_pass_r <= (error_cnt == 0) &&
                                               (mig_rdata === expected_beat(beat_idx));
                                tstate <= T_DONE;
                            end else begin
                                region_idx <= region_idx + 1'b1;
                                tstate <= T_WR_AW;
                            end
                        end else begin
                            beat_idx <= beat_idx + 1'b1;
                        end
                    end
                end
                T_DONE: tstate <= T_DONE;
                default: tstate <= T_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // Synchronize status into the 50 MHz domain (LEDs + UART report)
    // ------------------------------------------------------------------
    logic calib_done_s1, calib_done_s2;
    logic test_done_s1, test_done_s2;
    logic test_pass_s1, test_pass_s2;
    logic [15:0] error_cnt_s1, error_cnt_s2;
    logic [5:0]  first_err_beat_s1, first_err_beat_s2;
    logic        first_err_valid_s1, first_err_valid_s2;
    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            calib_done_s1 <= 1'b0; calib_done_s2 <= 1'b0;
            test_done_s1  <= 1'b0; test_done_s2  <= 1'b0;
            test_pass_s1  <= 1'b0; test_pass_s2  <= 1'b0;
            error_cnt_s1  <= '0;   error_cnt_s2  <= '0;
            first_err_beat_s1 <= '0; first_err_beat_s2 <= '0;
            first_err_valid_s1 <= 1'b0; first_err_valid_s2 <= 1'b0;
        end else begin
            calib_done_s1 <= calib_done;   calib_done_s2 <= calib_done_s1;
            test_done_s1  <= test_done_r;  test_done_s2  <= test_done_s1;
            test_pass_s1  <= test_pass_r;  test_pass_s2  <= test_pass_s1;
            error_cnt_s1  <= error_cnt;    error_cnt_s2  <= error_cnt_s1;
            first_err_beat_s1 <= first_err_beat;
            first_err_beat_s2 <= first_err_beat_s1;
            first_err_valid_s1 <= first_err_valid;
            first_err_valid_s2 <= first_err_valid_s1;
        end
    end
    assign led1_o = calib_done_s2;
    assign led2_o = test_done_s2 && test_pass_s2;

    // ------------------------------------------------------------------
    // UART 115200 8N1, 16x oversampling, Bresenham baud tick from 50 MHz.
    // Message phases: 0=banner, 1=result (once test_done_s2), 2=echo only.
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

    logic        tx_busy;
    logic [9:0]  tx_shift;    // {stop, d7..d0, start}
    logic [3:0]  tx_cnt;
    logic [3:0]  tx_bit;

    logic        rx_sync1, rx_sync2;
    logic [7:0]  rx_data;
    logic        rx_valid;
    typedef enum logic [2:0] {RX_IDLE, RX_START, RX_DATA, RX_STOP} rx_state_e;
    rx_state_e   rx_state;
    logic [3:0]  rx_cnt;
    logic [2:0]  rx_bit;

    logic        echo_pending;
    logic [7:0]  echo_data;

    localparam int BANNER_LEN = 17;  // "AXAU15 MIG test\r\n"
    localparam int RESULT_LEN = 10;  // "MIG PASS\r\n" / "MIG FAIL\r\n"
    localparam int ERR_LEN    = 13;  // "ERR nnnn bb\r\n" (count hex, beat)
    logic [1:0]  msg_kind;           // 0 banner, 1 result, 2 err detail, 3 echo-only
    logic [4:0]  msg_idx;
    logic        msg_req;

    function automatic logic [7:0] hex_digit(input logic [3:0] nib);
        case (nib)
            4'h0: hex_digit = "0"; 4'h1: hex_digit = "1";
            4'h2: hex_digit = "2"; 4'h3: hex_digit = "3";
            4'h4: hex_digit = "4"; 4'h5: hex_digit = "5";
            4'h6: hex_digit = "6"; 4'h7: hex_digit = "7";
            4'h8: hex_digit = "8"; 4'h9: hex_digit = "9";
            4'ha: hex_digit = "a"; 4'hb: hex_digit = "b";
            4'hc: hex_digit = "c"; 4'hd: hex_digit = "d";
            4'he: hex_digit = "e"; default: hex_digit = "f";
        endcase
    endfunction

    function automatic int msg_len(input logic [1:0] kind);
        case (kind)
            2'd0: msg_len = BANNER_LEN;
            2'd1: msg_len = RESULT_LEN;
            default: msg_len = ERR_LEN;
        endcase
    endfunction

    function automatic logic [7:0] msg_byte(input logic [1:0] kind,
                                            input logic [4:0] idx,
                                            input logic pass);
        case (kind)
            2'd0: begin  // banner
                case (idx)
                    5'd0:  msg_byte = "A";
                    5'd1:  msg_byte = "X";
                    5'd2:  msg_byte = "A";
                    5'd3:  msg_byte = "U";
                    5'd4:  msg_byte = "1";
                    5'd5:  msg_byte = "5";
                    5'd6:  msg_byte = " ";
                    5'd7:  msg_byte = "M";
                    5'd8:  msg_byte = "I";
                    5'd9:  msg_byte = "G";
                    5'd10: msg_byte = " ";
                    5'd11: msg_byte = "t";
                    5'd12: msg_byte = "e";
                    5'd13: msg_byte = "s";
                    5'd14: msg_byte = "t";
                    5'd15: msg_byte = "\r";
                    5'd16: msg_byte = "\n";
                    default: msg_byte = 8'h00;
                endcase
            end
            2'd1: begin  // result
                case (idx)
                    5'd0:  msg_byte = "M";
                    5'd1:  msg_byte = "I";
                    5'd2:  msg_byte = "G";
                    5'd3:  msg_byte = " ";
                    5'd4:  msg_byte = pass ? "P" : "F";
                    5'd5:  msg_byte = pass ? "A" : "A";
                    5'd6:  msg_byte = pass ? "S" : "I";
                    5'd7:  msg_byte = pass ? "S" : "L";
                    5'd8:  msg_byte = "\r";
                    5'd9:  msg_byte = "\n";
                    default: msg_byte = 8'h00;
                endcase
            end
            2'd2: begin  // error detail: "ERR <count hex> <first bad beat>\r\n"
                case (idx)
                    5'd0:  msg_byte = "E";
                    5'd1:  msg_byte = "R";
                    5'd2:  msg_byte = "R";
                    5'd3:  msg_byte = " ";
                    5'd4:  msg_byte = hex_digit(error_cnt_s2[15:12]);
                    5'd5:  msg_byte = hex_digit(error_cnt_s2[11:8]);
                    5'd6:  msg_byte = hex_digit(error_cnt_s2[7:4]);
                    5'd7:  msg_byte = hex_digit(error_cnt_s2[3:0]);
                    5'd8:  msg_byte = " ";
                    5'd9:  msg_byte = hex_digit({2'b0, first_err_beat_s2[5:4]});
                    5'd10: msg_byte = hex_digit(first_err_beat_s2[3:0]);
                    5'd11: msg_byte = "\r";
                    5'd12: msg_byte = "\n";
                    default: msg_byte = 8'h00;
                endcase
            end
            default: msg_byte = 8'h00;
        endcase
    endfunction

    logic        tx_start;
    logic [7:0]  tx_data_in;
    always_comb begin
        tx_start   = 1'b0;
        tx_data_in = 8'h00;
        if (msg_kind != 2'd3 && msg_req) begin
            tx_start   = 1'b1;
            tx_data_in = msg_byte(msg_kind, msg_idx, test_pass_s2);
        end else if (echo_pending) begin
            tx_start   = 1'b1;
            tx_data_in = echo_data;
        end
    end

    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            tx_busy   <= 1'b0;
            tx_shift  <= 10'b1111111111;
            tx_cnt    <= '0;
            tx_bit    <= '0;
            uart_tx_o <= 1'b1;
            msg_kind  <= 2'd0;
            msg_idx   <= '0;
            msg_req   <= 1'b0;
        end else begin
            // Re-arm request whenever idle and a message is pending. The
            // result/detail messages wait for the test to finish.
            if (msg_kind != 2'd3 && !tx_busy &&
                (msg_kind == 2'd0 || test_done_s2))
                msg_req <= 1'b1;

            if (tx_start && !tx_busy) begin
                tx_busy   <= 1'b1;
                tx_shift  <= {1'b1, tx_data_in, 1'b0};
                tx_cnt    <= '0;
                tx_bit    <= '0;
                uart_tx_o <= 1'b0;          // start bit, immediately
                if (msg_kind != 2'd3) begin
                    msg_req <= 1'b0;
                    if (msg_idx == msg_len(msg_kind) - 1) begin
                        msg_kind <= msg_kind + 1'b1;
                        msg_idx  <= '0;
                    end else begin
                        msg_idx <= msg_idx + 1'b1;
                    end
                end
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
                        if (rx_cnt == 4'd7) begin
                            if (rx_sync2) begin
                                rx_state <= RX_IDLE;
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
    always_ff @(posedge clk50 or negedge rst_n) begin
        if (!rst_n) begin
            echo_pending <= 1'b0;
            echo_data    <= 8'h00;
        end else if (rx_valid && !echo_pending) begin
            echo_pending <= 1'b1;
            echo_data    <= rx_data;
        end else if (tx_start && !tx_busy && echo_pending && msg_kind == 2'd3) begin
            echo_pending <= 1'b0;
        end
    end

endmodule
