// Minimal bring-up top: LED blink only. No QSPI, no DDR, no bus activity.
// Purpose: a passive FPGA configuration that releases the config-flash pins
// so Vivado's JTAG-to-SPI bridge can program the QSPI flash.
module top_blank (
    input  logic clk100_i,
    output logic [7:0] led_o
);
    logic [25:0] cnt;
    always_ff @(posedge clk100_i) cnt <= cnt + 1;
    assign led_o = cnt[24:17];
endmodule
