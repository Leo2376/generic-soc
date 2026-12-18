// Isolated qspi_axi + sim_flash test: write ADDR/LEN/CTRL, read back data.
module tb_qspi;
    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk; // 100 MHz

    localparam AW = 32, DW = 32;

    logic              awvalid, awready, wvalid, wready, bvalid, bready;
    logic [AW-1:0]     awaddr;
    logic [DW-1:0]     wdata;
    logic              arvalid, arready, rvalid, rready;
    logic [AW-1:0]     araddr;
    logic [DW-1:0]     rdata;

    logic qspi_cs, qspi_sclk;
    logic [2:0] dbg_state_d;
    logic [2:0] dbg_mst_d;
    logic       dbg_cs_d;
    always @(posedge clk) begin
        if (u_flash_model.st_q !== dbg_mst_d)
            $display("[TBQ] %0t MODEL st %0d->%0d cs=%b sck=%b cmd=%h", $time,
                     dbg_mst_d, u_flash_model.st_q, qspi_cs, qspi_sclk, u_flash_model.cmd_q);
        if (qspi_cs !== dbg_cs_d)
            $display("[TBQ] %0t CS %b->%b dut.state=%0d busy=%b", $time,
                     dbg_cs_d, qspi_cs, dut.state_q, dut.busy_q);
        dbg_mst_d <= u_flash_model.st_q;
        dbg_cs_d  <= qspi_cs;
    end
    always @(posedge clk) begin
        if (rst_n && dut.state_q == 3'd1 && dbg_state_d == 3'd0)
            $display("[TBQ] %0t START tx_shift=%h addr_reg=%h ctrl=%h quad=%b",
                     $time, dut.tx_shift_q, dut.addr_q_reg, dut.ctrl_q, dut.quad_q);
        if (rst_n && dut.state_q == 3'd1)
            $display("[TBQ] %0t CMD st=%0d rise=%b fall=%b bit=%0d tx_shift=%h",
                     $time, dut.state_q, dut.sck_rise, dut.sck_fall,
                     dut.bit_cnt_q, dut.tx_shift_q);
        if (rst_n && dut.state_q == 3'd2 && dut.sck_rise)
            $display("[TBQ] %0t ADDR rise bit%0d dq=%b tx_shift=%h",
                     $time, dut.bit_cnt_q, qspi_dq, dut.tx_shift_q);
        dbg_state_d <= dut.state_q;
    end
    wire [3:0] qspi_dq;

    qspi_axi #(.AXI_ADDR_WIDTH(AW), .AXI_DATA_WIDTH(DW), .SCK_DIV(2)) dut (
        .clk_i(clk), .rst_ni(rst_n),
        .awaddr_i(awaddr), .awvalid_i(awvalid), .awready_o(awready),
        .wdata_i(wdata), .wvalid_i(wvalid), .wready_o(wready),
        .bvalid_o(bvalid), .bready_i(bready), .bresp_o(),
        .araddr_i(araddr), .arvalid_i(arvalid), .arready_o(arready),
        .rdata_o(rdata), .rvalid_o(rvalid), .rready_i(rready), .rresp_o(),
        .qspi_cs_o(qspi_cs), .qspi_sclk_o(qspi_sclk), .qspi_dq_io(qspi_dq)
    );

    sim_flash #(.NUM_WORDS(1<<22), .QU_EN(1'b1)) u_flash_model (
        .clk_i(clk), .cs_ni(qspi_cs), .sck_i(qspi_sclk), .dq_io(qspi_dq)
    );

    // AXI-Lite write: hold valids until the one-shot bvalid pulse.
    task axi_write(input [AW-1:0] a, input [DW-1:0] d);
        begin
            @(posedge clk);
            awaddr <= a; awvalid <= 1; wdata <= d; wvalid <= 1;
            do @(posedge clk); while (!bvalid);
            #1; awvalid <= 0; wvalid <= 0; bready <= 1;
            @(posedge clk); #1; bready <= 0;
        end
    endtask

    // AXI-Lite read
    task axi_read(input [AW-1:0] a, output [DW-1:0] d);
        begin
            @(posedge clk);
            araddr <= a; arvalid <= 1;
            do @(posedge clk); while (!arready);
            #1; arvalid <= 0;
            rready <= 1;
            do @(posedge clk); while (!rvalid);
            d = rdata;
            #1; rready <= 0;
        end
    endtask

    logic [31:0] words [4];
    logic [31:0] kw0;
    logic [31:0] st;
    integer i, errors;
    initial begin
        #100000000;
        $display("[TBQ] WATCHDOG timeout, state=%0d", dut.state_q);
        $finish;
    end
    initial begin
        awvalid=0; wvalid=0; arvalid=0; bready=0; rready=0;
        repeat (10) @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);

        axi_write(32'h04, 32'h00A00000); // ADDR
        axi_write(32'h08, 32'h00000010); // LEN = 16
        axi_write(32'h00, 32'h00000300); // CTRL: START|QUAD_EN
        for (i = 0; i < 4; i++) begin
            do begin axi_read(32'h0C, st); end while (!dut.rx_avail_q);
            axi_read(32'h10, words[i]);
            $display("[TBQ] word%0d = %h", i, words[i]);
        end

        // second transfer: kernel image at 0x400000
        axi_write(32'h04, 32'h00400000);
        axi_write(32'h08, 32'h00000004);
        axi_write(32'h00, 32'h00000300);
        do begin axi_read(32'h0C, st); end while (!dut.rx_avail_q);
        axi_read(32'h10, kw0);
        $display("[TBQ] kernel word0 = %h (expect 00000417)", kw0);
        if (kw0 !== 32'h00000417) errors++;
        if (words[0] !== 32'h4E344452) begin
            errors++; $display("[TBQ] FAIL: magic=%h expected 4e344452", words[0]);
        end
        if (errors == 0) $display("[TBQ] PASS");
        $finish;
    end
endmodule
