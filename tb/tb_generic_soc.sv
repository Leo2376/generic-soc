// Simulation top for the generic SoC: CVA6 + serial link pair + AXI RAM
// standing in for the DDR2 MIG. UART TX is decoded and printed to the console.
`timescale 1ns/1ps

module tb_generic_soc;

    import generic_soc_pkg::*;

    localparam time TckSys   = 30ns;     // 33.33 MHz system domain (matches FPGA)
    localparam time TckLink2 = 21.6ns;   // remote die clock (independent phase)
    localparam int  UartCyc  = 289;      // 33.33 MHz / 115200
    localparam time TckRef   = 20ns;     // 50 MHz RMII reference
    localparam time Timeout  = 64'd15000000000; // 15 s: enough for a full (sim-accelerated) Linux boot

    logic clk_sys = 1'b0;
    logic clk_link2 = 1'b0;
    logic rst_n = 1'b0;

    always #(TckSys/2)   clk_sys   = ~clk_sys;
    always #(TckLink2/2) clk_link2 = ~clk_link2;

    logic uart_tx, uart_irq;
    logic uart_rx = 1'b1;

    wire [7:0] gpio;
    wire [5:0] sd_gpio;

    // QSPI flash pins (looped to the behavioral flash model). The SoC
    // exposes DQ as split o/oe/i signals; bridge them with a 4-bit
    // IOBUF-style mux onto the inout wire the flash model drives.
    logic qspi_cs, qspi_sclk;
    logic [3:0] qspi_dq_o, qspi_dq_oe, qspi_dq_i;
    wire [3:0] qspi_dq;
    genvar gi;
    generate for (gi = 0; gi < 4; gi++) begin : qspi_iobuf
        assign qspi_dq[gi]   = qspi_dq_oe[gi] ? qspi_dq_o[gi] : 1'bz;
        assign qspi_dq_i[gi] = qspi_dq[gi];
    end endgenerate

    // Ethernet RMII pins (loopback mode used for future tests; PHY idle:
    // crsdv low so the RX engine never starts)
    logic eth_refclk, eth_txen, eth_mdc, eth_rstn;
    logic [1:0] eth_txd;
    wire  [1:0] eth_rxd;
    logic eth_crsdv = 1'b0;
    logic eth_intn = 1'b1;
    wire  eth_mdio;

    soc_axi_req_t  ddr_req;
    soc_axi_resp_t ddr_rsp;
    logic [63:0] mtime;
    logic mtip, msip;
    logic dbg_alive, dbg_banner;

    generic_soc #(.QspiSckDiv(2)) dut (
        .clk_sys_i    (clk_sys),
        .rst_sys_ni   (rst_n),
        .clk_link2_i  (clk_link2),
        .rst_link2_ni (rst_n),
        .uart_rx_i    (uart_rx),
        .uart_tx_o    (uart_tx),
        .uart_irq_o   (uart_irq),
        .gpio_io      (gpio),
        .sd_gpio_io   (sd_gpio),
        .qspi_cs_o    (qspi_cs),
        .qspi_sclk_o  (qspi_sclk),
        .qspi_dq_o    (qspi_dq_o),
        .qspi_dq_oe   (qspi_dq_oe),
        .qspi_dq_i    (qspi_dq_i),
        .eth_ref_clk_i (eth_refclk),
        .eth_refclk_o  (),
        .eth_txd_o     (eth_txd),
        .eth_txen_o    (eth_txen),
        .eth_rxd_i     (eth_rxd),
        .eth_crsdv_i   (eth_crsdv),
        .eth_rst_no    (eth_rstn),
        .eth_mdc_o     (eth_mdc),
        .eth_mdio_io   (eth_mdio),
        .eth_int_n_i   (eth_intn),
        .mtime_o      (mtime),
        .mtip_o       (mtip),
        .msip_o       (msip),
        .dbg_alive_led  (dbg_alive),
        .dbg_banner_led (dbg_banner)
    );

    // 50 MHz RMII reference in sim
    always #(TckRef/2) eth_refclk = ~eth_refclk;

    // behavioral SPI-mode SD card on the microSD GPIO bank
    sd_spi_model u_sd_model (.sd_io(sd_gpio));

    // behavioral QSPI flash model (loader reads kernel/initramfs from it)
`ifndef FLASH_HEX_FILE
`define FLASH_HEX_FILE "flash.hex"
`endif
    sim_flash #(.NUM_WORDS(1 << 22), .QU_EN(1'b1)) u_flash_model (
        .clk_i  (clk_sys),
        .cs_ni  (qspi_cs),
        .sck_i  (qspi_sclk),
        .dq_io  (qspi_dq)
    );

    // DDR model (in sim the SoC wires slink2's AXI out to this internally? No:
    // the model is inside the SoC under GENERIC_SOC_SIM; these ports idle)
    assign ddr_rsp = '0;

    // console output comes from the THR-write probe below (authoritative)


    // ---- reset + supervision ----
    initial begin
        repeat (10) @(posedge clk_sys);
        rst_n = 1'b1;
        $display("[TB] reset released at %0t", $time);
    end

    initial begin
        #Timeout;
        $display("\n[TB] TIMEOUT after %0t; alive=%b banner=%b mtime=%0t",
                 $time, dbg_alive, dbg_banner, mtime);
        $display("[TB] bus stats: ar=%0d (ddr=%0d) lite_ar=%0d rom_rd=%0d lite_r=%0d r_back=%0d uart_wr=%0d uart_rd=%0d p1_ar=%0d p1_ar_v=%0d last_ar_addr=0x%08x | ddr: aw=%0d w_last=%0d w_total=%0d r=%0d last_rdata=%h last_araddr=%h",
                 ar_cnt, ar_ddr_cnt, lite_ar_cnt, rom_rd_cnt, lite_r_cnt, r_cnt, wr_cnt, uart_rd_cnt, p1_ar_cnt, p1_ar_v_cnt, ar_addr_s,
                 ddr_aw_cnt, ddr_w_cnt, ddr_w_total, ddr_r_cnt, ddr_rdata_s, ddr_araddr_s);
        $display("[TB] ddr model words 0..7 = %h %h %h %h %h %h %h %h (exp: 12345678 0 0 0 0 1 2 3)",
                 memw[0], memw[1], memw[2], memw[3], memw[4], memw[5], memw[6], memw[7]);
        $display("[TB] last AR per-slave valid: %b", p_arv_s);
        $finish;
    end

    // ---- system-bus trace (32-bit AXI: peripherals + DDR egress) ----
    always @(posedge clk_sys) begin
        if (rst_n) begin
            if (dut.u_core.bus_req.ar_valid && dut.u_core.bus_rsp.ar_ready)
                $display("[BUS] AR id=%0d addr=%h len=%0d t=%0t",
                         dut.u_core.bus_req.ar.id, dut.u_core.bus_req.ar.addr,
                         dut.u_core.bus_req.ar.len, $time);
            if (dut.u_core.bus_req.aw_valid && dut.u_core.bus_rsp.aw_ready)
                $display("[BUS] AW id=%0d addr=%h len=%0d t=%0t",
                         dut.u_core.bus_req.aw.id, dut.u_core.bus_req.aw.addr,
                         dut.u_core.bus_req.aw.len, $time);
            if (dut.u_core.bus_rsp.r_valid && dut.u_core.bus_req.r_ready)
                $display("[BUS] R  id=%0d data=%h last=%b t=%0t",
                         dut.u_core.bus_rsp.r.id, dut.u_core.bus_rsp.r.data,
                         dut.u_core.bus_rsp.r.last, $time);
            if (dut.u_core.bus_rsp.b_valid && dut.u_core.bus_req.b_ready)
                $display("[BUS] B  id=%0d t=%0t", dut.u_core.bus_rsp.b.id, $time);
        end
    end

    // ---- progress heartbeat: sim time, DDR write count, kernel copy ----
    // markers (first/last word of the Image copy at 0x80200000..+0x3C2A00)
    longint unsigned hb_cnt = 0;
    reg mmu_dump_done = 0;
    longint unsigned last_satp = 0;
    always @(posedge clk_sys) begin
        if (rst_n) begin
            // track every satp change (kernel paging_init switches tables)
            if (dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.satp_q !== last_satp) begin
                last_satp = dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.satp_q;
                $display("[SATP] satp=%h pc=%h t=%0t ddr@803cc000..1f: %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x",
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.satp_q,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit,
                         $time,
                         dut.u_core.u_ddr_model.mem[32'h3cc000], dut.u_core.u_ddr_model.mem[32'h3cc001],
                         dut.u_core.u_ddr_model.mem[32'h3cc002], dut.u_core.u_ddr_model.mem[32'h3cc003],
                         dut.u_core.u_ddr_model.mem[32'h3cc004], dut.u_core.u_ddr_model.mem[32'h3cc005],
                         dut.u_core.u_ddr_model.mem[32'h3cc006], dut.u_core.u_ddr_model.mem[32'h3cc007],
                         dut.u_core.u_ddr_model.mem[32'h3cc008], dut.u_core.u_ddr_model.mem[32'h3cc009],
                         dut.u_core.u_ddr_model.mem[32'h3cc00a], dut.u_core.u_ddr_model.mem[32'h3cc00b],
                         dut.u_core.u_ddr_model.mem[32'h3cc00c], dut.u_core.u_ddr_model.mem[32'h3cc00d],
                         dut.u_core.u_ddr_model.mem[32'h3cc00e], dut.u_core.u_ddr_model.mem[32'h3cc00f],
                         dut.u_core.u_ddr_model.mem[32'h3cc010], dut.u_core.u_ddr_model.mem[32'h3cc011],
                         dut.u_core.u_ddr_model.mem[32'h3cc012], dut.u_core.u_ddr_model.mem[32'h3cc013],
                         dut.u_core.u_ddr_model.mem[32'h3cc014], dut.u_core.u_ddr_model.mem[32'h3cc015],
                         dut.u_core.u_ddr_model.mem[32'h3cc016], dut.u_core.u_ddr_model.mem[32'h3cc017],
                         dut.u_core.u_ddr_model.mem[32'h3cc018], dut.u_core.u_ddr_model.mem[32'h3cc019],
                         dut.u_core.u_ddr_model.mem[32'h3cc01a], dut.u_core.u_ddr_model.mem[32'h3cc01b],
                         dut.u_core.u_ddr_model.mem[32'h3cc01c], dut.u_core.u_ddr_model.mem[32'h3cc01d],
                         dut.u_core.u_ddr_model.mem[32'h3cc01e], dut.u_core.u_ddr_model.mem[32'h3cc01f]);
            end
            hb_cnt++;
            if (!mmu_dump_done &&
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.satp_q.mode == 4'd8 &&
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.satp_q[55:0] != '0) begin
                mmu_dump_done <= 1'b1;
                $display("[TB] MMU-on satp=%h pc=%h",
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.satp_q,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit);
                $display("[TB] ddr@803ce380..9f: %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x",
                         dut.u_core.u_ddr_model.mem[32'h3ce380], dut.u_core.u_ddr_model.mem[32'h3ce381],
                         dut.u_core.u_ddr_model.mem[32'h3ce382], dut.u_core.u_ddr_model.mem[32'h3ce383],
                         dut.u_core.u_ddr_model.mem[32'h3ce384], dut.u_core.u_ddr_model.mem[32'h3ce385],
                         dut.u_core.u_ddr_model.mem[32'h3ce386], dut.u_core.u_ddr_model.mem[32'h3ce387],
                         dut.u_core.u_ddr_model.mem[32'h3ce388], dut.u_core.u_ddr_model.mem[32'h3ce389],
                         dut.u_core.u_ddr_model.mem[32'h3ce38a], dut.u_core.u_ddr_model.mem[32'h3ce38b],
                         dut.u_core.u_ddr_model.mem[32'h3ce38c], dut.u_core.u_ddr_model.mem[32'h3ce38d],
                         dut.u_core.u_ddr_model.mem[32'h3ce38e], dut.u_core.u_ddr_model.mem[32'h3ce38f]);
                $display("[TB] ddr@803ce3a0..bf: %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x %02x",
                         dut.u_core.u_ddr_model.mem[32'h3ce3a0], dut.u_core.u_ddr_model.mem[32'h3ce3a1],
                         dut.u_core.u_ddr_model.mem[32'h3ce3a2], dut.u_core.u_ddr_model.mem[32'h3ce3a3],
                         dut.u_core.u_ddr_model.mem[32'h3ce3a4], dut.u_core.u_ddr_model.mem[32'h3ce3a5],
                         dut.u_core.u_ddr_model.mem[32'h3ce3a6], dut.u_core.u_ddr_model.mem[32'h3ce3a7],
                         dut.u_core.u_ddr_model.mem[32'h3ce3a8], dut.u_core.u_ddr_model.mem[32'h3ce3a9],
                         dut.u_core.u_ddr_model.mem[32'h3ce3aa], dut.u_core.u_ddr_model.mem[32'h3ce3ab],
                         dut.u_core.u_ddr_model.mem[32'h3ce3ac], dut.u_core.u_ddr_model.mem[32'h3ce3ad],
                         dut.u_core.u_ddr_model.mem[32'h3ce3ae], dut.u_core.u_ddr_model.mem[32'h3ce3af]);
            end
            if (hb_cnt % 32'd5000 == 0)
                $display("[HB] t=%0t ddr_w=%0d satpm=%0d pc=%h | uc_fsm=%0d ucop=%0h ucaddr=%h uc_v=%b | dcrd v/r=%b%b dcwr v/r=%b%b | axi ar v/r=%b%b aw=%b w=%b | sc=%h sepc=%h stval=%h sie=%b prv=%0d eret=%b ptwreq=%h ld=%h%h st=%h%h amo=%h%h",
                         $time, ddr_w_cnt,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.satp_q.mode,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit,
                         dut.u_core.i_cva6.i_cva6.gen_cache_subsystem.i_cache_subsystem.i_dcache.i_hpdcache.hpdcache_uc_i.uc_fsm_q,
                         dut.u_core.i_cva6.i_cva6.gen_cache_subsystem.i_cache_subsystem.i_dcache.i_hpdcache.uc_req_op,
                         dut.u_core.i_cva6.i_cva6.gen_cache_subsystem.i_cache_subsystem.i_dcache.i_hpdcache.uc_req_addr,
                         dut.u_core.i_cva6.i_cva6.gen_cache_subsystem.i_cache_subsystem.i_dcache.i_hpdcache.uc_req_valid,
                         dut.u_core.i_cva6.i_cva6.gen_cache_subsystem.i_cache_subsystem.dcache_read_valid,
                         dut.u_core.i_cva6.i_cva6.gen_cache_subsystem.i_cache_subsystem.dcache_read_ready,
                         dut.u_core.i_cva6.i_cva6.gen_cache_subsystem.i_cache_subsystem.dcache_write_valid,
                         dut.u_core.i_cva6.i_cva6.gen_cache_subsystem.i_cache_subsystem.dcache_write_ready,
                         dut.u_core.cpu_req.ar_valid, dut.u_core.cpu_rsp.ar_ready,
                         dut.u_core.cpu_req.aw_valid, dut.u_core.cpu_req.w_valid,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.scause_q,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.sepc_q,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.stval_q,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.mstatus_q.sie,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.priv_lvl_o,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.eret_o,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ypb_mmu_ptw_req_o,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ypb_load_req_o,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ypb_load_rsp_i,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_store_unit.ypb_store_req_o,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_store_unit.ypb_store_rsp_i,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.ypb_amo_req_o,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.ypb_amo_rsp_i);
        end
    end

    // ---- per-trap logging: exception pulses into CSR file ----
    int unsigned trp_cnt = 0;
    always @(posedge clk_sys) begin
        if (rst_n && dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.ex_i.valid) begin
            trp_cnt++;
            if (trp_cnt <= 40 || trp_cnt % 500 == 0)
                $display("[TRP] n=%0d t=%0t pc=%h cause=%0d tval=%h md=%b",
                    trp_cnt, $time,
                    dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.pc_i,
                    dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.ex_i.cause,
                    dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.ex_i.tval,
                    dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.medeleg_q[6'(dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.ex_i.cause[5:0])]);
        end
    end

    // ---- PTW memory-read tracing: root/next-level PTE reads ----
    always @(posedge clk_sys) begin
        if (rst_n &&
            dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ypb_mmu_ptw_req_o.vreq &&
            dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ypb_mmu_ptw_rsp_i.pgnt)
            $display("[PTW] paddr=%h vaddr=%h we=%b satp=%h t=%0t",
                     dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ypb_mmu_ptw_req_o.paddr,
                     dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ypb_mmu_ptw_req_o.vaddr,
                     dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ypb_mmu_ptw_req_o.we,
                     dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.satp_q,
                     $time);
    end

    // sim-only kernel preload: the boot ROM's 4 MB QSPI copy is validated on
    // hardware (32 s); skip it in sim (the ROM's polling loop would burn
    // hours) and place the Image at 0x80200000 directly.
`ifdef KERNEL_HEX_FILE
    initial begin
        $readmemh(`KERNEL_HEX_FILE, dut.u_core.u_ddr_model.mem, 32'h200000);
        $display("[TB] kernel preloaded: %h %h %h %h",
                 dut.u_core.u_ddr_model.mem[32'h200000], dut.u_core.u_ddr_model.mem[32'h200001],
                 dut.u_core.u_ddr_model.mem[32'h200002], dut.u_core.u_ddr_model.mem[32'h200003]);
    end
`endif

    // sim-only kernel preload: the boot ROM's 4 MB QSPI copy is validated on
    // hardware (32 s); skip it in sim (the ROM's polling loop would burn
    // hours) and place the Image at 0x80200000 directly.
`ifdef KERNEL_HEX_FILE
    initial $readmemh(`KERNEL_HEX_FILE, dut.u_core.u_ddr_model.mem, 32'h200000);
`endif

    // TEMP: trace QSPI transfer starts (CTRL register writes) -- shows each
    // qspi_read call (addr/len) and whether the copy is advancing at all
    always @(posedge clk_sys) begin
        if (rst_n && dut.u_core.u_qspi.start_pulse)
            $display("[QSPI] start ctrl=%h addr=%h len=%h @%0t",
                     dut.u_core.u_qspi.ctrl_q, dut.u_core.u_qspi.addr_q_reg,
                     dut.u_core.u_qspi.len_q_reg, $time);
    end

    // TEMP: trace AXI transactions at the CVA6 port (id + addr) around the
    // AMO stall: shows whether the UC read was issued and if a response came
    logic ar_pend, aw_pend;
    always @(posedge clk_sys) begin
        if (rst_n) begin
            if (dut.u_core.cpu_req.ar_valid && dut.u_core.cpu_rsp.ar_ready && !ar_pend) begin
                ar_pend <= 1'b1;
                $display("[AXI] AR id=%0d addr=%h len=%0d t=%0t", dut.u_core.cpu_req.ar.id,
                         dut.u_core.cpu_req.ar.addr, dut.u_core.cpu_req.ar.len, $time);
            end
            if (!dut.u_core.cpu_req.ar_valid) ar_pend <= 1'b0;
            if (dut.u_core.cpu_rsp.r_valid && dut.u_core.cpu_rsp.r.last) begin
                ar_pend <= 1'b0;
                $display("[AXI] R  id=%0d t=%0t", dut.u_core.cpu_rsp.r.id, $time);
            end
            if (dut.u_core.cpu_req.aw_valid && dut.u_core.cpu_rsp.aw_ready && !aw_pend) begin
                aw_pend <= 1'b1;
                $display("[AXI] AW id=%0d addr=%h atop=%h t=%0t", dut.u_core.cpu_req.aw.id,
                         dut.u_core.cpu_req.aw.addr, dut.u_core.cpu_req.aw.atop, $time);
            end
            if (!dut.u_core.cpu_req.aw_valid) aw_pend <= 1'b0;
            if (dut.u_core.cpu_rsp.b_valid) begin
                aw_pend <= 1'b0;
                $display("[AXI] B  id=%0d t=%0t", dut.u_core.cpu_rsp.b.id, $time);
            end
        end
    end

    // watch for the GPIO pattern the boot stub writes (0xAA)
    logic gpio_seen = 1'b0;
    always @(posedge clk_sys) begin
        if (rst_n && dut.u_core.u_gpio.oe_q == 8'hFF && dut.u_core.u_gpio.out_q == 8'haa && !gpio_seen) begin
            gpio_seen = 1'b1;
            $display("[TB] GPIO pattern 0xAA seen at %0t", $time);
        end
    end

    // ---- bring-up diagnostics: count bus activity ----
    longint unsigned ar_cnt, ar_ddr_cnt, rom_rd_cnt, wr_cnt;
    longint unsigned lite_ar_cnt, lite_r_cnt, r_cnt;
    longint unsigned p1_ar_cnt, p1_ar_v_cnt, uart_rd_cnt;
    // DDR model side probes (clk_link2 domain)
    logic [31:0] ddr_aw_cnt, ddr_w_cnt, ddr_r_cnt, ddr_rdata_s, ddr_araddr_s;
    int r2_cnt = 0, w2_cnt = 0;
    logic [31:0] ddr_w_total;
    always @(posedge clk_link2) begin
        if (rst_n) begin
            if (dut.dbg_ddr_aw_hs)  ddr_aw_cnt <= ddr_aw_cnt + 1;
            if (dut.dbg_ddr_w_last) ddr_w_cnt  <= ddr_w_cnt + 1;
            if (dut.u_core.ddr_req.w_valid && dut.u_core.ddr_rsp.w_ready) begin
                ddr_w_total <= ddr_w_total + 1;
            end
            if (dut.dbg_ddr_r_hs) begin
                ddr_r_cnt   <= ddr_r_cnt + 1;
                ddr_rdata_s <= dut.dbg_ddr_rdata;
            end
            if (dut.u_core.ddr_req.ar_valid) ddr_araddr_s <= dut.dbg_ddr_raddr;
        end
    end

    logic [31:0] memw [8];
    always @(posedge clk_link2) begin
        for (int w = 0; w < 8; w++)
            memw[w] <= {dut.u_core.u_ddr_model.mem[4*w+3], dut.u_core.u_ddr_model.mem[4*w+2],
                        dut.u_core.u_ddr_model.mem[4*w+1], dut.u_core.u_ddr_model.mem[4*w]};
    end

    logic [31:0] ar_addr_s;
    logic [10:0] p_arv_s;
    always @(posedge clk_sys) if (dut.dbg_ar_hs) begin ar_addr_s = dut.dbg_ar_addr; p_arv_s = dut.dbg_p_arvalid; end
    initial {ar_cnt, ar_ddr_cnt, rom_rd_cnt, wr_cnt, lite_ar_cnt, lite_r_cnt, r_cnt, p1_ar_cnt, p1_ar_v_cnt, uart_rd_cnt} = '0;
    always @(posedge clk_sys) begin
        if (rst_n) begin
            if (dut.dbg_ar_hs)        ar_cnt++;
            if (dut.dbg_ddr_ar_hs)    ar_ddr_cnt++;
            if (dut.dbg_rom_rd)       rom_rd_cnt++;
            if (dut.dbg_uart_wr)      wr_cnt++;
            if (dut.dbg_uart_rd)      uart_rd_cnt++;
            if (dut.dbg_lite_ar_hs)   lite_ar_cnt++;
            if (dut.dbg_lite_r_hs)    lite_r_cnt++;
            if (dut.dbg_r_hs)         r_cnt++;
            if (dut.dbg_p1_ar)        p1_ar_cnt++;
            if (dut.dbg_p1_ar_v)      p1_ar_v_cnt++;
        end
    end

    // capture UART transmit bytes as written to THR (authoritative output)
    always @(posedge clk_sys) begin
        if (rst_n && dut.u_core.u_uart.wr_pulse && dut.u_core.u_uart.awaddr_q[2:0] == 3'b000 &&
            dut.u_core.u_uart.lcr_q[7] == 1'b0) begin
            $write("%c", dut.u_core.u_uart.wdata_q[7:0]);
            if (dut.u_core.u_uart.wdata_q[7:0] == "\n") $fflush();
        end
    end

    // TEMP: decode the actual TX line (over UART_TXDBG=1 builds only)
`ifdef UART_TXDBG
    task automatic tx_decode;
        logic [7:0] b;
        forever begin
            @(negedge uart_tx);
            #(TckSys * UartCyc / 2);
            if (uart_tx != 1'b0) continue;
            for (int i = 0; i < 8; i++) begin
                #(TckSys * UartCyc);
                b[i] = uart_tx;
            end
            #(TckSys * UartCyc);
            $display("[TXLINE] %c", b);
        end
    endtask
    initial begin tx_decode(); end
`endif


    // success banner: report, keep simulating so the DDR smoke test runs
    initial begin
        wait (dbg_banner === 1'b1);
        $display("\n[TB] PASS: UART banner written at %0t", $time);
    end

endmodule
