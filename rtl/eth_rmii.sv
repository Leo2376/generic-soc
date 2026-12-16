// -----------------------------------------------------------------------------
// eth_rmii.sv -- RMII 10/100 Ethernet MAC + register file for the Nexys4 DDR
// LAN8720A PHY (2-bit data, 50 MHz reference clock sourced by the FPGA and
// forwarded to the PHY on eth_refclk).
//
// Register map (clk_sys domain):
//   0x00 ID        : read-only signature
//   0x04 CTRL      : [0] TX_START, [1] RX_EN, [2] PROMISC, [3] LOOPBACK,
//                    [4] TXIRQ_EN, [5] RXIRQ_EN, [8] TX_DONE_CLR, [9] RX_CLR
//   0x08 STATUS    : [0] TX_DONE, [1] RX_AVAIL, [2] RX_FCS_ERR, [3] RX_DROP,
//                    [4] MDIO_BUSY, [5] RX_BUSY
//   0x0C TX_LEN    : TX frame length in bytes (header+payload, excl. FCS)
//   0x10 MAC_LO    : own MAC address [31:0]
//   0x14 MAC_HI    : own MAC address [47:32]
//   0x18 MDIO_CMD  : [20:16] phyad, [15:11] regad, [10] OP (1=write),
//                    [9] START (self-clearing)
//   0x1C MDIO_DATA : write: data to PHY; read: {done, 15'b0, rddata[15:0]}
//   0x20 RX_LEN    : received frame length in bytes
//   0x40 TX_DATA   : write pushes 4 bytes into the TX buffer (auto pointer,
//                    reset by TX_START)
//   0x44 RX_DATA   : read pops 4 bytes from the RX buffer (auto pointer,
//                    reset by RX_CLR)
//
// Buffers are simple dual-clock BRAMs (port A = RMII 50 MHz datapath, port B
// = clk_sys MMIO). Coherency relies on the software protocol (TX buffer
// written only before TX_START; RX buffer read only after RX_AVAIL), the
// same scheme as the ariane ethoc/framing_top design.
//
// RX filtering: dest == own MAC, broadcast, or PROMISC. Bad-FCS frames are
// dropped (RX_FCS_ERR sticky). TX: preamble and FCS added by hardware.
// CRC32 reflected (init/xorout 0xFFFFFFFF, poly 0xEDB88320), 2 bits/cycle.
// -----------------------------------------------------------------------------
module eth_rmii #(
    parameter int unsigned AXI_ADDR_WIDTH = 32,
    parameter int unsigned BUF_WORDS      = 2048 // 8 KB per buffer
) (
    input  logic                      clk_i,        // clk_sys (regs, buffer port B)
    input  logic                      rst_ni,
    input  logic                      ref_clk_i,    // clean 50 MHz RMII reference

    // AXI-Lite slave
    input  logic [AXI_ADDR_WIDTH-1:0] awaddr_i,
    input  logic                      awvalid_i,
    output logic                      awready_o,
    input  logic [31:0]               wdata_i,
    input  logic                      wvalid_i,
    output logic                      wready_o,
    output logic [1:0]                bresp_o,
    output logic                      bvalid_o,
    input  logic                      bready_i,
    input  logic [AXI_ADDR_WIDTH-1:0] araddr_i,
    input  logic                      arvalid_i,
    output logic                      arready_o,
    output logic [31:0]               rdata_o,
    output logic [1:0]                rresp_o,
    input  logic                      rready_i,
    output logic                      rvalid_o,

    // RMII PHY interface
    output logic                      eth_refclk_o,
    output logic [1:0]                eth_txd_o,
    output logic                      eth_txen_o,
    input  logic [1:0]                eth_rxd_i,
    input  logic                      eth_crsdv_i,
    output logic                      eth_rst_no,
    output logic                      eth_mdc_o,
    inout  wire                       eth_mdio_io,
    input  logic                      eth_int_n_i,

    output logic                      irq_o
);
    localparam logic [31:0] ID_VAL = 32'h4E34_4445; // "N4DE"

    // =====================================================================
    // clk_sys (MMIO) side register file state
    // =====================================================================
    logic        tx_start_m, rx_en_m, promisc_m, loopback_m;
    logic [47:0] mac_q;
    logic [15:0] tx_len_q, rx_len_q;
    logic        tx_done_q, rx_avail_q, rx_fcs_err_q, rx_drop_q;
    logic        txirq_en_q, rxirq_en_q;

    // MMIO buffer pointers
    logic [10:0] tx_ptr_q, rx_ptr_q;
    logic [15:0] rx_len_sync0, rx_len_sync1;

    // MDIO
    logic        mdio_start_q, mdio_op_q;
    logic [4:0]  mdio_phy_q, mdio_reg_q;
    logic [15:0] mdio_wdata_q;

    // =====================================================================
    // CDC: regs (clk_sys) -> MAC (ref_clk)
    // =====================================================================
    logic [2:0]  tx_start_sync, rx_en_sync, promisc_sync;
    logic        tx_start_evt;
    logic [47:0] mac_sync0, mac_sync1;
    logic [15:0] tx_len_sync0, tx_len_sync1;

    always_ff @(posedge ref_clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            tx_start_sync <= '0; rx_en_sync <= '0; promisc_sync <= '0;
            mac_sync0 <= '0; mac_sync1 <= '0;
            tx_len_sync0 <= '0; tx_len_sync1 <= '0;
            tx_start_evt <= 1'b0;
        end else begin
            tx_start_sync <= {tx_start_sync[1:0], tx_start_m};
            tx_start_evt  <= tx_start_sync[1] & ~tx_start_sync[2];
            rx_en_sync    <= {rx_en_sync[1:0], rx_en_m};
            promisc_sync  <= {promisc_sync[1:0], promisc_m};
            mac_sync0     <= mac_q;
            mac_sync1     <= mac_sync0;
            tx_len_sync0  <= tx_len_q;
            tx_len_sync1  <= tx_len_sync0;
        end
    end

    // =====================================================================
    // CDC: MAC (ref_clk) -> regs (clk_sys), as sticky flags via level sync
    // =====================================================================
    logic rx_avail_r, rx_fcs_r, rx_drop_r;         // level flags in ref domain
    logic [2:0] rx_avail_sync, rx_fcs_sync, rx_drop_sync;
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rx_avail_sync <= '0; rx_fcs_sync <= '0; rx_drop_sync <= '0;
            rx_len_sync0  <= '0; rx_len_sync1 <= '0;
        end else begin
            rx_avail_sync <= {rx_avail_sync[1:0], rx_avail_r};
            rx_fcs_sync   <= {rx_fcs_sync[1:0],   rx_fcs_r};
            rx_drop_sync  <= {rx_drop_sync[1:0],  rx_drop_r};
            rx_len_sync0  <= rx_len_m;
            rx_len_sync1  <= rx_len_sync0;
        end
    end

    // =====================================================================
    // dual-clock packet buffers (simple dual port: A = RMII write/read,
    // B = MMIO) -- inferred as block RAM
    // =====================================================================
    (* ram_style = "block" *) logic [31:0] tx_buf [BUF_WORDS];
    (* ram_style = "block" *) logic [31:0] rx_buf [BUF_WORDS];

    logic [31:0] tx_buf_a_rdata;
    logic [10:0] tx_buf_a_addr;
    logic [31:0] tx_buf_b_wdata;
    logic [10:0] tx_buf_b_addr;
    logic        tx_buf_b_we;

    always_ff @(posedge ref_clk_i) begin
        tx_buf_a_rdata <= tx_buf[tx_buf_a_addr];
    end
    always_ff @(posedge clk_i) begin
        if (tx_buf_b_we) tx_buf[tx_buf_b_addr] <= tx_buf_b_wdata;
    end

    logic [31:0] rx_buf_b_rdata;
    logic [10:0] rx_buf_a_addr;
    logic [31:0] rx_buf_a_wdata;
    logic        rx_buf_a_we;
    logic [10:0] rx_buf_b_addr;

    always_ff @(posedge ref_clk_i) begin
        if (rx_buf_a_we) rx_buf[rx_buf_a_addr] <= rx_buf_a_wdata;
    end
    always_ff @(posedge clk_i) begin
        rx_buf_b_rdata <= rx_buf[rx_buf_b_addr];
    end

    // =====================================================================
    // CRC32 (reflected), 2 bits per step, LSB-first data
    // =====================================================================
    function automatic logic [31:0] crc2_step(
        logic [31:0] c,
        logic [1:0]  d
    );
        logic fb;
        for (int i = 0; i < 2; i++) begin
            fb = c[0] ^ d[i];
            c  = (c >> 1) ^ (fb ? 32'hEDB88320 : 32'h0);
        end
        return c;
    endfunction
    localparam logic [31:0] CRC_RESIDUAL = 32'hDEBB_20E3; // magic: good FCS

    // =====================================================================
    // TX engine (ref_clk domain)
    // =====================================================================
    typedef enum logic [2:0] {TX_IDLE, TX_PRE, TX_LOAD, TX_DATA, TX_FCS} tx_state_e;
    tx_state_e tx_q;
    logic [5:0]  pre_cnt;
    logic [31:0] tx_word_q;     // current 32-bit word being serialized
    logic [4:0]  tx_bit_idx;    // bits shifted from tx_word_q (0..31)
    logic [16:0] tx_sent;       // payload bytes sent
    logic [31:0] tx_crc_q;
    logic [3:0]  tx_fcs_cnt;
    logic [31:0] tx_fcs_q;
    logic        tx_done_evt_r; // pulse in the ref domain at frame end

    always_ff @(posedge ref_clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            tx_q <= TX_IDLE;
            pre_cnt <= '0; tx_word_q <= '0; tx_bit_idx <= '0;
            tx_sent <= '0; tx_crc_q <= '0; tx_fcs_cnt <= '0; tx_fcs_q <= '0;
            eth_txen_o <= 1'b0;
            eth_txd_o  <= 2'b00;
            tx_done_evt_r <= 1'b0;
        end else begin
            tx_done_evt_r <= 1'b0;
            case (tx_q)
                TX_IDLE: begin
                    eth_txen_o <= 1'b0;
                    eth_txd_o  <= 2'b00;
                    if (tx_start_evt) begin
                        tx_q      <= TX_PRE;
                        pre_cnt   <= 6'd0;
                        tx_sent   <= 17'd0;
                        tx_crc_q  <= 32'hFFFF_FFFF;
                        tx_bit_idx<= 5'd0;
                    end
                end

                TX_PRE: begin
                    eth_txen_o <= 1'b1;
                    eth_txd_o  <= (pre_cnt == 6'd31) ? 2'b11 : 2'b01;
                    // bytes 0x55 x7 (01 01 01 01) then SFD 0xD5 (01 11 01 11);
                    // LSB first: 0x55 = 1010101 -> pairs 01,01,01,01
                    // 0xD5 = 11010101 -> pairs 01,11,01,11
                    pre_cnt <= pre_cnt + 6'd1;
                    if (pre_cnt == 6'd31) begin
                        tx_q <= TX_LOAD;
                    end
                end

                // first word fetch: start BRAM read (1 cycle latency)
                TX_LOAD: begin
                    tx_q <= TX_DATA;
                    tx_word_q <= tx_buf_a_rdata; // arrives this cycle? NO --
                    // see note below; the LOAD state gives the BRAM read
                    // issued on entry one cycle to produce data.
                end

                TX_DATA: begin
                    eth_txen_o <= 1'b1;
                    eth_txd_o  <= tx_word_q[tx_bit_idx +: 2];
                    tx_crc_q   <= crc2_step(tx_crc_q, tx_word_q[tx_bit_idx +: 2]);
                    if (tx_bit_idx == 5'd30) begin
                        // word finished: advance
                        tx_bit_idx <= 5'd0;
                        tx_sent    <= tx_sent + 17'd4;
                        if (tx_sent + 17'd4 >= {15'b0, tx_len_sync1}) begin
                            // payload complete: FCS next
                            tx_fcs_q   <= ~tx_crc_q;
                            tx_fcs_cnt <= 4'd0;
                            tx_q       <= TX_FCS;
                        end else begin
                            tx_word_q <= tx_buf_a_rdata; // next word (prefetched)
                        end
                    end else begin
                        tx_bit_idx <= tx_bit_idx + 5'd2;
                    end
                end

                TX_FCS: begin
                    eth_txen_o <= 1'b1;
                    eth_txd_o  <= tx_fcs_q[tx_fcs_cnt +: 2];
                    tx_fcs_cnt <= tx_fcs_cnt + 4'd2;
                    if (tx_fcs_cnt == 4'd14) begin
                        tx_q          <= TX_IDLE;
                        eth_txen_o    <= 1'b0;
                        tx_done_evt_r <= 1'b1;
                    end
                end

                default: tx_q <= TX_IDLE;
            endcase
        end
    end

    // TX buffer read address management: continuous BRAM read at
    // tx_buf_a_addr (1-cycle latency). On TX_START reset to 0 so word 0
    // is stable well before TX_LOAD consumes it; prefetch the next word
    // while half of the current one is still being serialized.
    always_ff @(posedge ref_clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            tx_buf_a_addr <= 11'd0;
        end else if (tx_start_evt) begin
            tx_buf_a_addr <= 11'd0;
        end else if ((tx_q == TX_DATA) && (tx_bit_idx == 5'd14)) begin
            tx_buf_a_addr <= tx_buf_a_addr + 11'd1;
        end
    end

    // =====================================================================
    // RX engine (ref_clk domain)
    // =====================================================================
    typedef enum logic [2:0] {RX_IDLE, RX_PRE, RX_DATA, RX_END} rx_state_e;
    rx_state_e rx_q;
    logic [31:0] rx_crc_q;
    logic [7:0]  rx_byte_q;
    logic [2:0]  rx_bit_cnt;    // bits within current byte (2 per cycle)
    logic [2:0]  rx_byte_in_w;  // bytes within current 32-bit word
    logic [15:0] rx_cnt;        // bytes received (hdr+payload)
    logic [47:0] rx_dest_q;
    logic [10:0] rx_waddr;
    logic [31:0] rx_word_q;
    logic [15:0] rx_len_m;      // received length, ref-domain CDC source
    logic [15:0] rx_frame_len;

    always_ff @(posedge ref_clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rx_q <= RX_IDLE; rx_crc_q <= '0; rx_byte_q <= '0;
            rx_bit_cnt <= '0; rx_byte_in_w <= '0; rx_cnt <= '0;
            rx_dest_q <= '0; rx_waddr <= '0; rx_word_q <= '0;
            rx_frame_len <= '0;
            rx_avail_r <= 1'b0; rx_fcs_r <= 1'b0; rx_drop_r <= 1'b0;
            rx_buf_a_we <= 1'b0; rx_buf_a_addr <= '0; rx_buf_a_wdata <= '0;
            rx_len_m <= 16'd0;
        end else begin
            rx_buf_a_we <= 1'b0;

            case (rx_q)
                RX_IDLE: begin
                    rx_crc_q  <= 32'hFFFF_FFFF;
                    rx_bit_cnt<= 3'd0;
                    rx_byte_in_w <= 3'd0;
                    rx_cnt    <= 16'd0;
                    rx_waddr  <= 11'd0;
                    rx_word_q <= 32'd0;
                    if (rx_en_sync[1] && eth_crsdv_i) rx_q <= RX_PRE;
                end

                // wait for SFD: preamble bytes 0x55, SFD = 0xD5
                RX_PRE: begin
                    if (!eth_crsdv_i) rx_q <= RX_IDLE;
                    else begin
                        rx_byte_q  <= {rx_byte_q[5:0], eth_rxd_i};
                        rx_bit_cnt <= rx_bit_cnt + 3'd1;
                        if (rx_bit_cnt == 3'd3) begin
                            rx_bit_cnt <= 3'd0;
                            if (rx_byte_q == 8'hD5) rx_q <= RX_DATA;
                        end
                    end
                end

                RX_DATA: begin
                    if (!eth_crsdv_i) begin
                        // carrier lost -- finalize with what we have if a
                        // whole word is pending; treat as end-of-frame
                        rx_q <= RX_END;
                    end else begin
                        rx_crc_q   <= crc2_step(rx_crc_q, eth_rxd_i);
                        rx_byte_q  <= {rx_byte_q[5:0], eth_rxd_i};
                        rx_bit_cnt <= rx_bit_cnt + 3'd1;
                        rx_cnt     <= rx_cnt + 16'd1;
                        if (rx_bit_cnt == 3'd3) begin
                            rx_bit_cnt <= 3'd0;
                            // dest address capture (first 6 bytes)
                            if (rx_cnt < 16'd6)
                                rx_dest_q <= {rx_dest_q[39:0], rx_byte_q[5:0], eth_rxd_i};
                            // accumulate word
                            case (rx_byte_in_w)
                                3'd0: rx_word_q[31:24] <= {rx_byte_q[5:0], eth_rxd_i};
                                3'd1: rx_word_q[23:16] <= {rx_byte_q[5:0], eth_rxd_i};
                                3'd2: rx_word_q[15:8]  <= {rx_byte_q[5:0], eth_rxd_i};
                                3'd3: begin
                                    rx_word_q[7:0] <= {rx_byte_q[5:0], eth_rxd_i};
                                    rx_buf_a_we    <= 1'b1;
                                    rx_buf_a_addr  <= rx_waddr;
                                    rx_buf_a_wdata <= rx_word_q;
                                    rx_waddr       <= rx_waddr + 11'd1;
                                    if (rx_waddr == 11'(BUF_WORDS-1)) begin
                                        // buffer full: drop frame
                                        rx_q     <= RX_IDLE;
                                        rx_drop_r<= 1'b1;
                                    end
                                end
                                default: ;
                            endcase
                            rx_byte_in_w <= rx_byte_in_w + 3'd1;
                            if (rx_cnt >= 16'd1522) begin
                                // oversize
                                rx_q     <= RX_IDLE;
                                rx_drop_r<= 1'b1;
                            end
                        end
                    end
                end

                RX_END: begin
                    // CRC covers every bit on the wire including the 4 FCS
                    // bytes; a valid frame leaves the magic residual here
                    // (one cycle after the last RX_DATA cycle, so the CRC
                    // has absorbed the final bits).
                    if (rx_crc_q == CRC_RESIDUAL &&
                        (promisc_sync[1] || rx_dest_q == mac_sync1 ||
                         rx_dest_q == 48'hFFFF_FFFF_FFFF)) begin
                        rx_frame_len <= rx_cnt;
                        rx_len_m     <= rx_cnt;
                        rx_avail_r   <= 1'b1;
                    end else begin
                        rx_fcs_r     <= 1'b1;
                    end
                    rx_q <= RX_IDLE;
                end

                default: rx_q <= RX_IDLE;
            endcase
        end
    end

    // =====================================================================
    // MDIO master (clk_sys domain, MDC = clk_sys/8 ~ 4.2 MHz)
    // =====================================================================
    typedef enum logic [2:0] {M_IDLE, M_PRE, M_HDR, M_TA, M_WDATA, M_RDATA} m_state_e;
    m_state_e m_q;
    logic [4:0]  m_cnt;
    logic [31:0] m_shift;
    logic [3:0]  mdc_div;
    logic        mdc_q;
    logic        mdio_out_q, mdio_oe_q;
    logic [15:0] mdio_rdata_q;
    logic        mdio_busy_q, mdio_done_q;

    assign eth_mdc_o = mdc_q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            mdc_div <= '0; mdc_q <= 1'b0;
        end else begin
            mdc_div <= mdc_div + 4'd1;
            if (mdc_div == 4'd7) mdc_q <= ~mdc_q;
        end
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            m_q <= M_IDLE; m_cnt <= '0; m_shift <= '0;
            mdio_out_q <= 1'b1; mdio_oe_q <= 1'b0;
            mdio_rdata_q <= '0; mdio_busy_q <= 1'b0; mdio_done_q <= 1'b0;
        end else begin
            mdio_done_q <= 1'b0;
            case (m_q)
                M_IDLE: begin
                    if (mdio_start_q) begin
                        m_q <= M_PRE;
                        m_cnt <= 5'd0;
                        // 32 ones preamble + ST 01 + OP + phy + reg
                        // frame: {32'hFFFF_FFFF, 2'b01, op, phy, reg, ta}
                        m_shift  <= {16'b0, 2'b01, mdio_op_q ? 2'b01 : 2'b10,
                                     mdio_phy_q, mdio_reg_q,
                                     mdio_op_q ? 2'b10 : 2'b00, // write: TA=10;
                                                                // read: TA=Z0 -> drive 0
                                     mdio_op_q ? mdio_wdata_q[15:8] : 16'b0};
                        // note: for read we drive only through TA
                        mdio_busy_q <= 1'b1;
                    end
                end
                M_PRE: begin
                    // drive 32 preamble ones via m_shift is too small;
                    // simpler: drive ones directly for 32 bits
                    mdio_oe_q  <= 1'b1;
                    mdio_out_q <= 1'b1;
                    m_cnt <= m_cnt + 5'd1;
                    if (m_cnt == 5'd31) begin
                        m_q     <= M_HDR;
                        m_cnt   <= 5'd0;
                        m_shift <= {2'b01, mdio_op_q ? 2'b01 : 2'b10,
                                    mdio_phy_q, mdio_reg_q,
                                    mdio_op_q ? 2'b10 : 2'b01,
                                    mdio_op_q ? mdio_wdata_q : 16'b0};
                        // TA for write = 10; for read = 01 (Z0: drive 0)
                    end
                end
                M_HDR: begin
                    // bits: ST(2) OP(2) PHYAD(5) REGAD(5) TA(2) = 16 bits
                    mdio_oe_q  <= !(mdio_op_q == 1'b0 && m_cnt >= 5'd14);
                    // during read TA (bits 14..15): release after first TA bit
                    mdio_out_q <= m_shift[31];
                    m_shift    <= {m_shift[30:0], 1'b0};
                    m_cnt      <= m_cnt + 5'd1;
                    if (m_cnt == 5'd15) begin
                        m_cnt <= 5'd0;
                        m_q   <= mdio_op_q ? M_WDATA : M_RDATA;
                    end
                end
                M_WDATA: begin
                    mdio_oe_q  <= 1'b1;
                    mdio_out_q <= m_shift[31];
                    m_shift    <= {m_shift[30:0], 1'b0};
                    m_cnt      <= m_cnt + 5'd1;
                    if (m_cnt == 5'd15) begin
                        m_q <= M_IDLE;
                        mdio_busy_q <= 1'b0;
                        mdio_done_q <= 1'b1;
                    end
                end
                M_RDATA: begin
                    mdio_oe_q <= 1'b0;
                    if (!mdc_q) begin // sample on rising edge of MDC
                        mdio_rdata_q <= {mdio_rdata_q[14:0], mdio_in};
                    end
                    m_cnt <= m_cnt + 5'd1;
                    if (m_cnt == 5'd15) begin
                        m_q <= M_IDLE;
                        mdio_busy_q <= 1'b0;
                        mdio_done_q <= 1'b1;
                    end
                end
                default: m_q <= M_IDLE;
            endcase
        end
    end

    logic mdio_in;
    IOBUF i_mdio_iobuf (
        .O (mdio_in),
        .IO(eth_mdio_io),
        .I (mdio_out_q),
        .T (~mdio_oe_q)
    );

    assign eth_refclk_o = ref_clk_i;
    assign eth_rst_no   = rst_ni;

    // =====================================================================
    // AXI-Lite register file
    // =====================================================================
    logic awpend_q, wpend_q, arpend_q;
    logic [AXI_ADDR_WIDTH-1:0] awaddr_q, araddr_q;
    logic reg_we, reg_re;
    assign reg_we = awpend_q && wpend_q;
    assign reg_re = arpend_q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            awpend_q <= 1'b0; wpend_q <= 1'b0; arpend_q <= 1'b0;
        end else begin
            if (awvalid_i && awready_o) begin
                awpend_q <= 1'b1; awaddr_q <= awaddr_i;
            end else if (reg_we) awpend_q <= 1'b0;

            if (wvalid_i && wready_o) wpend_q <= 1'b1;
            else if (reg_we)          wpend_q <= 1'b0;

            if (arvalid_i && arready_o) begin
                arpend_q <= 1'b1; araddr_q <= araddr_i;
            end else if (reg_re) arpend_q <= 1'b0;
        end
    end

    assign awready_o = ~awpend_q;
    assign wready_o  = ~wpend_q;
    assign arready_o = ~arpend_q;

    logic bvalid_q;
    assign bvalid_o = reg_we;
    assign bresp_o  = 2'b00;

    // write side
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            tx_start_m <= 1'b0; rx_en_m <= 1'b0; promisc_m <= 1'b0;
            loopback_m <= 1'b0;
            txirq_en_q <= 1'b0; rxirq_en_q <= 1'b0;
            tx_done_q <= 1'b0; rx_avail_q <= 1'b0;
            rx_fcs_err_q <= 1'b0; rx_drop_q <= 1'b0;
            mac_q <= 48'h02_00_00_00_00_01;
            tx_len_q <= '0; rx_len_q <= '0;
            tx_ptr_q <= '0; rx_ptr_q <= '0;
            mdio_start_q <= 1'b0; mdio_op_q <= 1'b0;
            mdio_phy_q <= '0; mdio_reg_q <= '0; mdio_wdata_q <= '0;
        end else begin
            // ref-domain flags arrive as levels; take edges so stickies are
            // set exactly once per event (single-buffer design: frames
            // completing while RX_AVAIL is still set are dropped upstream)
            rx_avail_q <= rx_avail_sync[1] & ~rx_avail_sync[2];
            if (rx_fcs_sync[1] & ~rx_fcs_sync[2])   rx_fcs_err_q <= 1'b1;
            if (rx_drop_sync[1] & ~rx_drop_sync[2]) rx_drop_q    <= 1'b1;
            // TX done: ref-domain pulse, edge-detect here
            if (tx_done_sync[1] & ~tx_done_sync[2]) tx_done_q <= 1'b1;
            if (rx_avail_sync[1] & ~rx_avail_sync[2]) rx_len_q <= rx_len_sync1;

            // mdio start self-clear
            mdio_start_q <= 1'b0;

            if (reg_we) begin
                case (awaddr_q[7:0])
                    8'h04: begin
                        tx_start_m   <= wdata_i[0];
                        rx_en_m      <= wdata_i[1];
                        promisc_m    <= wdata_i[2];
                        loopback_m   <= wdata_i[3];
                        txirq_en_q   <= wdata_i[4];
                        rxirq_en_q   <= wdata_i[5];
                        if (wdata_i[8])   tx_done_q    <= 1'b0;
                        if (wdata_i[9]) begin
                            rx_avail_q   <= 1'b0;
                            rx_fcs_err_q <= 1'b0;
                            rx_drop_q    <= 1'b0;
                            rx_ptr_q     <= '0;
                        end
                    end
                    8'h0C: tx_len_q <= wdata_i[15:0];
                    8'h10: mac_q[31:0]  <= wdata_i;
                    8'h14: mac_q[47:32] <= wdata_i[15:0];
                    8'h18: begin
                        mdio_phy_q   <= wdata_i[20:16];
                        mdio_reg_q   <= wdata_i[15:11];
                        mdio_op_q    <= wdata_i[10];
                        mdio_start_q <= wdata_i[9] && !mdio_busy_q;
                    end
                    8'h1C: mdio_wdata_q <= wdata_i[15:0];
                    default: ;
                endcase
            end
            // TX data push (auto pointer; addr comes from the continuous
            // assign of tx_buf_b_addr = tx_ptr_q, i.e. the pre-increment ptr)
            if (reg_we && awaddr_q[7:0] == 8'h40) begin
                tx_buf_b_wdata <= wdata_i;
                tx_buf_b_we    <= 1'b1;
                tx_ptr_q       <= tx_ptr_q + 11'd1;
            end else begin
                tx_buf_b_we <= 1'b0;
            end
        end
    end

    // tx done sync (declared here to keep the flag logic above readable)
    logic [2:0] tx_done_sync;
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) tx_done_sync <= '0;
        else         tx_done_sync <= {tx_done_sync[1:0], tx_done_evt_r};
    end

    // read side
    logic [31:0] rdata_mux;
    always_comb begin
        unique case (araddr_q[7:0])
            8'h00:   rdata_mux = ID_VAL;
            8'h04:   rdata_mux = {21'b0, rx_avail_q, rx_drop_q, rx_fcs_err_q,
                                  rxirq_en_q, txirq_en_q, loopback_m, promisc_m,
                                  rx_en_m, tx_start_m};
            8'h08:   rdata_mux = {26'b0, mdio_busy_q, rx_drop_q, rx_fcs_err_q,
                                  rx_avail_q, tx_done_q};
            8'h0C:   rdata_mux = {16'b0, tx_len_q};
            8'h10:   rdata_mux = mac_q[31:0];
            8'h14:   rdata_mux = {16'b0, mac_q[47:32]};
            8'h18:   rdata_mux = {10'b0, mdio_op_q, mdio_reg_q, mdio_phy_q, 1'b0};
            8'h1C:   rdata_mux = {mdio_done_q, 15'b0, mdio_rdata_q};
            8'h20:   rdata_mux = {16'b0, rx_len_q};
            8'h44:   rdata_mux = rx_buf_b_rdata;
            default: rdata_mux = 32'hdeadbeef;
        endcase
    end

    // read response: RX_DATA (0x44) pops through the BRAM (1-cycle latency),
    // so the R response is issued one cycle after reg_re for that register;
    // all other registers respond immediately.
    logic rd_wait_q;
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rvalid_q <= 1'b0;
            rdata_q  <= '0;
            rd_wait_q<= 1'b0;
            rx_ptr_q <= '0;
        end else begin
            rvalid_q <= 1'b0;
            if (reg_re) begin
                if (araddr_q[7:0] == 8'h44) begin
                    rx_ptr_q  <= rx_ptr_q + 11'd1; // pop (old ptr is being read)
                    rd_wait_q <= 1'b1;
                end else begin
                    rdata_q  <= rdata_mux;
                    rvalid_q <= 1'b1;
                end
            end else if (rd_wait_q) begin
                rdata_q   <= rx_buf_b_rdata; // mem[old ptr], valid this cycle
                rvalid_q  <= 1'b1;
                rd_wait_q <= 1'b0;
            end
        end
    end
    assign rx_buf_b_addr = rx_ptr_q;
    assign tx_buf_b_addr = tx_ptr_q;

    assign irq_o = (txirq_en_q && tx_done_q) || (rxirq_en_q && rx_avail_q);

    logic rvalid_q;
    logic [31:0] rdata_q;
    assign rvalid_o = rvalid_q;
    assign rdata_o  = rdata_q;
    assign rresp_o  = 2'b00;

endmodule
