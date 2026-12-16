// -----------------------------------------------------------------------------
// ethoc_axi.sv -- AXI-Lite adapter + framing_top (ethoc-compatible ethernet
// MAC, ariane-ethernet from the ariane FPGA targets; driven by the in-tree
// Linux ethoc driver).
//
// framing_top's simple bus: ce_d asserted for one msoc_clk cycle per access;
// reads return framing_rdata one cycle after ce_d. Registers live at
// core_lsu_addr[14:11]==0001 (offset 0x0800 in the ethoc window), the packet
// buffer dualmems decode addr[14]/addr[14:12]; a 32-bit MMIO write maps to
// the low or high half of a 64-bit buffer word via be.
// -----------------------------------------------------------------------------
module ethoc_axi #(
    parameter int unsigned AXI_ADDR_WIDTH = 32
) (
    input  logic                      clk_i,       // msoc_clk (clk_sys)
    input  logic                      rst_ni,
    // MAC core clocks (from the ethernet MMCM)
    input  logic                      eth_clk_i,   // 125 MHz in phase
    input  logic                      eth_clk90_i, // 125 MHz quadrature
    input  logic                      clk_200_i,   // IDELAY reference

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
    output logic                      rvalid_o,

    // RGMII PHY pins
    input  logic                      phy_rx_clk_i,
    input  logic [3:0]                phy_rxd_i,
    input  logic                      phy_rx_ctl_i,
    output logic                      phy_tx_clk_o,
    output logic [3:0]                phy_txd_o,
    output logic                      phy_tx_ctl_o,
    output logic                      phy_rst_no,
    input  logic                      phy_int_n_i,
    output logic                      phy_mdc_o,
    inout  wire                       phy_mdio_io,
    output logic                      irq_o
);
    import generic_soc_pkg::*;

    // ---------------- AXI-Lite plumbing ----------------
    logic awpend_q, wpend_q, arpend_q;
    logic [AXI_ADDR_WIDTH-1:0] awaddr_q, araddr_q;
    logic [31:0] wdata_q;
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

            if (wvalid_i && wready_o) begin
                wpend_q <= 1'b1; wdata_q <= wdata_i;
            end else if (reg_we) wpend_q <= 1'b0;

            if (arvalid_i && arready_o) begin
                arpend_q <= 1'b1; araddr_q <= araddr_i;
            end else if (reg_re) arpend_q <= 1'b0;
        end
    end

    assign awready_o = ~awpend_q;
    assign wready_o  = ~wpend_q;
    assign arready_o = ~arpend_q;

    // ---------------- ethoc simple bus ----------------
    // one ce_d pulse per AXI access, addr window is 32 KB (addr[14:0])
    logic        ce_q, we_q;
    logic [14:0] cbus_addr_q;
    logic [63:0] cbus_wdata_q;
    logic [7:0]  cbus_be_q;

    logic [31:0] framing_rdata;
    logic        eth_irq;

    logic       rvalid_q;
    logic [31:0] rdata_q;
    logic       bvalid_q;

    typedef enum logic [1:0] {E_IDLE, E_PULSE, E_RDATA} e_state_t;
    e_state_t e_state_q;
    logic     e_is_write_q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            e_state_q    <= E_IDLE;
            e_is_write_q <= 1'b0;
            ce_q         <= 1'b0;
            we_q         <= 1'b0;
            cbus_addr_q  <= '0;
            cbus_wdata_q <= '0;
            cbus_be_q    <= '0;
            rvalid_q     <= 1'b0;
            rdata_q      <= '0;
            bvalid_q     <= 1'b0;
        end else begin
            ce_q <= 1'b0;
            we_q <= 1'b0;
            bvalid_q <= 1'b0;
            rvalid_q <= 1'b0;

            case (e_state_q)
                E_IDLE: begin
                    if (reg_we) begin
                        ce_q         <= 1'b1;
                        we_q         <= 1'b1;
                        e_is_write_q <= 1'b1;
                        cbus_addr_q  <= awaddr_q[14:0];
                        // 32-bit AXI data goes into the low or high half of
                        // the 64-bit buffer word, selected by addr[2]
                        cbus_wdata_q <= {wdata_q, wdata_q};
                        cbus_be_q    <= awaddr_q[2] ? 8'hF0 : 8'h0F;
                        e_state_q    <= E_PULSE;
                    end else if (reg_re) begin
                        ce_q         <= 1'b1;
                        we_q         <= 1'b0;
                        e_is_write_q <= 1'b0;
                        cbus_addr_q  <= araddr_q[14:0];
                        cbus_be_q    <= 8'hFF;
                        e_state_q    <= E_PULSE;
                    end
                end
                E_PULSE: begin
                    // ce_d_dly in framing_top captured the access; read data
                    // is valid combinationally from the delayed address now
                    if (!e_is_write_q) begin
                        rdata_q  <= framing_rdata[31:0];
                        rvalid_q <= 1'b1;
                    end else begin
                        bvalid_q <= 1'b1;
                    end
                    e_state_q <= E_IDLE;
                end
                default: e_state_q <= E_IDLE;
            endcase
        end
    end

    assign bvalid_o = bvalid_q;
    assign bresp_o  = 2'b00;
    assign rvalid_o = rvalid_q;
    assign rdata_o  = rdata_q;
    assign rresp_o  = 2'b00;

    assign irq_o = eth_irq;

    // ---------------- MDIO IOBUF ----------------
    logic phy_mdio_o, phy_mdio_oe, phy_mdio_i;
    IOBUF i_mdio_iobuf (
        .O (phy_mdio_i),
        .IO(phy_mdio_io),
        .I (phy_mdio_o),
        .T (~phy_mdio_oe)
    );

    // ---------------- MAC ----------------
    framing_top i_framing (
        .msoc_clk       (clk_i),
        .core_lsu_addr  (cbus_addr_q),
        .core_lsu_wdata (cbus_wdata_q),
        .core_lsu_be    (cbus_be_q),
        .ce_d           (ce_q),
        .we_d           (we_q),
        .framing_sel    (1'b1),
        .framing_rdata  (framing_rdata),
        .rst_int        (!rst_ni),
        .clk_int        (eth_clk_i),
        .clk90_int      (eth_clk90_i),
        .clk_200_int    (clk_200_i),
        .phy_rx_clk     (phy_rx_clk_i),
        .phy_rxd        (phy_rxd_i),
        .phy_rx_ctl     (phy_rx_ctl_i),
        .phy_tx_clk     (phy_tx_clk_o),
        .phy_txd        (phy_txd_o),
        .phy_tx_ctl     (phy_tx_ctl_o),
        .phy_reset_n    (phy_rst_no),
        .phy_int_n      (phy_int_n_i),
        .phy_pme_n      (1'b1),
        .phy_mdc        (phy_mdc_o),
        .phy_mdio_i     (phy_mdio_i),
        .phy_mdio_o     (phy_mdio_o),
        .phy_mdio_oe    (phy_mdio_oe),
        .eth_irq        (eth_irq)
    );

endmodule
