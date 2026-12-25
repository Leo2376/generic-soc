// Simulation stub for the mmcm_50mhz clk_wiz IP (not used in synthesis).
// 200 MHz in -> 50 MHz out (divide by 4), locked asserted immediately.
`timescale 1ns/1ps
module mmcm_50mhz (
    output logic clk_out1,
    output logic locked,
    input  logic clk_in1
);
    logic [1:0] cnt;
    initial begin
        cnt      = 2'd0;
        clk_out1 = 1'b0;
        locked   = 1'b0;
    end
    always @(posedge clk_in1) begin
        locked <= 1'b1;
        cnt    <= cnt + 1'b1;
        clk_out1 <= (cnt == 2'd1);
    end
endmodule
