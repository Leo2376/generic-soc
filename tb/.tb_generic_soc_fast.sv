// Simulation top for the generic SoC: CVA6 + serial link pair + AXI RAM
// standing in for the DDR2 MIG. UART TX is decoded and printed to the console.
`timescale 1ns/1ps

module tb_generic_soc;

    import generic_soc_pkg::*;

    localparam time TckSys   = 33.333333ns; // 30 MHz system domain (matches FPGA)
    localparam time TckLink2 = 21.6ns;   // remote die clock (independent phase)
    localparam int  UartCyc  = 321;      // 30 MHz / 115200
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

    // QSPI flash pins (looped to the behavioral flash model)
    logic qspi_cs, qspi_sclk;
    wire [3:0] qspi_dq;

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
        .qspi_cs_o    (qspi_cs),
        .qspi_sclk_o  (qspi_sclk),
        .qspi_dq_io   (qspi_dq),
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


    // ---- reset + supervision (minimal boot-test bench) ----
    initial begin
        repeat (10) @(posedge clk_sys);
        rst_n = 1'b1;
        $display("[TB] reset released at %0t", $time);
    end

    initial begin
        #Timeout;
        $display("[TB] TIMEOUT after %0t; alive=%b banner=%b mtime=%0t",
                 $time, dbg_alive, dbg_banner, mtime);
        $finish;
    end

`ifdef KERNEL_HEX_FILE
    initial $readmemh(`KERNEL_HEX_FILE, dut.u_core.u_ddr_model.mem, 32'h200000);
`endif

    // Lightweight progress and UART tracing for boot tests.
    longint unsigned fast_hb_cnt = 0;
    longint unsigned fast_uart_cnt = 0;
    always @(posedge clk_sys) begin
        if (rst_n) begin
            fast_hb_cnt = fast_hb_cnt + 1;
            if ((fast_hb_cnt % 10000) == 0)
                $display("[HB] t=%0t pc=%h uart=%0d", $time,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit, fast_uart_cnt);
            if (dut.u_core.u_uart.wr_pulse && dut.u_core.u_uart.awaddr_q[2:0] == 3'b000 &&
                dut.u_core.u_uart.lcr_q[7] == 1'b0) begin
                fast_uart_cnt = fast_uart_cnt + 1;
                $display("[UART] %c", dut.u_core.u_uart.wdata_q[7:0]);
            end
            // last AXI-Lite AR/AW accepted by the decoder (stall debug)
            if (dut.u_core.u_decoder.arvalid_i && dut.u_core.u_decoder.arready_o)
                $display("[LITE] AR %h", dut.u_core.u_decoder.araddr_i);
            if (dut.u_core.u_decoder.awvalid_i && dut.u_core.u_decoder.awready_o)
                $display("[LITE] AW %h", dut.u_core.u_decoder.awaddr_i);
        end
    end

`ifdef TRACE_BOOT
    logic [63:0] trace_last_pc = '0;
    bit trace_mem_dump_done = 1'b0;
    always @(posedge clk_sys) begin
        if (rst_n) begin
            if (dut.u_core.cpu_req.ar_valid && dut.u_core.cpu_rsp.ar_ready &&
                dut.u_core.cpu_req.ar.addr[31:0] >= 32'h0086b000 &&
                dut.u_core.cpu_req.ar.addr[31:0] <= 32'h0086d000)
                $display("[CPUAR] addr=%h size=%0d len=%0d id=%0d t=%0t", dut.u_core.cpu_req.ar.addr,
                         dut.u_core.cpu_req.ar.size, dut.u_core.cpu_req.ar.len, dut.u_core.cpu_req.ar.id, $time);
            if (dut.u_core.bus_req.ar_valid && dut.u_core.bus_rsp.ar_ready &&
                dut.u_core.bus_req.ar.addr >= 32'h0086b000 && dut.u_core.bus_req.ar.addr <= 32'h0086d000)
                $display("[BUSAR] addr=%h size=%0d len=%0d id=%0d t=%0t", dut.u_core.bus_req.ar.addr,
                         dut.u_core.bus_req.ar.size, dut.u_core.bus_req.ar.len, dut.u_core.bus_req.ar.id, $time);
            if (dut.u_core.ddr_req.ar_valid && dut.u_core.ddr_rsp.ar_ready &&
                dut.u_core.ddr_req.ar.addr >= 32'h0086b000 && dut.u_core.ddr_req.ar.addr <= 32'h0086d000)
                $display("[DDRAR] addr=%h size=%0d len=%0d id=%0d t=%0t", dut.u_core.ddr_req.ar.addr,
                         dut.u_core.ddr_req.ar.size, dut.u_core.ddr_req.ar.len, dut.u_core.ddr_req.ar.id, $time);
            if (dut.u_core.ddr_rsp.r_valid && dut.u_core.ddr_req.r_ready &&
                dut.u_core.u_ddr_model.rd_addr_q >= 32'h0086b000 &&
                dut.u_core.u_ddr_model.rd_addr_q <= 32'h0086d000)
                $display("[DDRR] data=%h id=%0d last=%b ar=%h t=%0t", dut.u_core.ddr_rsp.r.data,
                         dut.u_core.ddr_rsp.r.id, dut.u_core.ddr_rsp.r.last, dut.u_core.u_ddr_model.rd_addr_q, $time);
            if (dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit != trace_last_pc) begin
                trace_last_pc = dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit;
                if (trace_last_pc == 64'hffffffff800147da ||
                    trace_last_pc == 64'hffffffff80014858 ||
                    trace_last_pc == 64'hffffffff80014856 ||
                    trace_last_pc == 64'hffffffff800148a8 ||
                    trace_last_pc == 64'hffffffff800148d8 ||
                    trace_last_pc == 64'hffffffff8001d228)
                    $display("[PC] pc=%h t=%0t", trace_last_pc, $time);
            end
            if (dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex == 64'hffffffff80014858 ||
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex == 64'hffffffff800148a8 ||
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex == 64'hffffffff800148d8) begin
                $display("[DEC] pc=%h instr=%h op=%0d be=%h vaddr=%h data=%h", 
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.id_stage_i.instruction_deco[0],
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.operation,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.be,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.vaddr,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.data);
            end
            if (dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ypb_load_rsp_i.rvalid &&
                (dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ypb_load_rsp_i.rdata == 64'h000000000087c880 ||
                 dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ypb_load_rsp_i.rdata == 64'hffffffd60087c880))
                $display("[LDR] data=%h rid=%0d t=%0t",
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ypb_load_rsp_i.rdata,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ypb_load_rsp_i.rid, $time);
            // Exact worker->task/pool accesses.  The old data-only LDR probe
            // also matched unrelated loads and could not identify the culprit.
            if (dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.valid &&
                (dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.vaddr == 64'hffffffd60086be40 ||
                 dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.vaddr == 64'hffffffd60086be48)) begin
                $display("[LSUCTL] pc_id_ex=%h pc_commit=%h vaddr=%h data=%h be=%h op=%0d fu=%0d trans=%0d paddr=%h st_data=%h st_be=%h st_size=%0d t=%0t",
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.vaddr,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.data,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.be,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.operation,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.fu,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.trans_id,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_store_unit.paddr_i,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_store_unit.st_data,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_store_unit.st_be,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_store_unit.st_data_size, $time);
            end
            if (dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ypb_load_rsp_i.rvalid &&
                (dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ldbuf_rdata.vaddr == 64'hffffffd60086be40 ||
                 dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ldbuf_rdata.vaddr == 64'hffffffd60086be48)) begin
                $display("[LSURSP] pc_id_ex=%h pc_commit=%h vaddr=%h op=%0d rid=%0d rdata=%h result=%h valid=%b t=%0t",
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ldbuf_rdata.vaddr,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ldbuf_rdata.operation,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ypb_load_rsp_i.rid,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.ypb_load_rsp_i.rdata,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.result_o,
                         dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.i_load_unit.valid_o, $time);
            end
            if (!trace_mem_dump_done &&
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit == 64'hffffffff8001d228) begin
                trace_mem_dump_done = 1'b1;
                $display("[MEM] worker50=%02x %02x %02x %02x %02x %02x %02x %02x worker58=%02x %02x %02x %02x %02x %02x %02x %02x",
                         dut.u_core.u_ddr_model.mem[32'h06be40], dut.u_core.u_ddr_model.mem[32'h06be41],
                         dut.u_core.u_ddr_model.mem[32'h06be42], dut.u_core.u_ddr_model.mem[32'h06be43],
                         dut.u_core.u_ddr_model.mem[32'h06be44], dut.u_core.u_ddr_model.mem[32'h06be45],
                         dut.u_core.u_ddr_model.mem[32'h06be46], dut.u_core.u_ddr_model.mem[32'h06be47],
                         dut.u_core.u_ddr_model.mem[32'h06be48], dut.u_core.u_ddr_model.mem[32'h06be49],
                         dut.u_core.u_ddr_model.mem[32'h06be4a], dut.u_core.u_ddr_model.mem[32'h06be4b],
                         dut.u_core.u_ddr_model.mem[32'h06be4c], dut.u_core.u_ddr_model.mem[32'h06be4d],
                         dut.u_core.u_ddr_model.mem[32'h06be4e], dut.u_core.u_ddr_model.mem[32'h06be4f]);
            end
        end
    end
`endif

`ifdef PULP_AMO_TRACE
    int unsigned pulp_trace_n = 0;
    always @(posedge clk_sys) begin
        if (rst_n && pulp_trace_n < 160 &&
            ((dut.u_core.i_pulp_amos.i_axi_riscv_amos.addr_q == 32'h20001200) ||
             (dut.u_core.cpu_req64.aw_valid && dut.u_core.cpu_req64.aw.addr == 32'h20001200))) begin
            $display("[PULP] n=%0d inAW=%b/%b atop=%h addr=%h size=%0d id=%0d inW=%b/%b data=%h strb=%h | st=%0d,%0d,%0d,%0d,%0d atopv=%0d addrq=%h idq=%0d sizeq=%0d | outAR=%b/%b addr=%h size=%0d id=%0d outR=%b/%b data=%h id=%0d outAW=%b/%b outW=%b/%b data=%h B=%b/%b t=%0t",
                pulp_trace_n,
                dut.u_core.cpu_req64.aw_valid, dut.u_core.cpu_rsp64.aw_ready,
                dut.u_core.cpu_req64.aw.atop, dut.u_core.cpu_req64.aw.addr,
                dut.u_core.cpu_req64.aw.size, dut.u_core.cpu_req64.aw.id,
                dut.u_core.cpu_req64.w_valid, dut.u_core.cpu_rsp64.w_ready,
                dut.u_core.cpu_req64.w.data, dut.u_core.cpu_req64.w.strb,
                dut.u_core.i_pulp_amos.i_axi_riscv_amos.aw_state_q,
                dut.u_core.i_pulp_amos.i_axi_riscv_amos.w_state_q,
                dut.u_core.i_pulp_amos.i_axi_riscv_amos.b_state_q,
                dut.u_core.i_pulp_amos.i_axi_riscv_amos.ar_state_q,
                dut.u_core.i_pulp_amos.i_axi_riscv_amos.r_state_q,
                dut.u_core.i_pulp_amos.i_axi_riscv_amos.atop_valid_q,
                dut.u_core.i_pulp_amos.i_axi_riscv_amos.addr_q,
                dut.u_core.i_pulp_amos.i_axi_riscv_amos.id_q,
                dut.u_core.i_pulp_amos.i_axi_riscv_amos.size_q,
                dut.u_core.cpu64_req.ar_valid, dut.u_core.cpu64_rsp.ar_ready,
                dut.u_core.cpu64_req.ar.addr, dut.u_core.cpu64_req.ar.size, dut.u_core.cpu64_req.ar.id,
                dut.u_core.cpu64_rsp.r_valid, dut.u_core.cpu64_req.r_ready,
                dut.u_core.cpu64_rsp.r.data, dut.u_core.cpu64_rsp.r.id,
                dut.u_core.cpu64_req.aw_valid, dut.u_core.cpu64_rsp.aw_ready,
                dut.u_core.cpu64_req.w_valid, dut.u_core.cpu64_rsp.w_ready,
                dut.u_core.cpu64_req.w.data,
                dut.u_core.cpu64_rsp.b_valid, dut.u_core.cpu64_req.b_ready, $time);
            pulp_trace_n = pulp_trace_n + 1;
        end
    end
`endif

`ifdef EXC_TRACE
    int unsigned exc_trace_n = 0;
    always @(posedge clk_sys) begin
        if (rst_n && exc_trace_n < 300 &&
            dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.ex_i.valid) begin
            $display("[EXC] n=%0d pc_commit=%h pc_id_ex=%h cause=%h tval=%h tval2=%h sepc=%h scause=%h stval=%h t=%0t",
                exc_trace_n,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.ex_i.cause,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.ex_i.tval,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.ex_i.tval2,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.sepc_q,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.scause_q,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.stval_q, $time);
            exc_trace_n = exc_trace_n + 1;
        end
    end
`endif

`ifdef KM_TRACE
    function automatic [63:0] km_dbg_mem64(input logic [31:0] addr);
        km_dbg_mem64 = {
            dut.u_core.u_ddr_model.mem[addr + 7], dut.u_core.u_ddr_model.mem[addr + 6],
            dut.u_core.u_ddr_model.mem[addr + 5], dut.u_core.u_ddr_model.mem[addr + 4],
            dut.u_core.u_ddr_model.mem[addr + 3], dut.u_core.u_ddr_model.mem[addr + 2],
            dut.u_core.u_ddr_model.mem[addr + 1], dut.u_core.u_ddr_model.mem[addr]
        };
    endfunction
    bit km_dumped_paging = 1'b0;
    bit km_dumped_init = 1'b0;
    always @(posedge clk_sys) begin
        if (rst_n && !km_dumped_paging &&
            dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit == 64'hffffffff801cd7e2) begin
            km_dumped_paging <= 1'b1;
            $display("[KM] paging pc=%h page_offset=%h virt_addr=%h phys_addr=%h va_pa=%h va_kernel=%h phys_ram=%h mem_map=%h",
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit,
                km_dbg_mem64(32'h8051f200), km_dbg_mem64(32'h8051f208),
                km_dbg_mem64(32'h8051f218), km_dbg_mem64(32'h8051f228),
                km_dbg_mem64(32'h8051f230), km_dbg_mem64(32'h8051f240),
                km_dbg_mem64(32'h805c3668));
        end
        if (rst_n && !km_dumped_init &&
            dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit == 64'hffffffff80062afa) begin
            km_dumped_init <= 1'b1;
            $display("[KM] init pc=%h page_offset=%h virt_addr=%h phys_addr=%h va_pa=%h va_kernel=%h phys_ram=%h mem_map=%h",
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit,
                km_dbg_mem64(32'h8051f200), km_dbg_mem64(32'h8051f208),
                km_dbg_mem64(32'h8051f218), km_dbg_mem64(32'h8051f228),
                km_dbg_mem64(32'h8051f230), km_dbg_mem64(32'h8051f240),
                km_dbg_mem64(32'h805c3668));
        end
    end
`endif

`ifdef KM_INSN_TRACE
    int unsigned km_insn_n = 0;
    always @(posedge clk_sys) begin
        if (rst_n && km_insn_n < 100 &&
            (dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex == 64'hffffffff80062b6c ||
             dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex == 64'hffffffff80062b70 ||
             dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex == 64'hffffffff80062b84 ||
             dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex == 64'hffffffff80062b8c ||
             dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex == 64'hffffffff80062b8e ||
             dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex == 64'hffffffff80062b94 ||
             dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex == 64'hffffffff801c2008 ||
             dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex == 64'hffffffff801c2094)) begin
            $display("[KMI] n=%0d pc_id=%h pc_commit=%h opa=%h opb=%h r0=%h r1=%h r2=%h flu=%h t=%0t",
                km_insn_n,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_id_ex,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.issue_stage_i.i_issue_read_operands.operand_a_regfile[0],
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.issue_stage_i.i_issue_read_operands.operand_b_regfile[0],
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.issue_stage_i.i_issue_read_operands.rdata[0],
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.issue_stage_i.i_issue_read_operands.rdata[1],
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.issue_stage_i.i_issue_read_operands.rdata[2],
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.flu_result_ex_id, $time);
            km_insn_n = km_insn_n + 1;
        end
    end
`endif

`ifdef KM_LSU_TRACE
    int unsigned km_lsu_n = 0;
    always @(posedge clk_sys) begin
        if (rst_n && km_lsu_n < 12 &&
            dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.ex_i.valid &&
            dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.ex_i.cause == 64'hf) begin
            $display("[LSU] n=%0d pc=%h opa=%h imm=%h xlen=%h vi=%h ctrl_v=%h st_v=%h mmu_v=%h mmu_q=%h paddr=%h hit=%b pte=%h ex_tval=%h satp=%h t=%0t",
                km_lsu_n,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.fu_data_i.operand_a,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.fu_data_i.imm,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.vaddr_xlen,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.vaddr_i,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.vaddr,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.st_vaddr,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.mmu_vaddr,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.gen_mmu.i_cva6_mmu.lsu_vaddr_q,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.gen_mmu.i_cva6_mmu.lsu_paddr_o,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.gen_mmu.i_cva6_mmu.dtlb_hit_q,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.gen_mmu.i_cva6_mmu.dtlb_pte_q,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.gen_mmu.i_cva6_mmu.lsu_exception_o.tval,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.csr_regfile_i.satp_q, $time);
            km_lsu_n = km_lsu_n + 1;
        end
    end
`endif

`ifdef KM_REQ_TRACE
    int unsigned km_req_n = 0;
    always @(posedge clk_sys) begin
        if (rst_n && km_req_n < 30 &&
            dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_valid_i &&
            (dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.vaddr_i == 64'hffffffd600869848 ||
             dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.vaddr_i == 64'h0000000000869848 ||
             dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.vaddr_i == 64'hffffffd600869000 ||
             dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.vaddr_i == 64'h0000000000869000)) begin
            $display("[REQ] n=%0d pc=%h valid=%b vi=%h opa=%h imm=%h reqv=%h ctrlv=%h ctrlvalid=%b tid=%0d cnt=%0d rp=%0d wp=%0d mem0=%h mem1=%h t=%0t",
                km_req_n,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_valid_i,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.vaddr_i,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.fu_data_i.operand_a,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.fu_data_i.imm,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_req_i.vaddr,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.vaddr,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.valid,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_ctrl.trans_id,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_bypass_i.status_cnt_q,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_bypass_i.read_pointer_q,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_bypass_i.write_pointer_q,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_bypass_i.mem_q[0].vaddr,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.ex_stage_i.lsu_i.lsu_bypass_i.mem_q[1].vaddr, $time);
            km_req_n = km_req_n + 1;
        end
    end
`endif

`ifdef AXI_STALL_TRACE
    // Detect AXI transactions from the CPU that stay outstanding too long.
    // Single-slot tracking: restarts on each new handshake, prints once.
    int unsigned axst_ar_cnt = 0;
    int unsigned axst_aw_cnt = 0;
    logic [31:0] axst_ar_addr = '0;
    logic [31:0] axst_aw_addr = '0;
    bit axst_ar_flag = 1'b0, axst_aw_flag = 1'b0;
    always @(posedge clk_sys) begin
        if (rst_n) begin
            // ---- reads: ar handshake ... r last ----
            if (dut.u_core.bus_req.ar_valid && dut.u_core.bus_rsp.ar_ready) begin
                axst_ar_flag = 1'b1;
                axst_ar_cnt  = 0;
                axst_ar_addr = dut.u_core.bus_req.ar.addr;
            end else if (axst_ar_flag) begin
                axst_ar_cnt = axst_ar_cnt + 1;
            end
            if (axst_ar_flag && dut.u_core.bus_rsp.r_valid && dut.u_core.bus_rsp.r.last)
                axst_ar_flag = 1'b0;
            if (axst_ar_cnt == 5000) begin
                $display("[AXISTALL] AR addr=%h pc=%h t=%0t",
                         axst_ar_addr, dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit, $time);
                axst_ar_cnt = axst_ar_cnt + 1; // print once
            end
            // ---- writes: aw handshake ... bvalid ----
            if (dut.u_core.bus_req.aw_valid && dut.u_core.bus_rsp.aw_ready) begin
                axst_aw_flag = 1'b1;
                axst_aw_cnt  = 0;
                axst_aw_addr = dut.u_core.bus_req.aw.addr;
            end else if (axst_aw_flag) begin
                axst_aw_cnt = axst_aw_cnt + 1;
            end
            if (axst_aw_flag && dut.u_core.bus_rsp.b_valid && dut.u_core.bus_req.b_ready)
                axst_aw_flag = 1'b0;
            if (axst_aw_cnt == 5000) begin
                $display("[AXISTALL] AW addr=%h pc=%h t=%0t",
                         axst_aw_addr, dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit, $time);
                axst_aw_cnt = axst_aw_cnt + 1; // print once
            end
        end
    end
`endif

`ifdef PLIC_TRACE
    // Log every AXI-Lite decoder write-handshake; after the first write that
    // decodes to ERR (slave 10), dump decoder state for 24 cycles.
    int unsigned plt_n = 0;
    int unsigned plt_cnt = 0;
    logic [31:0] plt_addr;
    function automatic logic [3:0] plt_sel(logic [31:0] a);
        if (a[31:16] == 16'h6003) return 4'd4;
        if (a[31:16] == 16'h6004) return 4'd5;
        if (a[31:20] == 12'h100) begin
            case (a[19:16])
                4'h0: return 4'd2;
                4'h1: return 4'd6;
                4'h2: return 4'd3;
                4'h4: return 4'd7;
                default: return 4'd10;
            endcase
        end
        case (a[31:20])
            12'h000: return 4'd0;
            12'h001: return 4'd0;
            12'h020: return 4'd1;
            12'h0C0: return 4'd8;
            12'h200: return 4'd9;
            default: return 4'd10;
        endcase
    endfunction
    always @(posedge clk_sys) begin
        if (rst_n) begin
            if (dut.u_core.u_decoder.awvalid_i && dut.u_core.u_decoder.awready_o) begin
                plt_addr = dut.u_core.u_decoder.awaddr_i;
                if (plt_sel(plt_addr) == 4'd10) begin
                    plt_n = plt_n + 1;
                    plt_cnt = 0;
                end
                if (plt_n > 0 && plt_n < 3)
                    $display("[DEC_AW] t=%0t addr=%h sel=%0d", $time, plt_addr, plt_sel(plt_addr));
            end
            if (plt_n > 0 && plt_n < 3 && plt_cnt < 24) begin
                $display("[DECST] t=%0t awq=%b wq=%b wstate=%0d awsel=%0d awaddr_q=%h awv10=%b awr10=%b wv10=%b wr10=%b",
                    $time, dut.u_core.u_decoder.aw_q, dut.u_core.u_decoder.w_q, dut.u_core.u_decoder.w_state_q,
                    dut.u_core.u_decoder.awsel_q, dut.u_core.u_decoder.awaddr_q,
                    dut.u_core.p_awvalid[10], dut.u_core.p_awready[10], dut.u_core.p_wvalid[10], dut.u_core.p_wready[10]);
                plt_cnt = plt_cnt + 1;
            end
        end
    end
`endif

`ifdef IRQ_TRACE
    // Periodic dump of the UART->PLIC->CPU interrupt chain state.
    int unsigned irqd_cnt = 0;
    always @(posedge clk_sys) begin
        irqd_cnt = irqd_cnt + 1;
        if ((irqd_cnt % 200000) == 0)
            $display("[IRQDUMP] t=%0t ier=%h thre=%b txst=%0d ie_s=%h pend=%h best_s=%0d pc=%h",
                $time, dut.u_core.u_uart.ier_q, dut.u_core.u_uart.thre, dut.u_core.u_uart.tx_state,
                dut.u_core.u_plic.ie_s_q, dut.u_core.u_plic.pend_q, dut.u_core.u_plic.best_s,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit);
    end
`endif



`ifdef IRQ_TRACE
    // Periodic dump of the UART->PLIC->CPU interrupt chain state.
    int unsigned irq_sample_n = 0;
    always @(posedge clk_sys) begin
        if (rst_n && (fast_hb_cnt % 50) == 0 && irq_sample_n < 40) begin
            irq_sample_n = irq_sample_n + 1;
            $display("[IRQDUMP] t=%0t ier=%h thre=%b txst=%0d ie_s=%h pend=%h best_s=%0d pc=%h",
                $time, dut.u_core.u_uart.ier_q, dut.u_core.u_uart.thre, dut.u_core.u_uart.tx_state,
                dut.u_core.u_plic.ie_s_q, dut.u_core.u_plic.pend_q, dut.u_core.u_plic.best_s,
                dut.u_core.i_cva6.i_cva6.i_cva6_pipeline.pc_commit);
        end
    end
`endif

`ifdef DEBUG_HANG
    // ---- hang debug: sample the write path into the peripherals ----
    logic dbg_active = 1'b0;
    longint unsigned dbg_cnt = 0;
    always @(posedge clk_sys) begin
        if (rst_n) begin
            if (fast_uart_cnt >= 2300) dbg_active <= 1'b1;
            if (dbg_active) begin
                dbg_cnt = dbg_cnt + 1;
                if (dbg_cnt % 2000 == 0)
                    $display("[DBG] t=%0t bus aw v/r=%b%b addr=%h w v/r=%b%b | lite aw v/r=%b%b | p9 aw v/r=%b%b w v/r=%b%b b v/r=%b%b | ddr aw v/r=%b%b r v/r=%b%b | cpu64 aw=%b bus64=%b",
                        $time,
                        dut.u_core.bus_req.aw_valid, dut.u_core.bus_rsp.aw_ready, dut.u_core.bus_req.aw.addr,
                        dut.u_core.bus_req.w_valid, dut.u_core.bus_rsp.w_ready,
                        dut.u_core.lite_req.aw_valid, dut.u_core.lite_rsp.aw_ready,
                        dut.u_core.p_awvalid[9], dut.u_core.p_awready[9],
                        dut.u_core.p_wvalid[9], dut.u_core.p_wready[9],
                        dut.u_core.p_bvalid[9], dut.u_core.p_bready[9],
                        dut.u_core.ddr_req.aw_valid, dut.u_core.ddr_rsp.aw_ready,
                        dut.u_core.ddr_rsp.r_valid, dut.u_core.ddr_req.r_ready,
                        dut.u_core.cpu64_req.aw_valid, dut.u_core.cpu_req64.aw_valid);
            end
        end
    end
`endif

`ifdef UART_RX_INJECT
    // After the shell is up, type the cpuinfo command over the UART RX line.
    // Bit period: 16 clk cycles (kernel divisor=1 at 33.33 MHz).
    task automatic uart_send_byte(input logic [7:0] b);
        begin
            uart_rx = 1'b0; // start bit
            #(16 * TckSys);
            for (int k = 0; k < 8; k++) begin
                uart_rx = b[k];
                #(16 * TckSys);
            end
            uart_rx = 1'b1; // stop bit
            #(16 * TckSys);
        end
    endtask
    initial begin
        string msg;
        wait (fast_uart_cnt >= 3990);
        #(200 * TckSys);
        msg = "cat /proc/cpuinfo\n";
        foreach (msg[i]) uart_send_byte(msg[i]);
        #(200 * TckSys);
        msg = "echo GENERIC_SOC_SHELL_OK\n";
        foreach (msg[i]) uart_send_byte(msg[i]);
    end
`endif

endmodule
