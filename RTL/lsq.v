// lsq.v  -  load queue (4) + store queue (4)
//
// STORES   dispatched in program order into a circular queue (head = oldest). Each store waits for its
//          base register and its data (CDB wakeup), computes address = base + imm, and then tells the
//          ROB it is "done" (sq_done_*). NOTHING is written to memory until the ROB commits the store:
//          st_commit = "the oldest store retires NOW" -> dmem write of the SQ head, entry freed.
//          A flush simply empties the queue: uncommitted stores never touched memory.
// LOADS    dispatched into a free slot. When the base register arrives the address is computed
//          (registered, 1 cycle). A load may then proceed only if
//             1. every OLDER store still in the SQ has a known address, and
//             2. the youngest older store that overlaps the load's bytes (if any) COVERS all of them and
//                already has its data  -> the load takes its data from that store (forwarding), or
//                it does not cover them  -> the load waits until that store has drained to memory.
//             Otherwise the load reads dmem. Which stores are "older" is remembered as a 4-bit mask
//             (one bit per SQ slot) taken when the load is dispatched; bits are cleared as stores drain.
//          The aligned / sign-extended result goes into ONE output register (ld_out_*), which waits
//          there until the CDB arbiter grants it (ld_grant). One load is started per cycle, and a new
//          one is only started when the output register will be free for its result.
//
// Timing of a load that reads dmem:  cycle t: dmem_re/dmem_raddr  -> t+1: data on dmem_rdata, aligned and
// written into the output register  -> t+2: ld_out_valid (request to the bus).
// A forwarded load writes the output register at the end of the cycle it is selected.
//
// Misaligned accesses are NOT supported (word accesses must have addr[1:0]=0, half-word addr[0]=0).
// Addresses are 12 bits wide (base + offset, bits [11:0]) and compared on bits [11:2], exactly like the 4 KB dmem that
// ignores the upper address bits.
module lsq #(
    parameter AGEN = 0       // 1 = address generation fused with the operand capture / dispatch (one cycle faster loads and stores)
) (
    input  wire clk,
    input  wire reset_n,
    input  wire flush_valid,
    // dispatch
    input  wire lq_wr,
    input  wire sq_wr,
    input  wire [3:0] disp_tag,
    input  wire [4:0] disp_op,          // {2'b00, funct3}: width and sign of the access
    input  wire disp_src1_rdy,
    input  wire [31:0] disp_src1,       // base address (value, or producer tag in [3:0])
    input  wire disp_src2_rdy,
    input  wire [31:0] disp_src2,       // store data (value, or producer tag in [3:0]); unused for loads
    input  wire [31:0] disp_imm,        // address offset
    // wakeup
    input  wire cdb_valid,
    input  wire [3:0] cdb_tag,
    input  wire [31:0] cdb_data,
    // dmem
    input  wire [31:0] dmem_rdata,
    output wire dmem_re,
    output wire [31:0] dmem_raddr,
    output wire dmem_we,
    output wire [31:0] dmem_waddr,
    output wire [31:0] dmem_wdata,
    output wire [3:0] dmem_be,
    // commit / CDB handshake
    input  wire st_commit,
    input  wire ld_grant,
    output wire lq_full,
    output wire sq_full,
    output wire sq_done_valid,
    output wire [3:0] sq_done_tag,
    output wire ld_out_valid,
    output wire [3:0] ld_out_tag,
    output wire [31:0] ld_out_data,
    // early wake-up for the ALU reservation stations: a load result is written into the output register at the
    // END of this cycle, so a consumer may issue next cycle and take it from ld_out_data
    output wire ld_early_valid,
    output wire [3:0] ld_early_tag
);
 
    // ------------------------------------------------------------------------------------------
    // helper functions
    // ------------------------------------------------------------------------------------------
    // which of the 4 bytes of the word an access touches (same encoding as the dmem write strobe)
    function [3:0] bytemask(input [1:0] sz, input [1:0] a);
        begin
            case (sz)
                2'b00:   bytemask = 4'b0001 << a;               // byte
                2'b01:   bytemask = a[1] ? 4'b1100 : 4'b0011;   // half
                default: bytemask = 4'b1111;                    // word
            endcase
        end
    endfunction
 
    // store data replicated into every lane it could occupy; the strobe picks the right one
    function [31:0] stshift(input [1:0] sz, input [31:0] d);
        begin
            case (sz)
                2'b00:   stshift = {4{d[7:0]}};
                2'b01:   stshift = {2{d[15:0]}};
                default: stshift = d;
            endcase
        end
    endfunction
 
    // pick the bytes of a loaded word, sign- or zero-extend (f3 = funct3 of the load)
    function [31:0] ldalign(input [2:0] f3, input [1:0] a, input [31:0] w);
        reg [7:0]  b;
        reg [15:0] h;
        begin
            case (a)
                2'd0:    b = w[7:0];
                2'd1:    b = w[15:8];
                2'd2:    b = w[23:16];
                default: b = w[31:24];
            endcase
            h = a[1] ? w[31:16] : w[15:0];
            case (f3)
                3'b000:  ldalign = {{24{b[7]}}, b};      // LB
                3'b001:  ldalign = {{16{h[15]}}, h};     // LH
                3'b100:  ldalign = {24'd0, b};           // LBU
                3'b101:  ldalign = {16'd0, h};           // LHU
                default: ldalign = w;                    // LW
            endcase
        end
    endfunction
 
    // ------------------------------------------------------------------------------------------
    // store queue state
    // ------------------------------------------------------------------------------------------
    reg        sq_valid [0:3];
    reg [3:0]  sq_tag   [0:3];
    reg [1:0]  sq_sz    [0:3];
    reg [11:0] sq_imm   [0:3];
    reg        sq_brdy  [0:3];
    reg [11:0] sq_bval  [0:3];       // base value (only bits [11:0] matter: the memory is 4 KB) / tag in [3:0]
    reg        sq_drdy  [0:3];
    reg [31:0] sq_dval  [0:3];       // data value / tag
    reg        sq_av    [0:3];       // address computed
    reg [11:0] sq_addr  [0:3];
    reg        sq_rep   [0:3];       // sq_done already reported to the ROB
    reg [1:0]  sq_head, sq_tail;
 
    // ------------------------------------------------------------------------------------------
    // load queue state
    // ------------------------------------------------------------------------------------------
    reg        lq_valid [0:3];
    reg [3:0]  lq_tag   [0:3];
    reg [2:0]  lq_f3    [0:3];
    reg [11:0] lq_imm   [0:3];
    reg        lq_brdy  [0:3];
    reg [11:0] lq_bval  [0:3];
    reg        lq_av    [0:3];
    reg [11:0] lq_addr  [0:3];
    reg        lq_iss   [0:3];       // already sent to dmem (waiting for its data)
    reg [3:0]  lq_mask  [0:3];       // SQ slots holding stores that are older than this load
 
    // load output register + dmem read in flight
    reg        ld_v;
    reg [3:0]  ld_tag_q;
    reg [31:0] ld_data_q;
    reg        inflight;
    reg [1:0]  inf_idx;
 
    // ------------------------------------------------------------------------------------------
    // combinational: per-store byte masks / data, per-load eligibility
    // ------------------------------------------------------------------------------------------
    reg [3:0]  sq_bytes [0:3];
    reg [31:0] sq_wd    [0:3];
    integer    ia, ib, jb, kb, ic, id_, ie, iff, is_;   // one loop variable per always block (they must not be shared)
 
    always @(*) begin
        for (ia = 0; ia < 4; ia = ia + 1) begin
            sq_bytes[ia] = bytemask(sq_sz[ia], sq_addr[ia][1:0]);
            sq_wd[ia]    = stshift(sq_sz[ia], sq_dval[ia]);
        end
    end
 
    reg        elig  [0:3];          // load i may be started now (ignoring the output-register condition)
    reg        fwd   [0:3];          // ... by forwarding
    reg [1:0]  fidx  [0:3];          // ... from this store
    reg        blk, ovf;
    reg [1:0]  yi;
    reg [3:0]  lbytes;
 
    always @(*) begin
        for (ib = 0; ib < 4; ib = ib + 1) begin
            blk = 1'b0; ovf = 1'b0; yi = 2'd0;
            lbytes = bytemask(lq_f3[ib][1:0], lq_addr[ib][1:0]);
            for (kb = 0; kb < 4; kb = kb + 1) begin
                jb = (sq_head + kb) & 3;                       // k = 0 is the oldest store
                if (lq_mask[ib][jb] && sq_valid[jb]) begin
                    if (!sq_av[jb])
                        blk = 1'b1;
                    else if (sq_addr[jb][11:2] == lq_addr[ib][11:2] && ((sq_bytes[jb] & lbytes) != 4'b0000)) begin
                        ovf = 1'b1;                          // later k overrides: ends as the youngest
                        yi  = jb[1:0];
                    end
                end
            end
            fidx[ib] = yi;
            fwd[ib]  = 1'b0;
            elig[ib] = 1'b0;
            if (lq_valid[ib] && lq_av[ib] && !lq_iss[ib] && !blk) begin
                if (!ovf) begin
                    elig[ib] = 1'b1;                                          // memory is up to date for this load
                end else if (((sq_bytes[yi] & lbytes) == lbytes) && sq_drdy[yi]) begin
                    elig[ib] = 1'b1;                                          // forward from the youngest older store
                    fwd[ib]  = 1'b1;
                end
            end
        end
    end
 
    // ---- choose one load (lowest slot number), if the output register can take its result ----
    wire can_start = ~inflight & (~ld_v | ld_grant);
 
    reg        sel_v;
    reg [1:0]  sel;
    always @(*) begin
        sel_v = 1'b0; sel = 2'd0;
        for (ic = 3; ic >= 0; ic = ic - 1)
            if (elig[ic]) begin sel_v = 1'b1; sel = ic[1:0]; end
        sel_v = sel_v & can_start;
    end
 
    wire        start_fwd  = sel_v &  fwd[sel];
    wire        start_dmem = sel_v & ~fwd[sel];
 
    assign dmem_re    = start_dmem;
    assign dmem_raddr = start_dmem ? {20'd0, lq_addr[sel]} : 32'd0;
 
    // ---- a read that was started last cycle completes now ----
    wire [31:0] ld_word_inf = ldalign(lq_f3[inf_idx], lq_addr[inf_idx][1:0], dmem_rdata);
    wire [31:0] ld_word_fwd = ldalign(lq_f3[sel],     lq_addr[sel][1:0],     sq_wd[fidx[sel]]);
 
    // ---- store commit: write the head of the SQ to dmem ----
    wire        commit_go = st_commit & sq_valid[sq_head];
    assign dmem_we    = commit_go;
    assign dmem_waddr = {20'd0, sq_addr[sq_head]};
    assign dmem_wdata = sq_wd[sq_head];
    assign dmem_be    = sq_bytes[sq_head];
 
    // ---- tell the ROB which store has address + data (one per cycle, lowest slot first) ----
    reg        done_v;
    reg [1:0]  done_i;
    always @(*) begin
        done_v = 1'b0; done_i = 2'd0;
        for (id_ = 3; id_ >= 0; id_ = id_ - 1)
            if (sq_valid[id_] && sq_av[id_] && sq_drdy[id_] && !sq_rep[id_]) begin done_v = 1'b1; done_i = id_[1:0]; end
    end
    assign sq_done_valid = done_v;
    assign sq_done_tag   = sq_tag[done_i];
 
    // ---- full flags, outputs ----
    assign sq_full = sq_valid[sq_tail];
    assign lq_full = lq_valid[0] & lq_valid[1] & lq_valid[2] & lq_valid[3];
 
    assign ld_early_valid = start_fwd | inflight;
    assign ld_early_tag   = start_fwd ? lq_tag[sel] : lq_tag[inf_idx];
 
    assign ld_out_valid = ld_v;
    assign ld_out_tag   = ld_tag_q;
    assign ld_out_data  = ld_data_q;
 
    // ---- first free load slot ----
    reg       lq_free_v;
    reg [1:0] lq_free_i;
    always @(*) begin
        lq_free_v = 1'b0; lq_free_i = 2'd0;
        for (ie = 3; ie >= 0; ie = ie - 1)
            if (!lq_valid[ie]) begin lq_free_v = 1'b1; lq_free_i = ie[1:0]; end
    end
 
    // dispatch-time operand capture (the producer may be broadcasting THIS cycle)
    wire        d_b_hit = ~disp_src1_rdy & cdb_valid & (disp_src1[3:0] == cdb_tag);
    wire        d_d_hit = ~disp_src2_rdy & cdb_valid & (disp_src2[3:0] == cdb_tag);
    wire        d_b_rdy = disp_src1_rdy | d_b_hit;
    wire        d_d_rdy = disp_src2_rdy | d_d_hit;
    wire [11:0] d_b_val = d_b_hit ? cdb_data[11:0] : disp_src1[11:0];
    wire [31:0] d_d_val = d_d_hit ? cdb_data : disp_src2;
 
    // store slots that are older than a load dispatched this cycle: all valid ones, except the one that leaves now
    reg [3:0] sq_older;
    always @(*) begin
        for (iff = 0; iff < 4; iff = iff + 1)
            sq_older[iff] = sq_valid[iff] & ~(commit_go & (sq_head == iff));
    end
 
    // ------------------------------------------------------------------------------------------
    // sequential
    // ------------------------------------------------------------------------------------------
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            for (is_ = 0; is_ < 4; is_ = is_ + 1) begin sq_valid[is_] <= 1'b0; lq_valid[is_] <= 1'b0; end
            sq_head <= 2'd0; sq_tail <= 2'd0;
            ld_v <= 1'b0; inflight <= 1'b0; inf_idx <= 2'd0;
        end else if (flush_valid) begin
            for (is_ = 0; is_ < 4; is_ = is_ + 1) begin sq_valid[is_] <= 1'b0; lq_valid[is_] <= 1'b0; end
            sq_head <= 2'd0; sq_tail <= 2'd0;
            ld_v <= 1'b0; inflight <= 1'b0;
        end else begin
            // ---------------- wakeup + address generation ----------------
            for (is_ = 0; is_ < 4; is_ = is_ + 1) begin
                if (sq_valid[is_]) begin
                    if (!sq_brdy[is_] && cdb_valid && sq_bval[is_][3:0] == cdb_tag) begin
                        sq_brdy[is_] <= 1'b1; sq_bval[is_] <= cdb_data[11:0];
                        if (AGEN != 0) begin sq_addr[is_] <= cdb_data[11:0] + sq_imm[is_]; sq_av[is_] <= 1'b1; end
                    end
                    if (!sq_drdy[is_] && cdb_valid && sq_dval[is_][3:0] == cdb_tag) begin
                        sq_drdy[is_] <= 1'b1; sq_dval[is_] <= cdb_data;
                    end
                    if (AGEN == 0 && sq_brdy[is_] && !sq_av[is_]) begin
                        sq_addr[is_] <= sq_bval[is_] + sq_imm[is_];
                        sq_av[is_]   <= 1'b1;
                    end
                end
                if (lq_valid[is_]) begin
                    if (!lq_brdy[is_] && cdb_valid && lq_bval[is_][3:0] == cdb_tag) begin
                        lq_brdy[is_] <= 1'b1; lq_bval[is_] <= cdb_data[11:0];
                        if (AGEN != 0) begin lq_addr[is_] <= cdb_data[11:0] + lq_imm[is_]; lq_av[is_] <= 1'b1; end
                    end
                    if (AGEN == 0 && lq_brdy[is_] && !lq_av[is_]) begin
                        lq_addr[is_] <= lq_bval[is_] + lq_imm[is_];
                        lq_av[is_]   <= 1'b1;
                    end
                    // a store that leaves the SQ is no longer "older and in the way"
                    if (commit_go) lq_mask[is_][sq_head] <= 1'b0;
                end
            end
            if (done_v) sq_rep[done_i] <= 1'b1;
 
            // ---------------- store commit ----------------
            if (commit_go) begin
                sq_valid[sq_head] <= 1'b0;
                sq_head <= sq_head + 2'd1;
            end
 
            // ---------------- load start ----------------
            if (start_dmem) begin
                lq_iss[sel] <= 1'b1;
                inflight    <= 1'b1;
                inf_idx     <= sel;
            end
            if (start_fwd) begin
                ld_v        <= 1'b1;
                ld_tag_q    <= lq_tag[sel];
                ld_data_q   <= ld_word_fwd;
                lq_valid[sel] <= 1'b0;
            end else if (inflight) begin
                ld_v        <= 1'b1;
                ld_tag_q    <= lq_tag[inf_idx];
                ld_data_q   <= ld_word_inf;
                lq_valid[inf_idx] <= 1'b0;
                inflight    <= 1'b0;
            end else if (ld_grant) begin
                ld_v        <= 1'b0;
            end
 
            // ---------------- dispatch ----------------
            if (sq_wr && !sq_full) begin
                sq_valid[sq_tail] <= 1'b1;
                sq_tag[sq_tail]   <= disp_tag;
                sq_sz[sq_tail]    <= disp_op[1:0];
                sq_imm[sq_tail]   <= disp_imm[11:0];
                sq_brdy[sq_tail]  <= d_b_rdy;
                sq_bval[sq_tail]  <= d_b_val;
                sq_drdy[sq_tail]  <= d_d_rdy;
                sq_dval[sq_tail]  <= d_d_val;
                sq_av[sq_tail]    <= (AGEN != 0) && d_b_rdy;
                sq_addr[sq_tail]  <= d_b_val + disp_imm[11:0];       // only used when sq_av is set at dispatch (AGEN)
                sq_rep[sq_tail]   <= 1'b0;
                sq_tail <= sq_tail + 2'd1;
            end
            if (lq_wr && lq_free_v) begin
                lq_valid[lq_free_i] <= 1'b1;
                lq_tag[lq_free_i]   <= disp_tag;
                lq_f3[lq_free_i]    <= disp_op[2:0];
                lq_imm[lq_free_i]   <= disp_imm[11:0];
                lq_brdy[lq_free_i]  <= d_b_rdy;
                lq_bval[lq_free_i]  <= d_b_val;
                lq_av[lq_free_i]    <= (AGEN != 0) && d_b_rdy;
                lq_addr[lq_free_i]  <= d_b_val + disp_imm[11:0];     // only used when lq_av is set at dispatch (AGEN)
                lq_iss[lq_free_i]   <= 1'b0;
                lq_mask[lq_free_i]  <= sq_older;
            end
        end
    end
 
endmodule

