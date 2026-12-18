// -----------------------------------------------------------------------------
// sim_flash.sv -- behavioral QSPI flash model for the generic-soc testbench
// (S25FL128S-like command set). Simulation only: excluded from the synthesis
// list. Memory initialized from FLASH_HEX_FILE (32-bit little-endian words).
// -----------------------------------------------------------------------------
module sim_flash #(
    parameter int unsigned NUM_WORDS = 1 << 22, // 16 MB
    parameter bit          QU_EN     = 1'b0     // CR1 QU bit: quad cmds accepted
) (
    input  logic       clk_i,       // any clock; the model tracks SCK itself
    input  logic       cs_ni,
    input  logic       sck_i,
    inout  wire  [3:0] dq_io
);
`ifndef FLASH_HEX_FILE
`define FLASH_HEX_FILE "flash.hex"
`endif

    (* mem_init_file = "" *) logic [31:0] mem [NUM_WORDS];
    initial $readmemh(`FLASH_HEX_FILE, mem);

    logic [3:0] dq_o;
    logic       dq_oe;
    assign dq_io = dq_oe ? dq_o : 4'bz;

    typedef enum logic [2:0] {ST_CMD, ST_ADDR, ST_DUMMY, ST_DATA, ST_DEAD} st_e;
    st_e st_q;
    logic [7:0]  cmd_q;
    logic [23:0] addr_q;
    logic [5:0]  bit_cnt_q;   // bits within the current field
    logic [7:0]  data_shift;  // byte being sent (x1)
    logic sck_d;

    wire sck_rise = sck_i & ~sck_d;
    wire sck_fall = ~sck_i & sck_d;
    always_ff @(posedge clk_i) sck_d <= sck_i;

    function automatic logic [7:0] flash_read_byte(input logic [23:0] a);
        logic [31:0] w;
        w = mem[a[23:2]];
        case (a[1:0])
            2'b00: flash_read_byte = w[7:0];
            2'b01: flash_read_byte = w[15:8];
            2'b10: flash_read_byte = w[23:16];
            2'b11: flash_read_byte = w[31:24];
        endcase
    endfunction

    always_ff @(posedge clk_i or posedge cs_ni) begin
        if (cs_ni) begin
            st_q  <= ST_CMD;
            bit_cnt_q <= '0;
            dq_oe <= 1'b0;
            dq_o  <= '0;
            lo_nib <= 1'b0;
        end else if (sck_fall && st_q == ST_DATA) begin
            dq_oe <= 1'b1;
            if (cmd_q == 8'h6B && QU_EN) begin
                // 4 bits per SCK: MSB nibble then LSB nibble of the current
                // byte (byte at addr_q, little-endian word)
                dq_o <= lo_nib ? data_shift[3:0] : data_shift[7:4];
                if (lo_nib) begin
                    addr_q     <= addr_q + 24'd1;
                    data_shift <= flash_read_byte(addr_q + 24'd1);
                end
                lo_nib <= ~lo_nib;
            end else begin
                // 1 bit per SCK, MSB first
                dq_o[1]     <= data_shift[7];   // x1 data out = DQ1 (MISO)
                data_shift  <= {data_shift[6:0], 1'b0};
                bit_cnt_q   <= bit_cnt_q + 6'd1;
                if (bit_cnt_q == 6'd7) begin
                    bit_cnt_q  <= '0;
                    addr_q     <= addr_q + 24'd1;
                    data_shift <= flash_read_byte(addr_q + 24'd1);
                end
            end
        end else if (sck_rise) begin
            case (st_q)
                ST_CMD: begin
                    cmd_q <= {cmd_q[6:0], dq_io[0]};
                    bit_cnt_q <= bit_cnt_q + 6'd1;
                    if (bit_cnt_q == 6'd7) begin
                        bit_cnt_q <= '0;
                        // only the commands this design uses; anything else
                        // (e.g. quad reads with the QU bit clear) gets no
                        // response at all, like the real device. The full
                        // command word is {cmd_q[6:0], dq_io[0]}: cmd_q
                        // still holds only the first 7 bits on this edge.
                        if ({cmd_q[6:0], dq_io[0]} == 8'h03 ||
                            ({cmd_q[6:0], dq_io[0]} == 8'h6B && QU_EN))
                            st_q <= ST_ADDR;
                        else
                            st_q <= ST_DEAD;
                        addr_q <= '0;
                    end
                end
                ST_ADDR: begin
                    bit_cnt_q <= bit_cnt_q + 6'd1;
                    if (cmd_q == 8'h6B && QU_EN) begin
                        // quad: 4 bits per SCK, 24 bits = 6 quad cycles
                        addr_q  <= {addr_q[19:0], dq_io[3:0]};
                        if (bit_cnt_q == 6'd5) begin
                            bit_cnt_q <= '0;
                            st_q <= ST_DUMMY;
                        end
                    end else begin
                        // x1: 24 bits, one per SCK, MSB first
                        addr_q  <= {addr_q[22:0], dq_io[0]};
                        if (bit_cnt_q == 6'd23) begin
                            bit_cnt_q <= '0;
                            st_q <= ST_DATA;
                            // completed address (addr_q above is still the
                            // old value in this edge)
                            data_shift <= flash_read_byte({addr_q[22:0], dq_io[0]});
                        end
                    end
                end
                ST_DUMMY: begin
                    bit_cnt_q <= bit_cnt_q + 6'd1;
                    if (bit_cnt_q == 6'd7) begin
                        bit_cnt_q  <= '0;
                        st_q       <= ST_DATA;
                        dq_oe      <= 1'b1;
                        data_shift <= flash_read_byte(addr_q);
                        lo_nib     <= 1'b0;
                    end
                end
                ST_DATA: ; // data driven on the SCK falling edge below
                default: st_q <= ST_CMD; // ST_DEAD: stay unresponsive
            endcase
        end
    end

    logic lo_nib;

endmodule
