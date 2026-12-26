// BRAM-backed replacement for common/local/util/sram.sv, for the
// DCLS fit build only. Same port list as the upstream wrapper, but
// backed by SyncSpRamBeNx64 (fpga-support) instead of the behavioral
// tc_sram model, whose combinational read path prevents BRAM inference
// in Vivado (the DCLS caches landed in LUTRAM without this).
// 1-cycle synchronous read, matching the upstream wrapper's Latency=1.
// Put this file AFTER common/local/util/sram.sv in the filelist so its
// definition wins (Vivado warns "overwriting previous definition").
// Fit-test only -- the eventual core_safe integration needs the same
// treatment, or a tc_sram_xilinx mapping.
module sram #(
    parameter DATA_WIDTH = 64,
    parameter USER_WIDTH = 1,
    parameter USER_EN    = 0,
    parameter NUM_WORDS  = 1024,
    parameter SIM_INIT   = "none",
    parameter OUT_REGS   = 0
)(
   input  logic                          clk_i,

   input  logic                          rst_ni,
   input  logic                          req_i,
   input  logic                          we_i,
   input  logic [$clog2(NUM_WORDS)-1:0]  addr_i,
   input  logic [USER_WIDTH-1:0]         wuser_i,
   input  logic [DATA_WIDTH-1:0]         wdata_i,
   input  logic [(DATA_WIDTH+7)/8-1:0]   be_i,
   output logic [USER_WIDTH-1:0]         ruser_o,
   output logic [DATA_WIDTH-1:0]         rdata_o
);

localparam DATA_WIDTH_ALIGNED = ((DATA_WIDTH+63)/64)*64;
localparam USER_WIDTH_ALIGNED = DATA_WIDTH_ALIGNED;
localparam BE_WIDTH_ALIGNED   = (((DATA_WIDTH+7)/8+7)/8)*8;

logic [DATA_WIDTH_ALIGNED-1:0]  wdata_aligned;
logic [USER_WIDTH_ALIGNED-1:0]  wuser_aligned;
logic [BE_WIDTH_ALIGNED-1:0]    be_aligned;
logic [DATA_WIDTH_ALIGNED-1:0]  rdata_aligned;
logic [USER_WIDTH_ALIGNED-1:0]  ruser_aligned;

always_comb begin : p_align
    wdata_aligned                    ='0;
    wuser_aligned                    ='0;
    be_aligned                       ='0;
    wdata_aligned[DATA_WIDTH-1:0]    = wdata_i;
    wuser_aligned[USER_WIDTH-1:0]    = wuser_i;
    be_aligned[BE_WIDTH_ALIGNED-1:0] = be_i;

    rdata_o = rdata_aligned[DATA_WIDTH-1:0];
    ruser_o = ruser_aligned[USER_WIDTH-1:0];
end

  for (genvar k = 0; k<(DATA_WIDTH+63)/64; k++) begin : gen_cut
      SyncSpRamBeNx64 #(
        .ADDR_WIDTH ($clog2(NUM_WORDS)),
        .DATA_DEPTH (NUM_WORDS),
        .OUT_REGS   (0),
        .SIM_INIT   (0)
      ) i_data_ram (
          .Clk_CI   (clk_i),
          .Rst_RBI  (rst_ni),
          .CSel_SI  (req_i),
          .WrEn_SI  (we_i),
          .BEn_SI   (be_aligned[k*8 +: 8]),
          .WrData_DI(wdata_aligned[k*64 +: 64]),
          .Addr_DI  (addr_i),
          .RdData_DO(rdata_aligned[k*64 +: 64])
      );
      if (USER_EN > 0) begin : gen_mem_user
        SyncSpRamBeNx64 #(
          .ADDR_WIDTH ($clog2(NUM_WORDS)),
          .DATA_DEPTH (NUM_WORDS),
          .OUT_REGS   (0),
          .SIM_INIT   (0)
        ) i_user_ram (
            .Clk_CI   (clk_i),
            .Rst_RBI  (rst_ni),
            .CSel_SI  (req_i),
            .WrEn_SI  (we_i),
            .BEn_SI   (be_aligned[k*8 +: 8]),
            .WrData_DI(wuser_aligned[k*64 +: 64]),
            .Addr_DI  (addr_i),
            .RdData_DO(ruser_aligned[k*64 +: 64])
        );
      end else begin
        assign ruser_aligned[k*64 +: 64] = '0;
      end
  end
endmodule : sram
