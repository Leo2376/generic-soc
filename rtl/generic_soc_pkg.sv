// Generic SoC top-level package: address map + AXI type definitions.
//
// One 32-bit AXI system bus (as required by the README). The CVA6 core's
// 64-bit AXI master is downsized to 32-bit with axi_dw_downsizer (pulp axi).
//
// System bus slaves (AXI-Lite unless noted):
//   0x0000_1000  boot ROM   16 KB  (read-only)
//   0x0200_0000  CLINT      (mtime/mtip, msip)
//   0x0C00_0000  PLIC       (reserved, Linux bring-up)
//   0x1000_0000  UART0      16550-style, console
//   0x1001_0000  QSPI       (4-bit flash interface, reserved)
//   0x1002_0000  GPIO       8 pins
//   0x1003_0000  TIMER      (apb_timer slot, reserved)
//   0x1004_0000  ETHERNET   (reserved, Linux driver bring-up)
//   0x2000_0000  on-chip SRAM 128 KB (full AXI, uncached region)
//   0x6003_xxxx  serial_link #1 APB regs (host die)
//   0x6004_xxxx  serial_link #2 APB regs (remote die, CDC inside slink)
//   0x8000_0000  DDR window via serial link pair (cached, full AXI);
//                128 MB on Nexys4 DDR2, 1 GB on Alinx AXAU15 DDR4 (-DDDR_1G)
package generic_soc_pkg;

    `include "axi/typedef.svh"
    `include "apb/typedef.svh"

    // ------------------------------------------------------------------
    // System bus: AXI4, 32-bit data, 32-bit address
    // ------------------------------------------------------------------
    localparam int unsigned AxiIdWidthSoC   = 5;   // CVA6 fpga_linux_cfg
    localparam int unsigned AxiAddrWidthSoC = 32;
    localparam int unsigned AxiDataWidthSoC = 32;
    localparam int unsigned AxiUserWidthSoC = 1;
    localparam int unsigned AxiStrbWidthSoC = AxiDataWidthSoC / 8;

    typedef logic [AxiIdWidthSoC-1:0]     soc_id_t;
    typedef logic [AxiAddrWidthSoC-1:0]   soc_addr_t;
    typedef logic [AxiDataWidthSoC-1:0]   soc_data_t;
    typedef logic [AxiStrbWidthSoC-1:0]   soc_strb_t;
    typedef logic [AxiUserWidthSoC-1:0]   soc_user_t;

    `AXI_TYPEDEF_ALL(soc_axi, soc_addr_t, soc_id_t, soc_data_t, soc_strb_t, soc_user_t)

    // 64-bit AXI (CVA6 master side before downsizing)
    localparam int unsigned AxiDataWidth64 = 64;
    localparam int unsigned AxiStrbWidth64 = AxiDataWidth64 / 8;
    typedef logic [AxiDataWidth64-1:0] soc_data64_t;
    typedef logic [AxiStrbWidth64-1:0] soc_strb64_t;

    `AXI_TYPEDEF_ALL(soc_axi64, soc_addr_t, soc_id_t, soc_data64_t, soc_strb64_t, soc_user_t)

    // DDR egress: axi_demux prepends the master-port index (1 bit) to the id
    localparam int unsigned AxiIdWidthDdr = AxiIdWidthSoC + 1;
    typedef logic [AxiIdWidthDdr-1:0] soc_ddr_id_t;
    `AXI_TYPEDEF_ALL(soc_axi_ddr, soc_addr_t, soc_ddr_id_t, soc_data_t, soc_strb_t, soc_user_t)

    // AXI-Lite (peripheral bus, after axi_to_axi_lite)
    `AXI_LITE_TYPEDEF_ALL(soc_axi_lite, soc_addr_t, soc_data_t, soc_strb_t)

    // APB (serial link register file)
    typedef logic [31:0] apb_addr32_t;
    typedef logic [31:0] apb_data32_t;
    typedef logic [3:0]  apb_strb32_t;

    `APB_TYPEDEF_ALL(soc_apb, apb_addr32_t, apb_data32_t, apb_strb32_t)

    typedef soc_apb_req_t  apb_req_t;
    typedef soc_apb_resp_t apb_resp_t;

    // ------------------------------------------------------------------
    // Address map (base, size in bytes)
    // ------------------------------------------------------------------
    // Boot ROM sits at 0x0001_0000, inside the idempotent carve-out
    // [0x1_0000, 0x2_0000) required by CVA6's speculative fetch checks
    // (see corev_apu/fpga/src/ariane_xilinx.sv, build_fpga_config).
    localparam soc_addr_t BootRomBase   = 32'h0001_0000;
    localparam int unsigned BootRomSize = 64 * 1024;
    localparam soc_addr_t ClintBase     = 32'h0200_0000;
    localparam soc_addr_t PlicBase      = 32'h0C00_0000;
    localparam soc_addr_t UartBase      = 32'h1000_0000;
    localparam soc_addr_t QspiBase      = 32'h1001_0000;
    localparam soc_addr_t GpioBase      = 32'h1002_0000;
    localparam soc_addr_t SdGpioBase    = 32'h1003_0000; // microSD bit-bang bank
    localparam soc_addr_t EthBase       = 32'h1004_0000;
    localparam soc_addr_t OcRamBase     = 32'h2000_0000;
    localparam int unsigned OcRamSize   = 128 * 1024;
    localparam soc_addr_t Slink1RegBase = 32'h6003_0000;
    localparam soc_addr_t Slink2RegBase = 32'h6004_0000;
    localparam soc_addr_t DdrBase       = 32'h8000_0000;
    // DDR window size: Nexys4 DDR2 has 128 MiB; the Alinx AXAU15 DDR4
    // (MT40A512M16LY, 512M x 16) is 1 GiB -- the MIG AXI address is
    // already 30 bits, so -DDDR_1G only widens the in_ddr() acceptance
    // window (fpga/axau15/build_axau15.tcl). Sim keeps 128 MiB.
`ifdef DDR_1G
    localparam int unsigned DdrSize     = 1024 * 1024 * 1024;
`else
    localparam int unsigned DdrSize     = 128 * 1024 * 1024;
`endif

    function automatic logic in_ddr(soc_addr_t a);
        return (a >= DdrBase) && (a <= (DdrBase + DdrSize - 1));
    endfunction

    // boot address of the core = boot ROM
    localparam soc_addr_t BootAddr      = BootRomBase;

    // Peripheral decoder slave count: ROM, CLINT, UART, GPIO, slink1 regs,
    // slink2 regs, OC RAM-lite fallback is via full-AXI router, DECERR.
    // QSPI / TIMER / ETH / PLIC slots are added as the IPs are integrated.
    localparam int unsigned NumPeriphSlaves = 7; // 0 ROM 1 CLINT 2 UART 3 GPIO
                                                 // 4 slink1 5 slink2 6 DECERR

endpackage
