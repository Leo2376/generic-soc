// CVA6 configuration for the generic SoC: RV64GC, Linux-capable, FPGA
// (Xilinx Artix-7, Nexys4 DDR), 16 KB I$ / 16 KB D$ as required by the
// project README.
//
// Derived from the upstream `fpga_linux_cv64a6` target (CEA, Cesar Fuguet);
// only the D-cache size is reduced to 16 KB. This file replaces
// config/target/fpga_linux_cv64a6/rtl_cfg_pkg.sv in the filelist.
package cva6_config_pkg;

  localparam CVA6ConfigXlen = 64;

  localparam CVA6ConfigRvfiTrace = 1;

  localparam CVA6ConfigAxiIdWidth = 5;  // axi_pkg.sv
  localparam CVA6ConfigAxiAddrWidth = 64;  // axi_pkg.sv
  localparam CVA6ConfigAxiDataWidth = 64;  // axi_pkg.sv
  localparam CVA6ConfigDataUserWidth = CVA6ConfigXlen;  // axi_pkg.sv

  localparam config_pkg::cva6_user_cfg_t cva6_cfg = '{
      XLEN: unsigned'(CVA6ConfigXlen),
      VLEN: unsigned'(64),
`ifdef SIM_ASIC_REGFILE
      // Optional simulation-only behavioral register file for isolation tests.
      FpgaEn: bit'(0),
`else
      FpgaEn: bit'(1),  // for Xilinx and Altera
`endif
      FpgaAlteraEn: bit'(0),  // for Altera (only)
      TechnoCut: bit'(0),
      SuperscalarEn: bit'(0),
      ALUBypass: bit'(0),
      NrCommitPorts: unsigned'(2),
      AxiAddrWidth: unsigned'(CVA6ConfigAxiAddrWidth),
      AxiDataWidth: unsigned'(CVA6ConfigAxiDataWidth),
      AxiIdWidth: unsigned'(CVA6ConfigAxiIdWidth),
      AxiUserWidth: unsigned'(CVA6ConfigDataUserWidth),
      NrLoadBufEntries: unsigned'(8),
      // FPU disabled: fpnew does not close 50 MHz timing on the -1 grade
      // Artix-7 fabric (route-congestion dominated, ~83% LUT util with it).
      // Linux/Buildroot runs soft-float (rv64imac, lp64 ABI).
      RVF: bit'(0),
      RVD: bit'(0),
      XF16: bit'(0),
      XF16ALT: bit'(0),
      XF8: bit'(0),
      RVA: bit'(1),
      RVB: bit'(1),
      ZKN: bit'(1),
      RVV: bit'(0),
      RVC: bit'(1),
      RVH: bit'(0),
      RVZCB: bit'(1),
      RVZCMP: bit'(0),
      RVZCMT: bit'(0),
      XFVec: bit'(0),
      CvxifEn: bit'(0),  // no coprocessor; saves ~2k LUTs on the 100T
      CoproType: config_pkg::COPRO_NONE,
      RVZiCond: bit'(1),
      RVZiCbom: bit'(1),
      RVZicntr: bit'(1),
      RVZifencei: bit'(1),
      RVZihpm: bit'(0),  // hardware perf monitors unused for boot/Linux
      BigEndianEn: bit'(0),
      NrScoreboardEntries: unsigned'(8),
      PerfCounterEn: bit'(0),  // pipeline event counters unused; cycle/instret still tick
      MmuPresent: bit'(1),
      RVS: bit'(1),
      RVU: bit'(1),
      SoftwareInterruptEn: bit'(1),
      HaltAddress: 64'h800,
      ExceptionAddress: 64'h810,
      RASDepth: unsigned'(2),
      InstrQueueTargetEntries: unsigned'(2),
      BTBEntries: unsigned'(32),
      BPType: config_pkg::PH_BHT,
      BHTEntries: unsigned'(128),
      BHTHist: unsigned'(3),
      DmBaseAddress: 64'h0,
      Sdtrig: bit'(0),
      SdtrigMcontrol6: bit'(0),
      SdtrigMcontrol6ExecAddr: bit'(0),
      SdtrigMcontrol6ExecData: bit'(0),
      SdtrigMcontrol6Store: bit'(0),
      SdtrigMcontrol6LoadAddr: bit'(0),
      SdtrigMcontrol6LoadData: bit'(0),
      SdtrigIcount: bit'(0),
      SdtrigEtrigger: bit'(0),
      SdtrigItrigger: bit'(0),
      SdtrigNrTriggers: int'(4),
      SdtrigTriggerChaining: bit'(0),
      SdtrigSupportedActions: 2'b01,
      SdtrigSupportedMatch: 10'b00_0000_0001,
      SdtrigSupportTextra: bit'(0),
      TvalEn: bit'(1),
      DirectVecOnly: bit'(0),
      NrPMPEntries: unsigned'(0),  // bare-metal loader runs in M-mode; no PMP needed
      PMPCfgRstVal: {64{64'h0}},
      PMPAddrRstVal: {64{64'h0}},
      PMPEntryReadOnly: 64'd0,
      PMPNapotEn: bit'(1),
      NrNonIdempotentRules: unsigned'(2),
      // Everything below DRAM (0x8000_0000) is non-idempotent except the
      // debug module area [0, 0x1000) and the boot ROM [0x1_0000, 0x2_0000),
      // which must remain idempotent for speculative fetch (mirrors the
      // upstream ariane_xilinx build_fpga_config adjustment).
      NonIdempotentAddrBase: 1024'({64'h0002_0000, 64'h0000_1000}),
      NonIdempotentLength: 1024'({64'h7FFE_0000, 64'h0000_F000}),
      NrExecuteRegionRules: unsigned'(3),
      ExecuteRegionAddrBase: 1024'({64'h8000_0000, 64'h1_0000, 64'h0}),
      ExecuteRegionLength: 1024'({64'h40000000, 64'h10000, 64'h1000}),
      NrCachedRegionRules: unsigned'(1),
      CachedRegionAddrBase: 1024'({64'h8000_0000}),
      CachedRegionLength: 1024'({64'h40000000}),
      NrBufferableRegionRules: unsigned'(0),
      BufferableRegionAddrBase: 1024'({64'b0}),
      BufferableRegionLength: 1024'({64'b0}),
      MaxOutstandingStores: unsigned'(7),
      DebugEn: bit'(0),  // no JTAG debug unit; frees area on the 100T
      AxiBurstWriteEn: bit'(0),
      IcacheByteSize: unsigned'(16384),
      IcacheSetAssoc: unsigned'(4),
      IcacheLineWidth: unsigned'(128),
      CacheWritePolicy: config_pkg::CACHE_WT,
      DcacheByteSize: unsigned'(16384),
      DcacheSetAssoc: unsigned'(8),
      DcacheLineWidth: unsigned'(128),
      DcacheFlushOnFence: bit'(0),
      DcacheFlushOnFenceI: bit'(0),
      DcacheInvalidateOnFlush: bit'(0),
      DcacheEccEnable: bit'(0),
      DcacheEccScrubberEnable: bit'(0),
      DataUserEn: bit'(0),
      WtDcacheWbufDepth: int'(8),
      FetchUserWidth: unsigned'(64),
      FetchUserEn: bit'(0),
      InstrTlbEntries: int'(16),
      DataTlbEntries: int'(16),
      UseSharedTlb: bit'(0),
      SharedTlbDepth: int'(64),
      SvnapotEn: bit'(0),
      NrLoadPipeRegs: int'(1),
      NrStorePipeRegs: int'(0),
      DcacheIdWidth: int'(3),
      MemSubsystem: config_pkg::MEM_HPDCACHE_AXI,
      NrStoreInFlight: unsigned'(0),
      DclsEn: bit'(0),
      DclsDelay : unsigned'(1),
      DclsCommonRegfile: bit'(0),
      DclsCommonBP: bit'(0)
  };

endpackage
