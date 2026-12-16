// Behavioral stand-ins for Xilinx primitives, simulation only.
// The synthesis list excludes this file; on FPGA the real cells are used.

module IOBUF (
    input  wire T,
    input  wire I,
    inout  wire IO,
    output wire O
);
    assign IO = T ? 1'bz : I;
    assign O  = IO;
endmodule
