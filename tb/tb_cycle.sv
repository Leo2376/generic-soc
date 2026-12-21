// Cycle-driven simulation top.  There are no delayed clock processes here;
// the C++ harness toggles clk_sys/clk_link2 and calls eval() directly.
`timescale 1ns/1ps
module tb_cycle (
    input  logic clk_sys,
    input  logic clk_link2,
    input  logic rst_n
);
    import generic_soc_pkg::*;

    logic uart_tx, uart_irq;
    logic uart_rx = 1'b1;
    wire [7:0] gpio;
    logic qspi_cs, qspi_sclk;
    wire [3:0] qspi_dq;
    logic eth_refclk = 1'b0;
    logic eth_txen, eth_mdc, eth_rstn;
    logic [1:0] eth_txd;
    wire [1:0] eth_rxd = 2'b0;
    logic eth_crsdv = 1'b0;
    logic eth_intn = 1'b1;
    wire eth_mdio;
    soc_axi_req_t ddr_req;
    soc_axi_resp_t ddr_rsp;
    logic [63:0] mtime;
    logic mtip, msip;
    logic dbg_alive, dbg_banner;

    generic_soc #(.QspiSckDiv(2)) dut (
        .clk_sys_i(clk_sys), .rst_sys_ni(rst_n),
        .clk_link2_i(clk_link2), .rst_link2_ni(rst_n),
        .uart_rx_i(uart_rx), .uart_tx_o(uart_tx), .uart_irq_o(uart_irq),
        .gpio_io(gpio), .qspi_cs_o(qspi_cs), .qspi_sclk_o(qspi_sclk),
        .qspi_dq_io(qspi_dq), .eth_ref_clk_i(eth_refclk), .eth_refclk_o(),
        .eth_txd_o(eth_txd), .eth_txen_o(eth_txen), .eth_rxd_i(eth_rxd),
        .eth_crsdv_i(eth_crsdv), .eth_rst_no(eth_rstn), .eth_mdc_o(eth_mdc),
        .eth_mdio_io(eth_mdio), .eth_int_n_i(eth_intn),
        .mtime_o(mtime), .mtip_o(mtip), .msip_o(msip),
        .dbg_alive_led(dbg_alive), .dbg_banner_led(dbg_banner)
    );

`ifndef FLASH_HEX_FILE
`define FLASH_HEX_FILE "flash.hex"
`endif
    sim_flash #(.NUM_WORDS(1 << 22), .QU_EN(1'b1)) u_flash_model (
        .clk_i(clk_sys), .cs_ni(qspi_cs), .sck_i(qspi_sclk), .dq_io(qspi_dq)
    );
    assign ddr_rsp = '0;

`ifdef KERNEL_HEX_FILE
    initial $readmemh(`KERNEL_HEX_FILE, dut.u_core.u_ddr_model.mem, 32'h200000);
`endif

    longint unsigned cycle_count = 0;
    always @(posedge clk_sys) begin
        if (rst_n) begin
            cycle_count = cycle_count + 1;
            if ((cycle_count % 10000) == 0)
                $display("[CYCLE] %0d pc=%h", cycle_count,
                         dut.i_cva6.i_cva6.i_cva6_pipeline.pc_commit);
            if (dut.u_uart.wr_pulse && dut.u_uart.awaddr_q[2:0] == 3'b000 &&
                dut.u_uart.lcr_q[7] == 1'b0)
                $display("[UART] %c", dut.u_uart.wdata_q[7:0]);
`ifdef TRACE_BOOT
            // Trace only the worker/task data window around the faulting load.
            if (dut.cpu_req.ar_valid && dut.cpu_rsp.ar_ready &&
                dut.cpu_req.ar.addr[31:0] >= 32'h0086b000 &&
                dut.cpu_req.ar.addr[31:0] <= 32'h0086d000)
                $display("[CPUAR] addr=%h size=%0d len=%0d id=%0d", dut.cpu_req.ar.addr,
                         dut.cpu_req.ar.size, dut.cpu_req.ar.len, dut.cpu_req.ar.id);
            if (dut.bus_req.ar_valid && dut.bus_rsp.ar_ready &&
                dut.bus_req.ar.addr >= 32'h0086b000 && dut.bus_req.ar.addr <= 32'h0086d000)
                $display("[BUSAR] addr=%h size=%0d len=%0d id=%0d", dut.bus_req.ar.addr,
                         dut.bus_req.ar.size, dut.bus_req.ar.len, dut.bus_req.ar.id);
            if (dut.u_core.ddr_req.ar_valid && dut.u_core.ddr_rsp.ar_ready &&
                dut.u_core.ddr_req.ar.addr >= 32'h0086b000 && dut.u_core.ddr_req.ar.addr <= 32'h0086d000)
                $display("[DDRAR] addr=%h size=%0d len=%0d id=%0d", dut.u_core.ddr_req.ar.addr,
                         dut.u_core.ddr_req.ar.size, dut.u_core.ddr_req.ar.len, dut.u_core.ddr_req.ar.id);
            if (dut.u_core.ddr_rsp.r_valid && dut.u_core.ddr_req.r_ready &&
                dut.u_core.u_ddr_model.rd_addr_q >= 32'h0086b000 &&
                dut.u_core.u_ddr_model.rd_addr_q <= 32'h0086d000)
                $display("[DDRR] data=%h id=%0d last=%b ar=%h", dut.u_core.ddr_rsp.r.data,
                         dut.u_core.ddr_rsp.r.id, dut.u_core.ddr_rsp.r.last, dut.u_core.u_ddr_model.rd_addr_q);
            if (dut.cpu_req.aw_valid && dut.cpu_rsp.aw_ready &&
                dut.cpu_req.aw.addr[31:0] >= 32'h0086b000 &&
                dut.cpu_req.aw.addr[31:0] <= 32'h0086d000)
                $display("[CPUAW] addr=%h size=%0d len=%0d id=%0d", dut.cpu_req.aw.addr,
                         dut.cpu_req.aw.size, dut.cpu_req.aw.len, dut.cpu_req.aw.id);
            if (dut.cpu_req.w_valid && dut.cpu_rsp.w_ready &&
                dut.cpu_req.w.data[31:0] >= 32'h0086b000 &&
                dut.cpu_req.w.data[31:0] <= 32'h0086d000)
                $display("[CPUW] data=%h strb=%h last=%b", dut.cpu_req.w.data,
                         dut.cpu_req.w.strb, dut.cpu_req.w.last);
            if (dut.i_cva6.i_cva6.i_cva6_pipeline.pc_commit == 64'hffffffff800147da ||
                dut.i_cva6.i_cva6.i_cva6_pipeline.pc_commit == 64'hffffffff80014858 ||
                dut.i_cva6.i_cva6.i_cva6_pipeline.pc_commit == 64'hffffffff80014856 ||
                dut.i_cva6.i_cva6.i_cva6_pipeline.pc_commit == 64'hffffffff800148a8 ||
                dut.i_cva6.i_cva6.i_cva6_pipeline.pc_commit == 64'hffffffff800148d8 ||
                dut.i_cva6.i_cva6.i_cva6_pipeline.pc_commit == 64'hffffffff8001d228)
                $display("[PC] pc=%h cycle=%0d", dut.i_cva6.i_cva6.i_cva6_pipeline.pc_commit,
                         cycle_count);
`endif
        end
    end
endmodule
