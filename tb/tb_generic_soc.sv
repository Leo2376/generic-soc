// Simulation top for the generic SoC: CVA6 + serial link pair + AXI RAM
// standing in for the DDR2 MIG. UART TX is decoded and printed to the console.
`timescale 1ns/1ps

module tb_generic_soc;

    import generic_soc_pkg::*;

    localparam time TckSys   = 30ns;     // 33.33 MHz system domain (matches FPGA)
    localparam time TckLink2 = 21.6ns;   // remote die clock (independent phase)
    localparam int  UartCyc  = 289;      // 33.33 MHz / 115200
    localparam time TckRef   = 20ns;     // 50 MHz RMII reference
    localparam time Timeout  = 4ms;

    logic clk_sys = 1'b0;
    logic clk_link2 = 1'b0;
    logic rst_n = 1'b0;

    always #(TckSys/2)   clk_sys   = ~clk_sys;
    always #(TckLink2/2) clk_link2 = ~clk_link2;

    logic uart_tx, uart_irq;
    logic uart_rx = 1'b1;

    wire [7:0] gpio;

    // QSPI flash pins (idle; z on data = flash released)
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

    generic_soc dut (
        .clk_sys_i    (clk_sys),
        .rst_sys_ni   (rst_n),
        .clk_link2_i  (clk_link2),
        .rst_link2_ni (rst_n),
        .ddr_req_o    (ddr_req),
        .ddr_rsp_i    (ddr_rsp),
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

    // DDR model (in sim the SoC wires slink2's AXI out to this internally? No:
    // the model is inside the SoC under GENERIC_SOC_SIM; these ports idle)
    assign ddr_rsp = '0;

    // ---- UART TX decoder: print the console stream ----
    task automatic uart_decode;
        logic [7:0] b;
        forever begin
            @(negedge uart_tx);
            #(TckSys * UartCyc / 2);
            if (uart_tx != 1'b0) continue; // glitch
            for (int i = 0; i < 8; i++) begin
                #(TckSys * UartCyc);
                b[i] = uart_tx;
            end
            #(TckSys * UartCyc); // stop bit
            $write("%c", b);
            if (b == "\n") $fflush();
        end
    endtask

    initial begin
        fork
            uart_decode();
        join_none
    end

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

    // watch for the GPIO pattern the boot stub writes (0xAA)
    logic gpio_seen = 1'b0;
    always @(posedge clk_sys) begin
        if (rst_n && dut.u_gpio.oe_q == 8'hFF && dut.u_gpio.out_q == 8'haa && !gpio_seen) begin
            gpio_seen = 1'b1;
            $display("[TB] GPIO pattern 0xAA seen at %0t", $time);
        end
    end

    // ---- bring-up diagnostics: count bus activity ----
    longint unsigned ar_cnt, ar_ddr_cnt, rom_rd_cnt, wr_cnt;
    longint unsigned lite_ar_cnt, lite_r_cnt, r_cnt;
    longint unsigned p1_ar_cnt, p1_ar_v_cnt, uart_rd_cnt;
    int r1_cnt = 0, aw_cnt2 = 0, wl_cnt2 = 0;
    always @(posedge clk_sys) begin
        if (rst_n && dut.dbg_p0_aw_hs && dut.dbg_banner_led === 1'b1 && aw_cnt2 < 8) begin
            aw_cnt2++;
            $display("[AWP0] #%0d t=%0t addr=%h", aw_cnt2, $time, dut.dbg_p0_aw_addr);
        end
        if (rst_n && dut.dbg_p0_w_any && dut.dbg_banner_led === 1'b1 && wl_cnt2 < 20) begin
            wl_cnt2++;
            $display("[WP0] #%0d t=%0t data=%h strb=%b last=%b | aw.len=%0d aw.size=%0d",
                     wl_cnt2, $time, dut.dbg_p0_w_data, dut.dbg_p0_w_strb,
                     dut.dbg_p0_w_last, dut.dbg_p0_w_len, dut.dbg_p0_aw_size);
        end
    end

    // DDR model side probes (clk_link2 domain)
    logic [31:0] ddr_aw_cnt, ddr_w_cnt, ddr_r_cnt, ddr_rdata_s, ddr_araddr_s;
    int r2_cnt = 0, w2_cnt = 0;
    logic [31:0] ddr_w_total;
    always @(posedge clk_link2) begin
        if (rst_n) begin
            if (dut.dbg_ddr_aw_hs)  ddr_aw_cnt <= ddr_aw_cnt + 1;
            if (dut.dbg_ddr_w_last) ddr_w_cnt  <= ddr_w_cnt + 1;
            if (dut.slink2_out_req.w_valid && dut.slink2_out_rsp.w_ready) begin
                ddr_w_total <= ddr_w_total + 1;
                if (w2_cnt < 12) begin
                    w2_cnt++;
                    $display("[WMOD] #%0d t=%0t data=%h strb=%b last=%b",
                             w2_cnt, $time, dut.slink2_out_req.w.data,
                             dut.slink2_out_req.w.strb, dut.slink2_out_req.w.last);
                end
            end
            if (dut.dbg_ddr_r_hs) begin
                ddr_r_cnt   <= ddr_r_cnt + 1;
                ddr_rdata_s <= dut.dbg_ddr_rdata;
                if (r2_cnt < 12) begin
                    r2_cnt++;
                    $display("[RSLV2] #%0d t=%0t data=%h id=%h last=%b",
                             r2_cnt, $time, dut.slink2_out_rsp.r.data,
                             dut.slink2_out_rsp.r.id, dut.slink2_out_rsp.r.last);
                end
            end
            if (dut.slink2_out_req.ar_valid) ddr_araddr_s <= dut.dbg_ddr_raddr;
        end
    end

    logic [31:0] memw [8];
    always @(posedge clk_link2) begin
        for (int w = 0; w < 8; w++)
            memw[w] <= {dut.u_ddr_model.mem[4*w+3], dut.u_ddr_model.mem[4*w+2],
                        dut.u_ddr_model.mem[4*w+1], dut.u_ddr_model.mem[4*w]};
    end

    logic [31:0] ar_addr_s;
    logic [6:0]  p_arv_s;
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

    // early trace of the decoder input path
    initial begin
        #1;
        $display("[ROMCHECK] rom[0]=%h rom[1]=%h rom[2]=%h",
                 dut.u_rom.rom[0], dut.u_rom.rom[1], dut.u_rom.rom[2]);
    end
    logic [31:0] dbg_ar_addr_d;
    always @(posedge clk_sys) dbg_ar_addr_d <= dut.dbg_ar_addr;
    int ar_trace_cnt = 0, r_trace_cnt = 0;
    always @(posedge clk_sys) begin
        if (rst_n && dut.dbg_ar_hs && ar_trace_cnt < 40) begin
            ar_trace_cnt++;
            $display("[ARTRACE] #%0d t=%0t addr=%h", ar_trace_cnt, $time, dbg_ar_addr_d);
        end
        if (rst_n && dut.dbg_r_hs && r_trace_cnt < 12) begin
            r_trace_cnt++;
            $display("[RTRACE] #%0d t=%0t rdata=%h resp=%h last=%b id=%h",
                     r_trace_cnt, $time, dut.bus_rsp.r.data, dut.bus_rsp.r.resp,
                     dut.bus_rsp.r.last, dut.bus_rsp.r.id);
        end
    end

    // success banner ends the sim
    initial begin
        wait (dbg_banner === 1'b1);
        #3_000_000; // let the string drain
        $display("\n[TB] PASS: UART banner written at %0t", $time);
        $finish;
    end

endmodule
