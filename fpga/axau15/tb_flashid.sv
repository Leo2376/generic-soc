// Testbench for top_axau15_flashid: monitors sequencer/SPI states and
// UART TX activity. STARTUPE3 is simulated with the unisim model; the
// flash itself is not modeled (sequencer progress does not depend on
// flash responses -- t_done is timing-generated).
`timescale 1ns/1ps
module tb_flashid;
    logic sys_clk_p, sys_clk_n;
    logic uart_tx_o, led1_o, led2_o;

    top_axau15_flashid dut (
        .sys_clk_p (sys_clk_p),
        .sys_clk_n (sys_clk_n),
        .uart_tx_o (uart_tx_o),
        .led1_o    (led1_o),
        .led2_o    (led2_o)
    );

    // 200 MHz differential clock (only feeds the MMCM, bypassed below)
    initial begin
        sys_clk_p = 1'b0;
        sys_clk_n = 1'b1;
        forever begin
            #2.5 sys_clk_p = 1'b1; sys_clk_n = 1'b0;
            #2.5 sys_clk_p = 1'b0; sys_clk_n = 1'b1;
        end
    end

    // The IBUFDS unisim model does not propagate the differential input in
    // this setup; force its output to a 200 MHz clock instead.
    initial begin
        force dut.clk_ibuf = 1'b0;
        forever begin
            #2.5 force dut.clk_ibuf = 1'b1;
            #2.5 force dut.clk_ibuf = 1'b0;
        end
    end

    // UART TX monitor: report every falling edge (start bit)
    int tx_starts = 0;
    logic tx_prev;
    initial begin
        tx_prev = 1'b1;
        forever begin
            @(posedge dut.clk50);
            if (tx_prev && !uart_tx_o) begin
                tx_starts++;
                $display("[%0t] TX start #%0d (print_idx=%0d s_state=%0d)",
                         $time, tx_starts, dut.print_idx, dut.s_state);
            end
            tx_prev <= uart_tx_o;
        end
    end

    // State transition monitor
    logic [3:0] prev_s;
    logic [1:0] prev_t;
    initial begin
        prev_s = dut.s_state;
        prev_t = dut.t_state;
        forever begin
            @(posedge dut.clk50);
            if (dut.s_state !== prev_s) begin
                $display("[%0t] s_state %0d -> %0d (kick=%b t_done=%b)",
                         $time, prev_s, dut.s_state, dut.kick, dut.t_done);
                prev_s <= dut.s_state;
            end
            if (dut.t_state !== prev_t) begin
                $display("[%0t] t_state %0d -> %0d (bit_cnt=%0d byte_idx=%0d)",
                         $time, prev_t, dut.t_state, dut.bit_cnt, dut.byte_idx);
                prev_t <= dut.t_state;
            end
        end
    end

    initial begin
        integer k;
        for (k = 0; k < 20; k = k + 1) begin
            #500;
            $display("[%0t] probe clk_ibuf=%b clk50=%b locked=%b rst_n=%b",
                     $time, dut.clk_ibuf, dut.clk50, dut.mmcm_locked, dut.rst_n);
        end
        $display("rst_n=%b locked=%b", dut.rst_n, dut.mmcm_locked);
        #160_000_000;  // 160 ms sim time (covers POR + reset + RDID + print)
        $display("END rst_n=%b s_state=%0d t_state=%0d tx_starts=%0d id_reg=%h",
                 dut.rst_n, dut.s_state, dut.t_state, tx_starts, dut.id_reg);
        $finish;
    end
endmodule
