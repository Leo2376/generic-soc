// AXI5 ATOP (RISC-V AMO) emulation shim.
//
// The CVA6 hpdcache issues AMOs as AXI5 atomic transactions: AW with
// atop != 0 (ATOP_ATOMICLOAD for lr-like AMOs, ATOP_ATOMICSWAP for
// amoswap, ATOP_ATOMICSTORE for sc) plus a single-beat W carrying the
// AMO operand. Per AXI5, the slave must return BOTH B and, for
// load/swap types, an R beat carrying the ORIGINAL memory data.
//
// Neither the PULP serial link, the AXI downsizer nor any downstream
// memory controller implements AXI5 atomics, so the R never comes back
// and the core hangs forever (observed in sim on the kernel's first
// amoor.d in set_cpu_online()).
//
// This module intercepts every AW with atop != 0 and emulates the
// atomic with plain read-modify-write transactions downstream:
//   1. capture AW (atop, id, addr, size) and W (operand)
//   2. plain AR burst (full 64-bit word, no lock/atop)
//   3. compute the new word: the operand lane is selected by
//      addr[2:0] per the size, combined with the old value per the
//      atop operation (ADD/CLR/EOR/SET/SMAX/SMIN/UMAX/UMIN/SWAP;
//      ATOP_ATOMICCMP is never produced by CVA6 and is treated as
//      SWAP)
//   4. plain AW+W write-back of the full 64-bit word
//   5. respond to the master: R(old value in the addressed lane) + B,
//      except ATOP_ATOMICSTORE (sc) which only gets B with
//      RESP_EXOKAY (CVA6's axi_adapter maps sc success/failure onto
//      the B resp code and expects EXOKAY for success; single-hart ->
//      always succeeds)
//
// Everything else (atop == 0) passes through untouched, including LR
// which is a plain AR with lock=1 (downstream ignores lock).
//
// Single master, one outstanding emulated atomic: the CVA6 AXI adapter
// serialises AMOs (no bursts, one pending AMO at a time), and the only
// other AXI traffic comes from the same CPU through this same shim, so
// read/modify/write races cannot occur here.
module amo_emul #(
    parameter type axi_req_t  = logic,
    parameter type axi_resp_t = logic,
    parameter int unsigned AxiIdWidth   = 5,
    parameter int unsigned AxiAddrWidth = 64,
    parameter int unsigned AxiDataWidth = 64
) (
    input  logic      clk_i,
    input  logic      rst_ni,
    // slave port (from CVA6)
    input  axi_req_t  slv_req_i,
    output axi_resp_t slv_resp_o,
    // master port (to width converter / system bus)
    output axi_req_t  mst_req_o,
    input  axi_resp_t mst_resp_i
);

  localparam int unsigned NumBytes = AxiDataWidth / 8;
  typedef logic [AxiDataWidth-1:0] data_t;

  // AXI constants (from pulp axi_pkg; duplicated to avoid an import here)
  localparam logic [1:0] BURST_INCR   = 2'b01;
  localparam logic [1:0] RESP_OKAY    = 2'b00;
  localparam logic [1:0] RESP_EXOKAY  = 2'b01;

  // ATOP encoding (pulp axi_pkg)
  //   atop[5:4]: 01 = atomic store (B only), 10 = atomic load (R+B),
  //              11 = swap/cmp (R+B)
  //   atop[2:0]: operation
  localparam logic [5:4] ATOP_STORE = 2'b01;
  localparam logic [5:4] ATOP_LOAD  = 2'b10;
  localparam logic [5:4] ATOP_SWAP  = 2'b11;
  localparam logic [2:0] OP_ADD  = 3'b000;
  localparam logic [2:0] OP_CLR  = 3'b001;
  localparam logic [2:0] OP_EOR  = 3'b010;
  localparam logic [2:0] OP_SET  = 3'b011;
  localparam logic [2:0] OP_SMAX = 3'b100;
  localparam logic [2:0] OP_SMIN = 3'b101;
  localparam logic [2:0] OP_UMAX = 3'b110;
  localparam logic [2:0] OP_UMIN = 3'b111;

  // FSM
  typedef enum logic [2:0] {
    S_PASS,       // pass-through
    S_CAP_W,      // capture AMO operand (W beat) after AW handshake
    S_READ,       // issue plain AR, wait R
    S_WRITE,      // issue plain AW+W, wait acceptances
    S_WAIT_B,     // drain the downstream B of the emulated write
    S_RSP_R,      // return R to master
    S_RSP_B       // return B to master
  } state_e;
  state_e state_q, state_d;

  logic [5:0]              atop_q;
  logic [AxiIdWidth-1:0]   id_q;
  logic [AxiAddrWidth-1:0] addr_q;
  logic [2:0]              size_q;
  data_t                   old_q;      // word as read from memory
  data_t                   opnd_q;     // captured AMO operand
  data_t                   rsp_data_q; // R data for the master
  logic                    ar_done_q;  // emulated AR accepted downstream
  logic                    aw_done_q;  // emulated AW accepted downstream
  logic                    w_done_q;   // emulated W accepted downstream

  logic is_store_atop;
  assign is_store_atop = (atop_q[5:4] == ATOP_STORE);
  logic is_atop;
  assign is_atop = (slv_req_i.aw_valid && (slv_req_i.aw.atop != 6'b0));

  // Outstanding locked write (SC) tracking for the S_PASS path.
  logic        sc_pend_q, sc_pend_d;
  logic [AxiIdWidth-1:0] sc_id_q, sc_id_d;

  // ---- lane selection --------------------------------------------------
  // Byte offset of the AMO lane within the 8-byte word, and lane width
  // in bytes.  Use the captured request: while this FSM is busy, the live
  // AW channel may belong to a different transaction.
  logic [2:0] lane_off;   // starting byte (multiple of lane width)
  logic [3:0] lane_bytes;
  always_comb begin
    unique case (size_q[1:0])
      2'b00: begin lane_off = addr_q[2:0];            lane_bytes = 4'd1; end
      2'b01: begin lane_off = {addr_q[2:1], 1'b0};    lane_bytes = 4'd2; end
      2'b10: begin lane_off = {addr_q[2], 2'b00};     lane_bytes = 4'd4; end
      default: begin lane_off = 3'd0; lane_bytes = 4'd8; end
    endcase
  end

  // Byte-enable of the lane within the word.
  logic [NumBytes-1:0] wmask;
  logic [3:0]          lane_end;
  assign lane_end = lane_off + lane_bytes;  // 4-bit ctx: max 8, no wrap
  always_comb begin
    wmask = '0;
    for (int unsigned i = 0; i < NumBytes; i++) begin
      if ((i[3:0] >= {1'b0, lane_off}) && (i[3:0] < lane_end)) begin
        wmask[i] = 1'b1;
      end
    end
  end

  // Current old-word value: registered, except during the AR response
  // beat of S_READ where the fresh read data is used directly (so the
  // combinational newv/rsp_data_d are correct on the capture edge).
  data_t old_now;
  assign old_now = (state_q == S_READ && mst_resp_i.r_valid &&
                    (mst_resp_i.r.id == id_q)) ? mst_resp_i.r.data : old_q;

  // Lane-isolated, right-aligned 64-bit views (zero-extended to the
  // 64-bit container; the lane's own bits keep their value/sign).
  logic [63:0] old_lane, op_lane;
  assign old_lane = (old_now >> (lane_off * 8)) & (64'hFFFF_FFFF_FFFF_FFFF >> ((8 - lane_bytes) * 8));
  assign op_lane  = (opnd_q >> (lane_off * 8)) & (64'hFFFF_FFFF_FFFF_FFFF >> ((8 - lane_bytes) * 8));

  // AMO operation on right-aligned lane values.
  logic [63:0] res_lane;
  always_comb begin
    unique case (atop_q[2:0])
      OP_ADD:  res_lane = old_lane + op_lane;
      OP_CLR:  res_lane = old_lane & ~op_lane;
      OP_EOR:  res_lane = old_lane ^ op_lane;
      OP_SET:  res_lane = old_lane | op_lane;
      OP_SMAX: res_lane = sgt(op_lane, old_lane, lane_bytes) ? op_lane : old_lane;
      OP_SMIN: res_lane = sgt(old_lane, op_lane, lane_bytes) ? op_lane : old_lane;
      OP_UMAX: res_lane = (op_lane > old_lane) ? op_lane : old_lane;
      OP_UMIN: res_lane = (op_lane < old_lane) ? op_lane : old_lane;
      default: res_lane = op_lane;  // SWAP (and unsupported CMP)
    endcase
  end

  // Signed a > b for the lane width (values right-aligned in 64-bit).
  function automatic logic sgt(logic [63:0] a, b, logic [3:0] nbytes);
    unique case (nbytes)
      4'd1:    return $signed(a[7:0])   > $signed(b[7:0]);
      4'd2:    return $signed(a[15:0])  > $signed(b[15:0]);
      4'd4:    return $signed(a[31:0])  > $signed(b[31:0]);
      default: return $signed(a)       > $signed(b);
    endcase
  endfunction

  // Merge the computed lane into the old word through the byte mask.
  data_t newv;
  always_comb begin
    newv = old_now;
    for (int unsigned i = 0; i < NumBytes; i++) begin
      if (wmask[i]) begin
        newv[i*8 +: 8] = res_lane[(i[3:0] - lane_off)*8 +: 8];
      end
    end
  end

  // Old value delivered on R, in the byte lanes a plain read of the
  // addressed size would place it (CVA6's amo unit does any further
  // sign/zero extension itself based on the AMO size).
  data_t rsp_data_d;
  always_comb begin
    rsp_data_d = '0;
    for (int unsigned i = 0; i < NumBytes; i++) begin
      if (wmask[i]) begin
        rsp_data_d[i*8 +: 8] = old_now[i*8 +: 8];
      end
    end
  end

  // ---- FSM -------------------------------------------------------------
  always_comb begin
    state_d = state_q;
    mst_req_o  = '0;
    slv_resp_o = '0;
    sc_pend_d  = sc_pend_q;
    sc_id_d    = sc_id_q;

    unique case (state_q)
      S_PASS: begin
        // Full pass-through: forward everything, copy responses back.
        mst_req_o  = slv_req_i;
        slv_resp_o = mst_resp_i;
        // SC (CVA6 issues lr/sc with atop==0 and lock==1; the axi_adapter
        // maps SC success/failure onto the B resp code, expecting EXOKAY
        // for success). Downstream non-atomic slaves answer OKAY; single
        // hart, no contention -> report every locked write as exclusive.
        if (sc_pend_q && mst_resp_i.b_valid &&
            (mst_resp_i.b.id == sc_id_q)) begin
          slv_resp_o.b.resp = RESP_EXOKAY;
        end
        if (is_atop) begin
          // Intercept: do not forward this AW downstream.
          mst_req_o.aw_valid  = 1'b0;
          // CRITICAL: also suppress W — otherwise the AMO's write data
          // leaks downstream with no matching AW, corrupting the
          // downstream slave's write buffer and causing subsequent
          // plain writes to be lost (observed as refcount_t
          // "addition on 0" in alloc_mnt_ns during Linux boot).
          mst_req_o.w_valid   = 1'b0;
          // Accept AW and W immediately (CVA6's adapter presents both
          // and waits for aw_ready & w_ready for single-beat AMOs).
          slv_resp_o.aw_ready = 1'b1;
          slv_resp_o.w_ready  = 1'b1;
          if (slv_req_i.w_valid) begin
            state_d = S_READ;
          end else begin
            state_d = S_CAP_W;
          end
        end else if (slv_req_i.aw_valid && mst_resp_i.aw_ready &&
                     slv_req_i.aw.lock) begin
          // Locked write accepted downstream: it is an SC; remember it
          // so its B response can be upgraded to EXOKAY.
          sc_pend_d = 1'b1;
          sc_id_d   = slv_req_i.aw.id;
        end
        if (mst_resp_i.b_valid && slv_req_i.b_ready && sc_pend_q &&
            (mst_resp_i.b.id == sc_id_q)) begin
          // The SC's B handshake completed.
          sc_pend_d = 1'b0;
        end
      end

      S_CAP_W: begin
        slv_resp_o.w_ready = 1'b1;
        if (mst_resp_i.r_valid && (mst_resp_i.r.id != id_q)) begin
          slv_resp_o.r_valid = 1'b1;
          slv_resp_o.r       = mst_resp_i.r;
          mst_req_o.r_ready  = slv_req_i.r_ready;
        end
        if (slv_req_i.w_valid) begin
          state_d = S_READ;
        end
      end

      S_READ: begin
        // Issue ONE AR (valid dropped after ar_ready), then wait for R.
        // Address MUST be 8-byte aligned: the lane extraction
        // (old_lane = old_now >> lane_off*8) assumes the read data
        // starts at the aligned word base.  An unaligned AR would
        // return a shifted word and corrupt the lane value (and the
        // subsequent write-back would hit the wrong bytes).
        mst_req_o.ar_valid = !ar_done_q;
        mst_req_o.ar = '{
            id:     id_q,
            addr:   {addr_q[AxiAddrWidth-1:3], 3'b000},
            len:    8'b0,
            size:   3'b11,           // full 64-bit word
            burst:  BURST_INCR,
            lock:   1'b0,
            cache:  4'b0,
            prot:   3'b0,
            qos:    4'b0,
            region: 4'b0,
            user:   '0,
            default: '0
        };
        if (mst_resp_i.r_valid && (mst_resp_i.r.id != id_q)) begin
          // Foreign in-flight read response (e.g. an I$ refill racing
          // with the AMO): forward it to the core untouched, do NOT
          // consume it as the AMO's old-data response.
          slv_resp_o.r_valid = 1'b1;
          slv_resp_o.r       = mst_resp_i.r;
          mst_req_o.r_ready  = slv_req_i.r_ready;
        end else if (mst_resp_i.r_valid) begin
          mst_req_o.r_ready = 1'b1;
          state_d = S_WRITE;
        end
      end

      S_WRITE: begin
        // AW and W handshakes complete independently (the downstream
        // width converter accepts the channels at different times).
        if (mst_resp_i.r_valid && (mst_resp_i.r.id != id_q)) begin
          slv_resp_o.r_valid = 1'b1;
          slv_resp_o.r       = mst_resp_i.r;
          mst_req_o.r_ready  = slv_req_i.r_ready;
        end
        mst_req_o.aw_valid = !aw_done_q;
        mst_req_o.aw = '{
            id:     id_q,
            addr:   {addr_q[AxiAddrWidth-1:3], 3'b000},  // 8-byte aligned (see AR)
            len:    8'b0,
            size:   3'b11,
            burst:  BURST_INCR,
            lock:   1'b0,
            cache:  4'b0,
            prot:   3'b0,
            qos:    4'b0,
            region: 4'b0,
            atop:   6'b0,            // plain write downstream
            user:   '0,
            default: '0
        };
        mst_req_o.w_valid = !w_done_q;
        mst_req_o.w = '{
            data: newv,
            strb: '1,
            last: 1'b1,
            user:   '0,
            default: '0
        };
        if (aw_done_q && w_done_q) begin
          state_d = S_WAIT_B;
        end
      end

      // Drain the downstream B of the emulated write BEFORE answering
      // the master: the width converter keeps at most one outstanding
      // write; leaving its B undelivered would deadlock the next
      // emulated AMO's AW behind it (observed in sim).
      S_WAIT_B: begin
        if (mst_resp_i.b_valid && (mst_resp_i.b.id != id_q)) begin
          // Foreign write response: forward to the core.
          slv_resp_o.b_valid = 1'b1;
          slv_resp_o.b       = mst_resp_i.b;
          mst_req_o.b_ready  = slv_req_i.b_ready;
        end else if (mst_resp_i.b_valid) begin
          mst_req_o.b_ready = 1'b1;
          state_d = S_RSP_R;
        end
      end

      S_RSP_R: begin
        if (!is_store_atop) begin
          slv_resp_o.r_valid = 1'b1;
          slv_resp_o.r = '{
              id:   id_q,
              data: rsp_data_q,
              resp: RESP_OKAY,
              last: 1'b1,
              user: '0,
              default: '0
          };
          if (slv_req_i.r_ready) begin
            state_d = S_RSP_B;
          end
        end else begin
          state_d = S_RSP_B;
        end
      end

      S_RSP_B: begin
        slv_resp_o.b_valid = 1'b1;
        slv_resp_o.b = '{
            id:   id_q,
            resp: is_store_atop ? RESP_EXOKAY : RESP_OKAY,
            user: '0,
            default: '0
        };
        if (slv_req_i.b_ready) begin
          state_d = S_PASS;
        end
      end

      default: state_d = S_PASS;
    endcase

    // A normal write may still be awaiting its B response when an AMO
    // starts.  Forward those foreign B beats while the AMO is active;
    // otherwise the downsizer can fill its response FIFO and backpressure
    // the emulated AW forever (a circular wait).
    if (((state_q == S_CAP_W) || (state_q == S_READ) ||
         (state_q == S_WRITE)) && mst_resp_i.b_valid &&
        (mst_resp_i.b.id != id_q)) begin
      slv_resp_o.b_valid = 1'b1;
      slv_resp_o.b       = mst_resp_i.b;
      mst_req_o.b_ready  = slv_req_i.b_ready;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q    <= S_PASS;
      atop_q     <= 6'b0;
      sc_pend_q  <= 1'b0;
      sc_id_q    <= '0;
      id_q       <= '0;
      addr_q     <= '0;
      size_q     <= 3'b0;
      old_q      <= '0;
      opnd_q     <= '0;
      rsp_data_q <= '0;
      ar_done_q  <= 1'b0;
      aw_done_q  <= 1'b0;
      w_done_q   <= 1'b0;
    end else begin
      state_q <= state_d;
      sc_pend_q <= sc_pend_d;
      sc_id_q   <= sc_id_d;

      // track downstream AW/W acceptance of the emulated write
      if (state_q == S_WRITE) begin
        if (!aw_done_q && mst_resp_i.aw_ready) aw_done_q <= 1'b1;
        if (!w_done_q && mst_resp_i.w_ready)  w_done_q  <= 1'b1;
      end else begin
        aw_done_q <= 1'b0;
        w_done_q  <= 1'b0;
      end

      // track AR acceptance of the emulated read
      if (state_q == S_READ) begin
        if (!ar_done_q && mst_resp_i.ar_ready) ar_done_q <= 1'b1;
      end else begin
        ar_done_q <= 1'b0;
      end

      // capture AW on acceptance (edges from S_PASS/S_CAP_W into S_READ)
      if (state_q == S_PASS && is_atop) begin
        atop_q <= slv_req_i.aw.atop;
        id_q   <= slv_req_i.aw.id;
        addr_q <= slv_req_i.aw.addr;
        size_q <= slv_req_i.aw.size;
      end
      // capture W operand on acceptance
      if (((state_q == S_PASS && is_atop) || state_q == S_CAP_W) &&
          slv_req_i.w_valid) begin
        opnd_q <= slv_req_i.w.data;
      end
      // capture read data (old value) and its lane-extended R form
      if (state_q == S_READ && mst_resp_i.r_valid &&
          (mst_resp_i.r.id == id_q)) begin
        old_q      <= mst_resp_i.r.data;
        rsp_data_q <= rsp_data_d;
      end
    end
  end

`ifndef FAST_SIM
  // pragma translate_off
  always_ff @(posedge clk_i) begin
    if (rst_ni) begin
      if (is_atop) begin
        assert (slv_req_i.aw.len == 8'b0)
          else $fatal(1, "amo_emul: burst atop AW not supported");
      end
      if (state_q == S_PASS && is_atop) begin
        assert (lane_end <= 4'd8)
          else $fatal(1, "amo_emul: AMO lane crosses word boundary");
      end
    end
  end
  always_ff @(posedge clk_i) begin
    if (rst_ni) begin
      if (state_q != state_d)
        $display("[AMO] %0d->%0d atop=%h t=%0t", state_q, state_d, atop_q, $time);
      if (slv_req_i.aw_valid && slv_resp_o.aw_ready)
        $display("[AMO] AW acc id=%0d addr=%h atop=%h t=%0t",
                 slv_req_i.aw.id, slv_req_i.aw.addr, slv_req_i.aw.atop, $time);
      if (mst_req_o.ar_valid && mst_resp_i.ar_ready)
        $display("[AMO] AR issue addr=%h t=%0t", mst_req_o.ar.addr, $time);
      if (mst_resp_i.r_valid && mst_req_o.r_ready)
        $display("[AMO] R recv data=%h t=%0t", mst_resp_i.r.data, $time);
      if (mst_req_o.aw_valid && mst_resp_i.aw_ready)
        $display("[AMO] AW issue t=%0t", $time);
      if (mst_req_o.w_valid && mst_resp_i.w_ready)
        $display("[AMO] W issue data=%h t=%0t", mst_req_o.w.data, $time);
      if (mst_resp_i.b_valid && mst_req_o.b_ready)
        $display("[AMO] B drain t=%0t", $time);
      if (slv_resp_o.r_valid && slv_req_i.r_ready)
        $display("[AMO] R send data=%h t=%0t", slv_resp_o.r.data, $time);
      if (slv_resp_o.b_valid && slv_req_i.b_ready)
        $display("[AMO] B send t=%0t", $time);
    end
  end
  // pragma translate_on
`endif

endmodule
