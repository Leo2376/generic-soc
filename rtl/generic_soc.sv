// Generic SoC: CVA6 (RV64GC, Linux) + 32-bit AXI system bus + PULP
// serial-link pair (4 channels x 8 lanes = 72 wires) to DDR2 + peripherals.
//
// Clock domains:
//   clk_sys_i  (A): CPU, system bus, peripherals, serial link #1
//   clk_link2_i(B): serial link #2 + DDR AXI + width converter (MIG ui_clk).
//                   Its APB regs are crossed by the slink's own apb_cdc.
// The two slink instances share NO clock: only the 72 IF wires
// (4 x (8 + 8 + 1 + 1)) and the forwarded ddr_rcv_clk cross between them.
//
// AXI topology:
//   ariane (ariane_axi 64-bit) -> axi_dw_downsizer 64->32 (pulp axi 0.39)
//     -> axi_router (32-bit AXI4)
//          |-> 0x8000_0000.. DDR window -> serial_link #1 (full AXI bursts)
//          `-> everything else          -> axi_lite_decoder (peripherals)
//
// Peripheral decode (absolute addresses):
//   0x0001_0000 boot ROM     0x0200_0000 CLINT
//   0x1000_0000 UART         0x1002_0000 GPIO
//   0x6003_xxxx slink1 regs  0x6004_xxxx slink2 regs
//   0x2000_0000 on-chip SRAM (full AXI, via router DDR-style path? no:
//              handled by the lite decoder as single beats)
//   QSPI / TIMER / ETH / PLIC slots are added as those IPs are integrated.
//
// In simulation (GENERIC_SOC_SIM defined) the DDR path ends at a behavioral
// 32-bit AXI memory model instead of serial link #2 + Xilinx DWC + MIG.
module generic_soc
    import generic_soc_pkg::*;
    import slink_reg_pkg::*; // NumChannels=4, NumLanes=8, EnDdr=1
(
    input  logic        clk_sys_i,
    input  logic        rst_sys_ni,
    input  logic        clk_link2_i,
    input  logic        rst_link2_ni,
    // DDR AXI (serial link #2 out, clk_link2_i domain) - synthesis only
    output soc_axi_req_t  ddr_req_o,
    input  soc_axi_resp_t ddr_rsp_i,
    // UART console
    input  logic        uart_rx_i,
    output logic        uart_tx_o,
    output logic        uart_irq_o,
    // GPIO bank (8 pins)
    inout  wire [7:0]   gpio_io,
    // interrupts out (for PLIC when integrated)
    output logic [63:0] mtime_o,
    output logic        mtip_o,
    output logic        msip_o,
    // diagnostics
    output logic        dbg_alive_led,
    output logic        dbg_banner_led
);

    // ------------------------------------------------------------------
    // CVA6 configuration (mirror of ariane_xilinx's build_fpga_config)
    // ------------------------------------------------------------------
    function automatic config_pkg::cva6_cfg_t build_soc_config(config_pkg::cva6_user_cfg_t C);
        config_pkg::cva6_user_cfg_t cfg = C;
        cfg.RVZiCond = bit'(0);
        return build_config_pkg::build_config(cfg);
    endfunction

    localparam config_pkg::cva6_cfg_t CVA6Cfg = build_soc_config(cva6_config_pkg::cva6_cfg);

    localparam type rvfi_probes_instr_t = `RVFI_PROBES_INSTR_T(CVA6Cfg);
    localparam type rvfi_probes_csr_t   = `RVFI_PROBES_CSR_T(CVA6Cfg);
    localparam type rvfi_probes_t = struct packed {
        logic csr;
        rvfi_probes_instr_t instr;
    };

    // ------------------------------------------------------------------
    // CPU
    // ------------------------------------------------------------------
    ariane_axi::req_t  cpu_req;
    ariane_axi::resp_t cpu_rsp;
    logic              irq_levels = 1'b0; // PLIC irq lines, none yet
    logic              ipi, time_irq;

    ariane #(
        .CVA6Cfg           ( CVA6Cfg ),
        .rvfi_probes_instr_t ( rvfi_probes_instr_t ),
        .rvfi_probes_csr_t   ( rvfi_probes_csr_t ),
        .rvfi_probes_t       ( rvfi_probes_t )
    ) i_cva6 (
        .clk_i         ( clk_sys_i  ),
        .rst_ni        ( rst_sys_ni ),
        .boot_addr_i   ( BootAddr   ),
        .hart_id_i     ( '0         ),
        .irq_i         ( irq_levels ),
        .ipi_i         ( ipi        ),
        .time_irq_i    ( time_irq   ),
        .rvfi_probes_o ( /* rvfi off in bring-up */ ),
        .debug_req_i   ( 1'b0       ),
        .noc_req_o     ( cpu_req    ),
        .noc_resp_i    ( cpu_rsp    )
    );

    // ------------------------------------------------------------------
    // 64 -> 32 AXI downsize (pulp axi, id width unchanged = 5)
    // ------------------------------------------------------------------
    soc_axi64_req_t  cpu_req64;
    soc_axi64_resp_t cpu_rsp64;

    // ariane_axi (cva6) <-> soc_axi64 (generic_soc): same layout, different
    // package; copy field by field through the AXI structs.
    always_comb begin
        cpu_req64.aw.id     = cpu_req.aw.id;
        cpu_req64.aw.addr   = cpu_req.aw.addr[AxiAddrWidthSoC-1:0];
        cpu_req64.aw.len    = cpu_req.aw.len;
        cpu_req64.aw.size   = cpu_req.aw.size;
        cpu_req64.aw.burst  = cpu_req.aw.burst;
        cpu_req64.aw.lock   = cpu_req.aw.lock;
        cpu_req64.aw.cache  = cpu_req.aw.cache;
        cpu_req64.aw.prot   = cpu_req.aw.prot;
        cpu_req64.aw.qos    = cpu_req.aw.qos;
        cpu_req64.aw.region = cpu_req.aw.region;
        cpu_req64.aw.atop   = cpu_req.aw.atop;
        cpu_req64.aw.user   = '0;
        cpu_req64.aw_valid  = cpu_req.aw_valid;
        cpu_rsp.aw_ready    = cpu_rsp64.aw_ready;

        cpu_req64.w.data    = cpu_req.w.data;
        cpu_req64.w.strb    = cpu_req.w.strb;
        cpu_req64.w.last    = cpu_req.w.last;
        cpu_req64.w.user    = '0;
        cpu_req64.w_valid   = cpu_req.w_valid;
        cpu_rsp.w_ready     = cpu_rsp64.w_ready;

        cpu_req64.b_ready   = cpu_req.b_ready;
        cpu_rsp.b_valid     = cpu_rsp64.b_valid;
        cpu_rsp.b           = '{
            id:   cpu_rsp64.b.id,
            resp: cpu_rsp64.b.resp,
            user: '0
        };

        cpu_req64.ar.id     = cpu_req.ar.id;
        cpu_req64.ar.addr   = cpu_req.ar.addr[AxiAddrWidthSoC-1:0];
        cpu_req64.ar.len    = cpu_req.ar.len;
        cpu_req64.ar.size   = cpu_req.ar.size;
        cpu_req64.ar.burst  = cpu_req.ar.burst;
        cpu_req64.ar.lock   = cpu_req.ar.lock;
        cpu_req64.ar.cache  = cpu_req.ar.cache;
        cpu_req64.ar.prot   = cpu_req.ar.prot;
        cpu_req64.ar.qos    = cpu_req.ar.qos;
        cpu_req64.ar.region = cpu_req.ar.region;
        cpu_req64.ar.user   = '0;
        cpu_req64.ar_valid  = cpu_req.ar_valid;
        cpu_rsp.ar_ready    = cpu_rsp64.ar_ready;

        cpu_req64.r_ready   = cpu_req.r_ready;
        cpu_rsp.r_valid     = cpu_rsp64.r_valid;
        cpu_rsp.r           = '{
            id:   cpu_rsp64.r.id,
            data: cpu_rsp64.r.data,
            resp: cpu_rsp64.r.resp,
            last: cpu_rsp64.r.last,
            user: '0
        };
    end

    soc_axi_req_t  bus_req;
    soc_axi_resp_t bus_rsp;

    axi_dw_downsizer #(
        .AxiAddrWidth        ( AxiAddrWidthSoC ),
        .AxiIdWidth          ( AxiIdWidthSoC   ),
        .AxiSlvPortDataWidth ( 64 ),
        .AxiMstPortDataWidth ( 32 ),
        .aw_chan_t           ( soc_axi64_aw_chan_t ),
        .mst_w_chan_t        ( soc_axi_w_chan_t    ),
        .slv_w_chan_t        ( soc_axi64_w_chan_t  ),
        .b_chan_t            ( soc_axi_b_chan_t    ),
        .ar_chan_t           ( soc_axi64_ar_chan_t ),
        .mst_r_chan_t        ( soc_axi_r_chan_t    ),
        .slv_r_chan_t        ( soc_axi64_r_chan_t  ),
        .axi_mst_req_t       ( soc_axi_req_t       ),
        .axi_mst_resp_t      ( soc_axi_resp_t      ),
        .axi_slv_req_t       ( soc_axi64_req_t     ),
        .axi_slv_resp_t      ( soc_axi64_resp_t    )
    ) i_dw_downsizer (
        .clk_i      ( clk_sys_i  ),
        .rst_ni     ( rst_sys_ni ),
        .slv_req_i  ( cpu_req64  ),
        .slv_resp_o ( cpu_rsp64  ),
        .mst_req_o  ( bus_req    ),
        .mst_resp_i ( bus_rsp    )
    );

    // ------------------------------------------------------------------
    // System bus router
    // ------------------------------------------------------------------
    soc_axi_req_t  ddr_req, lite_req;
    soc_axi_resp_t ddr_rsp, lite_rsp;

    axi_router u_router (
        .clk_i     ( clk_sys_i  ),
        .rst_ni    ( rst_sys_ni ),
        .req_i     ( bus_req    ),
        .rsp_o     ( bus_rsp    ),
        .ddr_req_o ( ddr_req    ),
        .ddr_rsp_i ( ddr_rsp    ),
        .lite_req_o( lite_req   ),
        .lite_rsp_i( lite_rsp   )
    );

    // ------------------------------------------------------------------
    // serial link pair (host = #1 in clk_sys, remote = #2 in clk_link2)
    // ------------------------------------------------------------------
`ifdef GENERIC_SOC_SIM
    // Simulation: the DDR path terminates in a behavioral memory model fed
    // by the router directly (no second die, no Xilinx IP).
    axi_ram_model #(
        .NUM_WORDS (1 << 22)  // 16 MB
    ) u_ddr_model (
        .clk_i  (clk_sys_i),
        .rst_ni (rst_sys_ni),
        .req_i  (ddr_req),
        .rsp_o  (ddr_rsp)
    );
`else
    logic [NumChannels-1:0] slink1_rcv_clk, slink2_rcv_clk;
    logic [NumChannels-1:0][NumLanes-1:0] slink1_ddr_o, slink1_ddr_i;
    logic [NumChannels-1:0][NumLanes-1:0] slink2_ddr_o, slink2_ddr_i;

    soc_axi_req_t  slink2_in_req;
    soc_axi_resp_t slink2_in_rsp;

    apb_req_t  slink1_apb_req, slink2_apb_req;
    apb_resp_t slink1_apb_rsp, slink2_apb_rsp;

    // idle response for slink1's unused AXI master port (no local bus there)
    soc_axi_resp_t slink1_axi_out_rsp_idle;
    assign slink1_axi_out_rsp_idle = '{aw_ready: 1'b1, ar_ready: 1'b1, w_ready: 1'b1,
                                       b_valid: 1'b0, r_valid: 1'b0, default: '0};

    slink #(
        .NumCredits (8),
        .NoRegCdc   (1'b1),      // reg clk == clk_i == clk_sys
        .axi_req_t  (soc_axi_req_t),
        .axi_rsp_t  (soc_axi_resp_t),
        .aw_chan_t  (soc_axi_aw_chan_t),
        .w_chan_t   (soc_axi_w_chan_t),
        .b_chan_t   (soc_axi_b_chan_t),
        .ar_chan_t  (soc_axi_ar_chan_t),
        .r_chan_t   (soc_axi_r_chan_t),
        .apb_req_t  (apb_req_t),
        .apb_rsp_t  (apb_resp_t),
        .apb_addr_t (apb_addr32_t),
        .apb_data_t (apb_data32_t),
        .apb_strb_t (apb_strb32_t)
    ) u_slink_host (
        .clk_i        (clk_sys_i),
        .rst_ni       (rst_sys_ni),
        .clk_sl_i     (clk_sys_i),
        .rst_sl_ni    (rst_sys_ni),
        .clk_reg_i    (clk_sys_i),
        .rst_reg_ni   (rst_sys_ni),
        .testmode_i   (1'b0),
        .axi_in_req_i (ddr_req),
        .axi_in_rsp_o (ddr_rsp),
        .axi_out_req_o(),          // host side does not master the local bus
        .axi_out_rsp_i(slink1_axi_out_rsp_idle),
        .apb_req_i    (slink1_apb_req),
        .apb_rsp_o    (slink1_apb_rsp),
        .ddr_rcv_clk_i(slink2_rcv_clk),
        .ddr_rcv_clk_o(slink1_rcv_clk),
        .ddr_i        (slink1_ddr_i),
        .ddr_o        (slink1_ddr_o),
        .isolated_i   (2'b00),
        .isolate_o    (),
        .clk_ena_o    (),
        .reset_no     ()
    );

    slink #(
        .NumCredits (8),
        .NoRegCdc   (1'b0),      // reg clk (clk_sys) crosses to clk_link2 via apb_cdc
        .axi_req_t  (soc_axi_req_t),
        .axi_rsp_t  (soc_axi_resp_t),
        .aw_chan_t  (soc_axi_aw_chan_t),
        .w_chan_t   (soc_axi_w_chan_t),
        .b_chan_t   (soc_axi_b_chan_t),
        .ar_chan_t  (soc_axi_ar_chan_t),
        .r_chan_t   (soc_axi_r_chan_t),
        .apb_req_t  (apb_req_t),
        .apb_rsp_t  (apb_resp_t),
        .apb_addr_t (apb_addr32_t),
        .apb_data_t (apb_data32_t),
        .apb_strb_t (apb_strb32_t)
    ) u_slink_remote (
        .clk_i        (clk_link2_i),
        .rst_ni       (rst_link2_ni),
        .clk_sl_i     (clk_link2_i),
        .rst_sl_ni    (rst_link2_ni),
        .clk_reg_i    (clk_sys_i),
        .rst_reg_ni   (rst_sys_ni),
        .testmode_i   (1'b0),
        .axi_in_req_i (slink2_in_req),
        .axi_in_rsp_o (slink2_in_rsp),
        .axi_out_req_o(ddr_req_o),
        .axi_out_rsp_i(ddr_rsp_i),
        .apb_req_i    (slink2_apb_req),
        .apb_rsp_o    (slink2_apb_rsp),
        .ddr_rcv_clk_i(slink1_rcv_clk),
        .ddr_rcv_clk_o(slink2_rcv_clk),
        .ddr_i        (slink2_ddr_i),
        .ddr_o        (slink2_ddr_o),
        .isolated_i   (2'b00),
        .isolate_o    (),
        .clk_ena_o    (),
        .reset_no     ()
    );

    // the only thing crossing between the two instances: the 72 IF wires
    assign slink2_ddr_i = slink1_ddr_o;
    assign slink1_ddr_i = slink2_ddr_o;
`endif

    // ------------------------------------------------------------------
    // Peripheral decode (AXI-Lite) + slaves
    // ------------------------------------------------------------------
    // slave index: 0 ROM, 1 CLINT, 2 UART, 3 GPIO, 4 slink1 regs,
    //              5 slink2 regs, 6 DECERR
    logic [6:0][31:0] p_awaddr;  logic [6:0] p_awvalid;  logic [6:0] p_awready;
    logic [6:0][31:0] p_wdata;   logic [6:0] p_wvalid;   logic [6:0] p_wready;
    logic [6:0][3:0]  p_wstrb;
    logic [6:0]       p_bvalid;  logic [6:0] p_bready;   logic [6:0][1:0] p_bresp;
    logic [6:0][31:0] p_araddr;  logic [6:0] p_arvalid;  logic [6:0] p_arready;
    logic [6:0][31:0] p_rdata;   logic [6:0] p_rvalid;   logic [6:0] p_rready;
    logic [6:0][1:0]  p_rresp;

    axi_lite_decoder u_decoder (
        .clk_i    (clk_sys_i),
        .rst_ni   (rst_sys_ni),
        .awvalid_i(lite_req.aw_valid),
        .awready_o(lite_rsp.aw_ready),
        .awaddr_i (lite_req.aw.addr),
        .wdata_i  (lite_req.w.data),
        .wvalid_i (lite_req.w_valid),
        .wready_o (lite_rsp.w_ready),
        .wstrb_i  (lite_req.w.strb),
        .bresp_o  (lite_rsp.b.resp),
        .bvalid_o (lite_rsp.b_valid),
        .bready_i (lite_req.b_ready),
        .arvalid_i(lite_req.ar_valid),
        .arready_o(lite_rsp.ar_ready),
        .araddr_i (lite_req.ar.addr),
        .rdata_o  (lite_rsp.r.data),
        .rresp_o  (lite_rsp.r.resp),
        .rvalid_o (lite_rsp.r_valid),
        .rready_i (lite_req.r_ready),
        .sel_o    (),
        .awaddr_o (p_awaddr), .awvalid_o (p_awvalid), .awready_i (p_awready),
        .wdata_o  (p_wdata),  .wvalid_o  (p_wvalid),  .wready_i  (p_wready),
        .wstrb_o  (p_wstrb),
        .bvalid_i (p_bvalid), .bready_o  (p_bready),  .bresp_i   (p_bresp),
        .araddr_o (p_araddr), .arvalid_o (p_arvalid), .arready_i (p_arready),
        .rdata_i  (p_rdata),  .rvalid_i  (p_rvalid),  .rready_o  (p_rready),
        .rresp_i  (p_rresp)
    );

    // ------------------------------------------------------------------
    // Slaves
    // ------------------------------------------------------------------
    // ---- slave 6: DECERR fallback (always ready, error response) ----
    always_comb begin
        p_awready[6] = 1'b1;
        p_wready[6]  = 1'b1;
        p_bvalid[6]  = 1'b1;   // immediate B response
        p_arready[6] = 1'b1;
        p_rvalid[6]  = 1'b1;   // immediate R response
        p_rdata[6]   = 32'h0;
        p_bresp[6]   = 2'b10;  // DECERR
        p_rresp[6]   = 2'b10;
    end

    // ---- slave 0: boot ROM ----
`ifndef ROM_HEX_FILE
`define ROM_HEX_FILE "rom.hex"
`endif
    rom_axi #(
        .WORDS    (BootRomSize / 4),
        .MEM_FILE (`ROM_HEX_FILE)
    ) u_rom (
        .clk_i    (clk_sys_i),
        .rst_ni   (rst_sys_ni),
        .araddr_i (p_araddr[0]),
        .arvalid_i(p_arvalid[0]), .arready_o (p_arready[0]),
        .rdata_o  (p_rdata[0]),  .rresp_o   (p_rresp[0]),
        .rvalid_o (p_rvalid[0]), .rready_i  (p_rready[0]),
        .awaddr_i (p_awaddr[0]),
        .awvalid_i(p_awvalid[0]), .awready_o (p_awready[0]),
        .wdata_i  (p_wdata[0]),   .wvalid_i  (p_wvalid[0]),  .wready_o  (p_wready[0]),
        .wstrb_i  (p_wstrb[0]),
        .bresp_o  (p_bresp[0]),   .bvalid_o  (p_bvalid[0]),  .bready_i  (p_bready[0])
    );

    // ---- slave 1: CLINT ----
    logic [63:0] mtime;
    logic        mtip, msip;
    clint_axi #(
        .CLK_HZ (50_000_000)
    ) u_clint (
        .clk_i    (clk_sys_i),
        .rst_ni   (rst_sys_ni),
        .mtip_o   (mtip),
        .msip_o   (msip),
        .mtime_o  (mtime),
        .awaddr_i (p_awaddr[1]), .awvalid_i (p_awvalid[1]), .awready_o (p_awready[1]),
        .wdata_i  (p_wdata[1]),  .wvalid_i  (p_wvalid[1]),  .wready_o  (p_wready[1]),
        .wstrb_i  (p_wstrb[1]),
        .bresp_o  (p_bresp[1]),  .bvalid_o  (p_bvalid[1]),  .bready_i  (p_bready[1]),
        .araddr_i (p_araddr[1]),
        .arvalid_i(p_arvalid[1]),.arready_o (p_arready[1]),
        .rdata_o  (p_rdata[1]),  .rresp_o   (p_rresp[1]),
        .rvalid_o (p_rvalid[1]), .rready_i  (p_rready[1])
    );

    assign mtime_o  = mtime;
    assign mtip_o   = mtip;
    assign msip_o   = msip;
    assign ipi      = msip;
    assign time_irq = mtip;

    // ---- slave 2: UART ----
    uart_axi #(
        .CLK_HZ (50_000_000),
        .BAUD   (115_200)
    ) u_uart (
        .clk_i    (clk_sys_i),
        .rst_ni   (rst_sys_ni),
        .rx_i     (uart_rx_i),
        .tx_o     (uart_tx_o),
        .irq_o    (uart_irq_o),
        .awaddr_i (p_awaddr[2]), .awvalid_i (p_awvalid[2]), .awready_o (p_awready[2]),
        .wdata_i  (p_wdata[2]),  .wvalid_i  (p_wvalid[2]),  .wready_o  (p_wready[2]),
        .wstrb_i  (p_wstrb[2]),
        .bresp_o  (p_bresp[2]),  .bvalid_o  (p_bvalid[2]),  .bready_i  (p_bready[2]),
        .araddr_i (p_araddr[2]),
        .arvalid_i(p_arvalid[2]),.arready_o (p_arready[2]),
        .rdata_o  (p_rdata[2]),  .rresp_o   (p_rresp[2]),
        .rvalid_o (p_rvalid[2]), .rready_i  (p_rready[2])
    );

    // ---- slave 3: GPIO ----
    gpio_axi #(
        .WIDTH (8)
    ) u_gpio (
        .clk_i    (clk_sys_i),
        .rst_ni   (rst_sys_ni),
        .gpio_io  (gpio_io),
        .awaddr_i (p_awaddr[3]), .awvalid_i (p_awvalid[3]), .awready_o (p_awready[3]),
        .wdata_i  (p_wdata[3]),  .wvalid_i  (p_wvalid[3]),  .wready_o  (p_wready[3]),
        .wstrb_i  (p_wstrb[3]),
        .bresp_o  (p_bresp[3]),  .bvalid_o  (p_bvalid[3]),  .bready_i  (p_bready[3]),
        .araddr_i (p_araddr[3]),
        .arvalid_i(p_arvalid[3]),.arready_o (p_arready[3]),
        .rdata_o  (p_rdata[3]),  .rresp_o   (p_rresp[3]),
        .rvalid_o (p_rvalid[3]), .rready_i  (p_rready[3])
    );

    // ---- slaves 4/5: serial link APB registers ----
`ifndef GENERIC_SOC_SIM
    // slink1 regs (same clock domain, NoRegCdc=1)
    logic        pb1_psel, pb1_penable, pb1_pwrite, pb1_pready, pb1_pslverr;
    logic [31:0] pb1_paddr, pb1_pwdata, pb1_prdata;
    logic [3:0]  pb1_pstrb;

    axi_lite_to_apb u_apb_bridge1 (
        .clk_i    (clk_sys_i),
        .rst_ni   (rst_sys_ni),
        .awaddr_i (p_awaddr[4]), .awvalid_i (p_awvalid[4]), .awready_o (p_awready[4]),
        .wdata_i  (p_wdata[4]),  .wvalid_i  (p_wvalid[4]),  .wready_o  (p_wready[4]),
        .wstrb_i  (p_wstrb[4]),
        .bresp_o  (p_bresp[4]),  .bvalid_o  (p_bvalid[4]),  .bready_i  (p_bready[4]),
        .araddr_i (p_araddr[4]),
        .arvalid_i(p_arvalid[4]),.arready_o (p_arready[4]),
        .rdata_o  (p_rdata[4]),  .rresp_o   (p_rresp[4]),
        .rvalid_o (p_rvalid[4]), .rready_i  (p_rready[4]),
        .paddr_o  (pb1_paddr), .psel_o (pb1_psel), .penable_o (pb1_penable),
        .pwrite_o (pb1_pwrite), .pwdata_o (pb1_pwdata), .pstrb_o (pb1_pstrb),
        .prdata_i (pb1_prdata), .pready_i (pb1_pready), .pslverr_i (pb1_pslverr)
    );

    assign slink1_apb_req.paddr   = pb1_paddr;
    assign slink1_apb_req.pprot   = '0;
    assign slink1_apb_req.psel    = pb1_psel;
    assign slink1_apb_req.penable = pb1_penable;
    assign slink1_apb_req.pwrite  = pb1_pwrite;
    assign slink1_apb_req.pwdata  = pb1_pwdata;
    assign slink1_apb_req.pstrb   = pb1_pstrb;
    assign pb1_prdata  = slink1_apb_rsp.prdata;
    assign pb1_pready  = slink1_apb_rsp.pready;
    assign pb1_pslverr = slink1_apb_rsp.pslverr;

    // slink2 regs (reg domain crossed inside the slink)
    logic        pb2_psel, pb2_penable, pb2_pwrite, pb2_pready, pb2_pslverr;
    logic [31:0] pb2_paddr, pb2_pwdata, pb2_prdata;
    logic [3:0]  pb2_pstrb;

    axi_lite_to_apb u_apb_bridge2 (
        .clk_i    (clk_sys_i),
        .rst_ni   (rst_sys_ni),
        .awaddr_i (p_awaddr[5]), .awvalid_i (p_awvalid[5]), .awready_o (p_awready[5]),
        .wdata_i  (p_wdata[5]),  .wvalid_i  (p_wvalid[5]),  .wready_o  (p_wready[5]),
        .wstrb_i  (p_wstrb[5]),
        .bresp_o  (p_bresp[5]),  .bvalid_o  (p_bvalid[5]),  .bready_i  (p_bready[5]),
        .araddr_i (p_araddr[5]),
        .arvalid_i(p_arvalid[5]),.arready_o (p_arready[5]),
        .rdata_o  (p_rdata[5]),  .rresp_o   (p_rresp[5]),
        .rvalid_o (p_rvalid[5]), .rready_i  (p_rready[5]),
        .paddr_o  (pb2_paddr), .psel_o (pb2_psel), .penable_o (pb2_penable),
        .pwrite_o (pb2_pwrite), .pwdata_o (pb2_pwdata), .pstrb_o (pb2_pstrb),
        .prdata_i (pb2_prdata), .pready_i (pb2_pready), .pslverr_i (pb2_pslverr)
    );

    assign slink2_apb_req.paddr   = pb2_paddr;
    assign slink2_apb_req.pprot   = '0;
    assign slink2_apb_req.psel    = pb2_psel;
    assign slink2_apb_req.penable = pb2_penable;
    assign slink2_apb_req.pwrite  = pb2_pwrite;
    assign slink2_apb_req.pwdata  = pb2_pwdata;
    assign slink2_apb_req.pstrb   = pb2_pstrb;
    assign pb2_prdata  = slink2_apb_rsp.prdata;
    assign pb2_pready  = slink2_apb_rsp.pready;
    assign pb2_pslverr = slink2_apb_rsp.pslverr;
`endif

    // ------------------------------------------------------------------
    // bring-up: sticky flags set by real AXI writes from the CPU
    // ------------------------------------------------------------------
    logic alive_q, banner_q;
    always_ff @(posedge clk_sys_i) begin
        if (!rst_sys_ni) begin
            alive_q  <= 1'b0;
            banner_q <= 1'b0;
        end else begin
            if (|p_awvalid & p_awvalid[2] & p_awready[2]) banner_q <= 1'b1;
            if (|p_awvalid) alive_q <= 1'b1;
        end
    end
    assign dbg_alive_led  = alive_q;
    assign dbg_banner_led = banner_q;

endmodule
