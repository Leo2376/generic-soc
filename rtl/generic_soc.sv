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
#(
    // clk_sys ticks per QSPI SCK phase (4 -> SCK = clk_sys/8);
    // sim builds may lower it to speed up long flash copies
    parameter int unsigned QspiSckDiv = 4
)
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
    // QSPI config flash (user access after configuration)
    output logic        qspi_cs_o,
    output logic        qspi_sclk_o,
    output logic        qspi_busy_o,  // CCLK three-state control (STARTUPE2)
    inout  wire  [3:0]  qspi_dq_io,
    // Ethernet (RMII, LAN8720A PHY on the Nexys4 DDR)
    input  logic        eth_ref_clk_i,   // clean 50 MHz reference (MMCM)
    output logic        eth_refclk_o,    // forwarded to the PHY
    output logic [1:0]  eth_txd_o,
    output logic        eth_txen_o,
    input  logic [1:0]  eth_rxd_i,
    input  logic        eth_crsdv_i,
    output logic        eth_rst_no,
    output logic        eth_mdc_o,
    inout  wire         eth_mdio_io,
    input  logic        eth_int_n_i,
    // interrupts out (for PLIC when integrated)
    output logic [63:0] mtime_o,
    output logic        mtip_o,
    output logic        msip_o,
    // diagnostics
    output logic        dbg_alive_led,
    output logic        dbg_banner_led,
    // bring-up probes (system bus activity)
    output logic        dbg_ar_hs,        // AXI AR handshake (system bus)
    output logic        dbg_ddr_ar_hs,    // AXI AR handshake (DDR egress)
    output logic        dbg_rom_rd,       // boot ROM read
    output logic        dbg_uart_wr,      // UART THR write
    output logic        dbg_uart_rd,      // UART reg read (LSR poll)
    output logic        dbg_ddr_aw_hs,    // slink2 out AW handshake (clk_link2)
    output logic        dbg_ddr_w_last,   // slink2 out W last beat
    output logic        dbg_ddr_b_hs,     // slink2 out B handshake (write resp)
    output logic        dbg_ddr_r_hs,     // slink2 out R handshake
    output logic [31:0] dbg_ddr_rdata,    // slink2 out R data
    output logic [31:0] dbg_ddr_raddr,    // slink2 out last AR addr
    output logic        dbg_ddr1_r_hs,    // host slink1 response R handshake (clk_sys)
    output logic [31:0] dbg_ddr1_rdata,   // host slink1 response R data
    output logic        dbg_ddr1_rlast,   // host slink1 response R last
    output logic        dbg_p0_aw_hs,     // demux port0 AW handshake (pre-slink)
    output logic        dbg_shim_aw_s,    // amo shim slave AW handshake (core in)
    output logic        dbg_shim_aw_m,    // amo shim master AW handshake (downstream)
    output logic        dbg_shim_b_m,     // amo shim master B handshake (write resp back)
    output logic        dbg_p0_w_last,    // demux port0 W last
    output logic [31:0] dbg_p0_aw_addr,   // demux port0 AW addr
    output logic [31:0] dbg_p0_w_data,    // demux port0 W data
    output logic [3:0]  dbg_p0_w_strb,    // demux port0 W strb
    output logic        dbg_p0_w_any,     // demux port0 W beat handshake
    output logic [7:0]  dbg_p0_w_len,     // demux port0 AW len
    output logic [2:0]  dbg_p0_aw_size,   // demux port0 AW size
    output logic        dbg_lite_ar_hs,   // AXI-Lite AR handshake (decoder in)
    output logic        dbg_lite_r_hs,    // AXI-Lite R response
    output logic        dbg_r_hs,         // R response back to core
    output logic        dbg_p1_ar,        // demux port1 AR handshake
    output logic        dbg_p1_ar_v,      // demux port1 AR valid (stuck?)
    output logic [31:0] dbg_ar_addr,      // last AR address (system bus)
    output logic [10:0] dbg_p_arvalid,    // decoder per-slave AR valid
    output logic [2:0]  dbg_aw_sel,       // decoder write slave select
    output logic [2:0]  dbg_aw_sel_q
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
    logic [1:0]        irq_levels;   // {S ext, M ext} from the PLIC
    logic              ipi, time_irq;
    logic [7:0]        plic_sources;
    logic              plic_irq_m, plic_irq_s;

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
        .time_val_i    ( mtime      ),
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

    // ------------------------------------------------------------------
    // AXI5 ATOP (RISC-V AMO) emulation. The downstream path (downsizer,
    // serial link, DDR) has no AXI5 atomic support: the core hangs
    // forever on the first AMO (kernel's amoor.d in set_cpu_online)
    // because the expected R(old data) response never comes back.
    // See rtl/amo_emul.sv for the read-modify-write emulation contract.
    // ------------------------------------------------------------------
    soc_axi64_req_t  cpu64_req;
    soc_axi64_resp_t cpu64_rsp;

`ifdef USE_CUSTOM_AMO
    amo_emul #(
        .axi_req_t    ( soc_axi64_req_t  ),
        .axi_resp_t   ( soc_axi64_resp_t ),
        .AxiIdWidth   ( AxiIdWidthSoC    ),
        .AxiAddrWidth ( AxiAddrWidthSoC  ),
        .AxiDataWidth ( AxiDataWidth64   )
    ) i_amo_emul (
        .clk_i      ( clk_sys_i  ),
        .rst_ni     ( rst_sys_ni ),
        .slv_req_i  ( cpu_req64  ),
        .slv_resp_o ( cpu_rsp64  ),
        .mst_req_o  ( cpu64_req  ),
        .mst_resp_i ( cpu64_rsp  )
    );
`else
    // PULP's AXI5 adapter, directly after the CVA6 bus interface and
    // before the 64->32 AXI downsizer.  Define USE_CUSTOM_AMO to compare
    // against the previous in-house shim, or PULP_USE_LRSC to include the
    // companion LR/SC adapter (axi_riscv_atomics = AMOS + LRSC).
`ifdef PULP_USE_LRSC
    pulp_atomics_bridge #(
`else
    pulp_amos_bridge #(
`endif
        .axi_req_t        ( soc_axi64_req_t  ),
        .axi_resp_t       ( soc_axi64_resp_t ),
        .AxiIdWidth       ( AxiIdWidthSoC    ),
        .AxiAddrWidth     ( AxiAddrWidthSoC  ),
        .AxiDataWidth     ( AxiDataWidth64   ),
        .AxiUserWidth     ( AxiUserWidthSoC  ),
        .AxiMaxWriteTxns  ( 1                ),
        .RiscvWordWidth   ( 64               )
    ) i_pulp_amos (
        .clk_i      ( clk_sys_i  ),
        .rst_ni     ( rst_sys_ni ),
        .slv_req_i  ( cpu_req64  ),
        .slv_resp_o ( cpu_rsp64  ),
        .mst_req_o  ( cpu64_req  ),
        .mst_resp_i ( cpu64_rsp  )
    );
`endif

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
        .slv_req_i  ( cpu64_req  ),
        .slv_resp_o ( cpu64_rsp  ),
        .mst_req_o  ( bus_req    ),
        .mst_resp_i ( bus_rsp    )
    );

    // ------------------------------------------------------------------
    // System bus routing (pulp axi_demux: response routing with ID prepend)
    // ------------------------------------------------------------------
    // Master port 0 = DDR window (full AXI4, 6-bit id)  -> serial link #1
    // Master port 1 = peripherals (AXI-Lite)            -> lite decoder
    soc_axi_req_t [1:0] demux_reqs;
    soc_axi_resp_t [1:0] demux_resps;

    axi_demux #(
        .AxiIdWidth   ( AxiIdWidthSoC ),
        .AtopSupport  ( 1'b1 ),
        .aw_chan_t    ( soc_axi_aw_chan_t ),
        .w_chan_t     ( soc_axi_w_chan_t ),
        .b_chan_t     ( soc_axi_b_chan_t ),
        .ar_chan_t    ( soc_axi_ar_chan_t ),
        .r_chan_t     ( soc_axi_r_chan_t ),
        .axi_req_t    ( soc_axi_req_t ),
        .axi_resp_t   ( soc_axi_resp_t ),
        .NoMstPorts   ( 2 ),
        .MaxTrans     ( 8 ),
        .AxiLookBits  ( 4 ),
        .UniqueIds    ( 1'b0 ),
        .SpillAw      ( 1'b1 ),
        .SpillW       ( 1'b0 ),
        .SpillB       ( 1'b0 ),
        .SpillAr      ( 1'b1 ),
        .SpillR       ( 1'b0 )
    ) i_axi_demux (
        .clk_i          ( clk_sys_i ),
        .rst_ni         ( rst_sys_ni ),
        .test_i         ( 1'b0 ),
        .slv_req_i      ( bus_req ),
        // select 0 = port 0 (DDR), 1 = port 1 (peripherals)
        .slv_aw_select_i( ~in_ddr(bus_req.aw.addr) ),
        .slv_ar_select_i( ~in_ddr(bus_req.ar.addr) ),
        .slv_resp_o     ( bus_rsp ),
        .mst_reqs_o     ( demux_reqs ),
        .mst_resps_i    ( demux_resps )
    );

    // ---- DDR port (port 0): full AXI4 ----
    soc_axi_req_t  ddr_req;
    soc_axi_resp_t ddr_rsp;
    assign ddr_req = demux_reqs[0];
    assign demux_resps[0] = ddr_rsp;

    // ---- Peripheral port (port 1): AXI4 -> AXI-Lite ----
    soc_axi_lite_req_t  lite_req;
    soc_axi_lite_resp_t lite_rsp;
    axi_to_axi_lite #(
        .AxiAddrWidth    ( AxiAddrWidthSoC ),
        .AxiDataWidth    ( AxiDataWidthSoC ),
        .AxiIdWidth      ( AxiIdWidthSoC ),
        .AxiUserWidth    ( AxiUserWidthSoC ),
        .AxiMaxWriteTxns ( 4 ),
        .AxiMaxReadTxns  ( 4 ),
        .FallThrough     ( 1'b1 ),
        .full_req_t      ( soc_axi_req_t ),
        .full_resp_t     ( soc_axi_resp_t ),
        .lite_req_t      ( soc_axi_lite_req_t ),
        .lite_resp_t     ( soc_axi_lite_resp_t )
    ) i_axi_to_lite (
        .clk_i      ( clk_sys_i ),
        .rst_ni     ( rst_sys_ni ),
        .test_i     ( 1'b0 ),
        .slv_req_i  ( demux_reqs[1] ),
        .slv_resp_o ( demux_resps[1] ),
        .mst_req_o  ( lite_req ),
        .mst_resp_i ( lite_rsp )
    );

    // ------------------------------------------------------------------
    // serial link pair (host = #1 in clk_sys, remote = #2 in clk_link2)
    // ------------------------------------------------------------------
    logic [NumChannels-1:0] slink1_rcv_clk, slink2_rcv_clk;
    logic [NumChannels-1:0][NumLanes-1:0] slink1_ddr_o, slink1_ddr_i;
    logic [NumChannels-1:0][NumLanes-1:0] slink2_ddr_o, slink2_ddr_i;

    soc_axi_req_t  slink2_out_req;
    soc_axi_resp_t slink2_out_rsp;

    // the remote die has no local AXI masters: idle request into slink2;
    // its response port is unused
    soc_axi_req_t  slink2_in_req;
    soc_axi_resp_t slink2_in_rsp;
    assign slink2_in_req = '0;

    apb_req_t  slink1_apb_req, slink2_apb_req;
    apb_resp_t slink1_apb_rsp, slink2_apb_rsp;

    // idle response for slink1's unused AXI master port (no local bus there)
    soc_axi_resp_t slink1_axi_out_rsp_idle;
    assign slink1_axi_out_rsp_idle = '{aw_ready: 1'b1, ar_ready: 1'b1, w_ready: 1'b1,
                                       b_valid: 1'b0, r_valid: 1'b0, default: '0};

`ifdef GENERIC_SOC_SIM
    // Simulation-only direct DDR path.  The serial-link pair models two
    // asynchronous dies and makes a full Linux boot unnecessarily slow;
    // the hardware branch below retains that path unchanged.
    assign slink2_out_req = ddr_req;
    assign ddr_rsp = slink2_out_rsp;
    axi_ram_model #(
        .NUM_WORDS (1 << 27)
    ) u_ddr_model (
        .clk_i  (clk_sys_i),
        .rst_ni (rst_sys_ni),
        .req_i  (slink2_out_req),
        .rsp_o  (slink2_out_rsp)
    );
`else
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
        .axi_out_req_o(slink2_out_req),
        .axi_out_rsp_i(slink2_out_rsp),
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

    // FPGA DDR back-end: the top-level wires slink2_out_* through the
    // 32->128 Xilinx DWC to the DDR2 MIG (ui_clk / clk_link2_i domain).
    assign ddr_req_o = slink2_out_req;
    assign slink2_out_rsp = ddr_rsp_i;
`endif

    // ------------------------------------------------------------------
    // Peripheral decode (AXI-Lite) + slaves
    // ------------------------------------------------------------------
    // slave index: 0 ROM, 1 CLINT, 2 UART, 3 GPIO, 4 slink1 regs,
    //              5 slink2 regs, 6 QSPI, 7 Ethernet, 8 PLIC, 9 DECERR
    logic [10:0][31:0] p_awaddr;  logic [10:0] p_awvalid;  logic [10:0] p_awready;
    logic [10:0][31:0] p_wdata;   logic [10:0] p_wvalid;   logic [10:0] p_wready;
    logic [10:0][3:0]  p_wstrb;
    logic [10:0]       p_bvalid;  logic [10:0] p_bready;   logic [10:0][1:0] p_bresp;
    logic [10:0][31:0] p_araddr;  logic [10:0] p_arvalid;  logic [10:0] p_arready;
    logic [10:0][31:0] p_rdata;   logic [10:0] p_rvalid;   logic [10:0] p_rready;
    logic [10:0][1:0]  p_rresp;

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
    // ---- slave 9: OC SRAM scratch ----
    scratch_ram_axi u_scratch (
        .clk_i    (clk_sys_i),
        .rst_ni   (rst_sys_ni),
        .awaddr_i (p_awaddr[9]), .awvalid_i (p_awvalid[9]), .awready_o (p_awready[9]),
        .wdata_i  (p_wdata[9]),  .wvalid_i  (p_wvalid[9]),  .wready_o  (p_wready[9]),
        .wstrb_i  (p_wstrb[9]),
        .bresp_o  (p_bresp[9]),  .bvalid_o  (p_bvalid[9]),  .bready_i  (p_bready[9]),
        .araddr_i (p_araddr[9]),
        .arvalid_i(p_arvalid[9]),.arready_o (p_arready[9]),
        .rdata_o  (p_rdata[9]),  .rresp_o   (p_rresp[9]),
        .rvalid_o (p_rvalid[9]), .rready_i  (p_rready[9])
    );

    // ---- slave 10: DECERR fallback (always ready, error response) ----
    always_comb begin
        p_awready[10] = 1'b1;
        p_wready[10]  = 1'b1;
        p_bvalid[10]  = 1'b1;   // immediate B response
        p_arready[10] = 1'b1;
        p_rvalid[10]  = 1'b1;   // immediate R response
        p_rdata[10]   = 32'h0;
        p_bresp[10]   = 2'b10;  // DECERR
        p_rresp[10]   = 2'b10;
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
        .CLK_HZ (30_000_000)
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
        .CLK_HZ (30_000_000),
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

    // ---- slave 6: QSPI config flash controller ----
    logic qspi_irq;
    qspi_axi #(.SCK_DIV(QspiSckDiv)) u_qspi (
        .clk_i    (clk_sys_i),
        .rst_ni   (rst_sys_ni),
        .awaddr_i (p_awaddr[6]), .awvalid_i (p_awvalid[6]), .awready_o (p_awready[6]),
        .wdata_i  (p_wdata[6]),  .wvalid_i  (p_wvalid[6]),  .wready_o  (p_wready[6]),
        .bresp_o  (p_bresp[6]),  .bvalid_o  (p_bvalid[6]),  .bready_i  (p_bready[6]),
        .araddr_i (p_araddr[6]),
        .arvalid_i(p_arvalid[6]),.arready_o (p_arready[6]),
        .rdata_o  (p_rdata[6]),  .rresp_o   (p_rresp[6]),
        .rvalid_o (p_rvalid[6]), .rready_i  (p_rready[6]),
        .qspi_cs_o   (qspi_cs_o),
        .qspi_sclk_o (qspi_sclk_o),
        .qspi_busy_o (qspi_busy_o),
        .qspi_dq_io  (qspi_dq_io),
        .irq_o       (qspi_irq)
    );

    // ---- slave 7: Ethernet (RMII MAC + ethoc-style registers) ----
    logic eth_irq;
    eth_rmii u_eth (
        .clk_i        (clk_sys_i),
        .rst_ni       (rst_sys_ni),
        .ref_clk_i    (eth_ref_clk_i),
        .awaddr_i     (p_awaddr[7]), .awvalid_i (p_awvalid[7]), .awready_o (p_awready[7]),
        .wdata_i      (p_wdata[7]),  .wvalid_i  (p_wvalid[7]),  .wready_o  (p_wready[7]),
        .bresp_o      (p_bresp[7]),  .bvalid_o  (p_bvalid[7]),  .bready_i  (p_bready[7]),
        .araddr_i     (p_araddr[7]),
        .arvalid_i    (p_arvalid[7]),.arready_o (p_arready[7]),
        .rdata_o      (p_rdata[7]),  .rresp_o   (p_rresp[7]),
        .rvalid_o     (p_rvalid[7]), .rready_i  (p_rready[7]),
        .eth_refclk_o (eth_refclk_o),
        .eth_txd_o    (eth_txd_o),
        .eth_txen_o   (eth_txen_o),
        .eth_rxd_i    (eth_rxd_i),
        .eth_crsdv_i  (eth_crsdv_i),
        .eth_rst_no   (eth_rst_no),
        .eth_mdc_o    (eth_mdc_o),
        .eth_mdio_io  (eth_mdio_io),
        .eth_int_n_i  (eth_int_n_i),
        .irq_o        (eth_irq)
    );

    // ---- slave 8: PLIC ----
    // sources: 1=UART, 2=ETH, 3=QSPI done (4..7 reserved)
    assign plic_sources = {4'b0000, qspi_irq, eth_irq, uart_irq_o, 1'b0};
    plic_min u_plic (
        .clk_i    (clk_sys_i),
        .rst_ni   (rst_sys_ni),
        .awaddr_i (p_awaddr[8]), .awvalid_i (p_awvalid[8]), .awready_o (p_awready[8]),
        .wdata_i  (p_wdata[8]),  .wvalid_i  (p_wvalid[8]),  .wready_o  (p_wready[8]),
        .bresp_o  (p_bresp[8]),  .bvalid_o  (p_bvalid[8]),  .bready_i  (p_bready[8]),
        .araddr_i (p_araddr[8]),
        .arvalid_i(p_arvalid[8]),.arready_o (p_arready[8]),
        .rdata_o  (p_rdata[8]),  .rresp_o   (p_rresp[8]),
        .rvalid_o (p_rvalid[8]), .rready_i  (p_rready[8]),
        .irq_sources_i (plic_sources),
        .irq_m_o       (plic_irq_m),
        .irq_s_o       (plic_irq_s)
    );
    assign irq_levels = {plic_irq_s, plic_irq_m};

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

    assign dbg_ar_hs     = bus_req.ar_valid  && bus_rsp.ar_ready;
    assign dbg_ddr_ar_hs = ddr_req.ar_valid  && ddr_rsp.ar_ready;
    assign dbg_rom_rd    = p_arvalid[0] && p_arready[0];
    assign dbg_uart_wr   = p_awvalid[2] && p_awready[2];
    assign dbg_uart_rd   = p_arvalid[2] && p_arready[2];

    assign dbg_ddr_aw_hs  = slink2_out_req.aw_valid && slink2_out_rsp.aw_ready;
    assign dbg_ddr_w_last = slink2_out_req.w_valid && slink2_out_rsp.w_ready && slink2_out_req.w.last;
    assign dbg_ddr_b_hs   = slink2_out_rsp.b_valid && slink2_out_req.b_ready;
    assign dbg_ddr_r_hs   = slink2_out_rsp.r_valid && slink2_out_req.r_ready;
    assign dbg_ddr_rdata  = slink2_out_rsp.r.data;
    assign dbg_ddr_raddr  = slink2_out_req.ar.addr;

    assign dbg_ddr1_r_hs   = ddr_req.r_ready && ddr_rsp.r_valid;
    assign dbg_ddr1_rdata  = ddr_rsp.r.data;
    assign dbg_ddr1_rlast  = ddr_rsp.r.last;

    assign dbg_p0_aw_hs   = ddr_req.aw_valid && ddr_rsp.aw_ready;
    assign dbg_shim_aw_s  = cpu_req64.aw_valid && cpu_rsp64.aw_ready;
    assign dbg_shim_aw_m  = cpu64_req.aw_valid && cpu64_rsp.aw_ready;
    assign dbg_shim_b_m   = cpu64_rsp.b_valid && cpu64_req.b_ready;
    assign dbg_p0_w_last  = ddr_req.w_valid && ddr_rsp.w_ready && ddr_req.w.last;
    assign dbg_p0_aw_addr = ddr_req.aw.addr;
    assign dbg_p0_w_data  = ddr_req.w.data;
    assign dbg_p0_w_strb  = ddr_req.w.strb;
    assign dbg_p0_w_any   = ddr_req.w_valid && ddr_rsp.w_ready;
    assign dbg_p0_w_len   = ddr_req.aw.len;
    assign dbg_p0_aw_size = ddr_req.aw.size;

    assign dbg_lite_ar_hs = lite_req.ar_valid && lite_rsp.ar_ready;
    assign dbg_lite_r_hs  = lite_rsp.r_valid  && lite_req.r_ready;
    assign dbg_r_hs       = bus_rsp.r_valid   && bus_req.r_ready;

    assign dbg_p1_ar   = demux_reqs[1].ar_valid && demux_resps[1].ar_ready;
    assign dbg_p1_ar_v = demux_reqs[1].ar_valid;
    assign dbg_ar_addr = bus_req.ar.addr;
    assign dbg_p_arvalid = p_arvalid;
    assign dbg_aw_sel = '0;
    assign dbg_aw_sel_q = '0;

endmodule
