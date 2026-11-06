// tb_ifetch_btb.v - self-checking testbench for the BTB part of ifetch.v (BTB_BITS > 0): a JALR whose target the BTB knows redirects fetch
// in the same cycle it arrives from imem (iq_pre = 1, iq_ptgt = the remembered target), the stand-in for id_stage checks the guess exactly like
// id_stage does (no jump when iq_pre and iq_ptgt equal the real target, otherwise a jump) and trains the BTB with every JALR it dispatches.
// Derived from tb_ifetch_fast.v (same ROM, random flushes, stalls, history-table training, same stream monitor).
// run: iverilog -g2005 -P tb_ifetch_btb.BT=4 -P tb_ifetch_btb.PM=3 -o sim tb_ifetch_btb.v ../rtl/ifetch.v ../rtl/btb.v && vvp sim
//
// The imem is a ROM of random words: plain ALU words, JAL, conditional branches (funct3 2 and 3 are illegal and must NOT be
// treated as branches), JALR and a few random words.  The testbench plays id_stage: it pops the queue head and, exactly like
// id_stage, asks for a jump when the popped instruction is a JALR, or a JAL / predicted-taken branch whose fetch has NOT
// already been redirected (iq_pre = 0).  It also sends random flushes, stalls (no pops) and history-table training.
// The monitor checks, for every popped instruction:
//   * its pc is exactly the pc the stream should have (target of the last redirect, or pc+4, or - for JAL / predicted
//     branch - pc + immediate): nothing lost, repeated or stale, whether fetch or id_stage did the redirect
//   * iq_instr belongs to iq_pc; iq_exc is right; iq_pre is only ever set on a JAL / legal predicted-taken branch (never in FAST = 0)
//   * the prediction iq_pred follows the static rule (PM 1, 2, 0) or the 2-bit counter model of the history table (PM 3)
// Directed phases check the TIMING: with FAST a JAL costs no bubble and a flush refills one cycle sooner.
`timescale 1ns/1ps
module tb_ifetch_btb;
    parameter FAST = 1;
    parameter PM   = 3;
    parameter BT   = 4;                       // BTB_BITS: 2**BT entries
    parameter JUNK = 0;                       // 1: in the random phase the BTB is also taught entries that id_stage never would (non-JALR pcs, illegal-funct3 JALR pcs, random targets): fetch must still only redirect for a legal JALR
    localparam BB  = 6;

    reg clk = 0;
    always #5 clk = ~clk;

    reg         reset_n = 0;
    reg         flush_valid = 0, jump_valid = 0, iq_pop = 0;
    reg  [31:0] flush_pc = 32'hDEAD_BEE0, jump_pc = 32'hDEAD_BEE4;
    reg         bht_we = 0; reg [BB-1:0] bht_idx = 0; reg bht_taken = 0;
    reg         btb_we = 0; reg [31:0] btb_pc = 0, btb_target = 0;
    wire [31:0] iq_ptgt;
    wire [31:0] imem_rdata_w;
    reg  [31:0] imem_rdata;
    wire [31:0] imem_addr, iq_instr, iq_pc;
    wire        iq_valid, iq_exc, iq_full, iq_pre, iq_pred;

    ifetch #(.FAST(FAST), .PRED_MODE(PM), .BHT_BITS(BB), .BTB_BITS(BT)) dut (
        .clk(clk), .reset_n(reset_n), .flush_valid(flush_valid), .flush_pc(flush_pc),
        .jump_valid(jump_valid), .jump_pc(jump_pc), .iq_pop(iq_pop), .imem_rdata(imem_rdata),
        .bht_we(bht_we), .bht_idx(bht_idx), .bht_taken(bht_taken),
        .btb_we(btb_we), .btb_pc(btb_pc), .btb_target(btb_target), .iq_ptgt(iq_ptgt),
        .imem_addr(imem_addr), .iq_valid(iq_valid), .iq_instr(iq_instr), .iq_pc(iq_pc),
        .iq_exc(iq_exc), .iq_pre(iq_pre), .iq_pred(iq_pred), .iq_full(iq_full));

    // ---- the ROM ----
    reg [31:0] rom [0:1023];
    function [31:0] encJ(input integer off);       // JAL x1, off (bytes)
        reg [31:0] o; begin o = off; encJ = {o[20], o[10:1], o[11], o[19:12], 5'd1, 7'h6F}; end
    endfunction
    function [31:0] encB(input integer off, input [2:0] f3);  // B-type, rs1 = x1, rs2 = x2
        reg [31:0] o; begin o = off; encB = {o[12], o[10:5], 5'd2, 5'd1, f3, o[4:1], o[11], 7'h63}; end
    endfunction
    integer w, r;
    initial begin
        for (w = 0; w < 1024; w = w + 1) begin
            r = {$random} % 100;
            if      (r < 45) rom[w] = 32'h0000_0013 | (({$random} % 32) << 7);                 // ADDI-like
            else if (r < 55) rom[w] = encJ((({$random} % 200) - 100) * 4);
            else if (r < 58) rom[w] = encJ((({$random} % 262144) - 131072) * 4);           // far jumps: the whole 21-bit offset range (target usually outside imem)
            else if (r < 80) rom[w] = encB((({$random} % 64) - 32) * 4, {$random} % 8);       // all funct3 incl. the illegal 2 and 3
            else if (r < 88) rom[w] = encB((({$random} % 2048) - 1024) * 4, {$random} % 8);   // the whole 13-bit offset range (+-4 KB)
            else if (r < 94) rom[w] = 32'h0000_0067 | (({$random} % 32) << 15);               // JALR
            else if (r < 97) rom[w] = 32'h0000_0067 | (({$random} % 32) << 15) | (({$random} % 7 + 1) << 12);   // JALR with funct3 != 0: ILLEGAL, must never be treated as a JALR
            else             rom[w] = $random;
        end
        // directed area, words 512 ... : ALU, ALU, JAL +5 words, ..., plain
        for (w = 512; w < 600; w = w + 1) rom[w] = 32'h0000_0013 | (w << 7);
        rom[514] = encJ(20);                       // pc 0x808 -> 0x81C
        rom[519] = encJ(-12);                      // pc 0x81C -> 0x810 ... a short loop between 0x810 .. 0x81C
        rom[530] = 32'h0000_0067 | (5'd3 << 15);   // JALR x0, 0(x3) at pc 0x848
    end
    always @(posedge clk) imem_rdata <= rom[imem_addr[11:2]];

    integer errors = 0, checks = 0;
    task chk(input cond, input [639:0] name);
        begin checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors <= 25) $display("FAIL %0s (t=%0t)", name, $time); end end
    endtask

    // ---- decode helpers (same rules as decoder.v) ----
    function is_jal(input [31:0] i);  is_jal = (i[6:0] == 7'h6F); endfunction
    function is_br(input [31:0] i);   is_br  = (i[6:0] == 7'h63) && (i[14:13] != 2'b01); endfunction
    function is_jalr(input [31:0] i); is_jalr = (i[6:0] == 7'h67) && (i[14:12] == 3'b000); endfunction
    function [31:0] immJ(input [31:0] i); immJ = {{12{i[31]}}, i[19:12], i[20], i[30:21], 1'b0}; endfunction
    function [31:0] immB(input [31:0] i); immB = {{20{i[31]}}, i[7], i[30:25], i[11:8], 1'b0}; endfunction

    // ---- the history-table model (PM 3): same update rule, read with the pc of the word that is being queued ----
    reg [1:0] m_bht [0:(1<<BB)-1];
    reg       exp_pred [0:3];                  // expected prediction of every queue slot
    integer k;
    initial for (k = 0; k < (1 << BB); k = k + 1) m_bht[k] = 2'b10;

    // ---- the BTB model: a table of (valid, pc, target), the same rules as btb.v (12-bit pc space, update visible next cycle) ----
    localparam BE = (BT > 0) ? (1 << BT) : 1;
    reg        m_bv [0:BE-1];
    reg [31:0] m_bp [0:BE-1];
    reg [31:0] m_bt [0:BE-1];
    reg        exp_ind [0:3];                  // expected: fetch was redirected by the BTB for the entry in this queue slot
    reg [31:0] exp_pt  [0:3];                  // ... and to which target
    integer    bk;
    initial begin for (bk = 0; bk < BE; bk = bk + 1) begin m_bv[bk] = 0; m_bp[bk] = 0; m_bt[bk] = 0; end
                  for (bk = 0; bk < 4; bk = bk + 1) begin exp_ind[bk] = 0; exp_pt[bk] = 0; end end
    function b_hit(input [31:0] p);
        integer ix;
        begin ix = (BT > 0) ? p[BT+1:2] : 0; b_hit = (BT > 0) && m_bv[ix] && (m_bp[ix][11:BT+2] == p[11:BT+2]); end
    endfunction
    function [31:0] b_tgt(input [31:0] p);
        integer ix;
        begin ix = (BT > 0) ? p[BT+1:2] : 0; b_tgt = b_hit(p) ? m_bt[ix] : 32'd0; end
    endfunction
    integer bu;
    reg     b_pcok, b_tok;

    // ---- the id_stage stand-in ----
    integer pop_mode = 1;                      // 0 never  1 whenever valid  2 half of the time  3 random (also when empty)
    reg     rnd_en = 0;
    integer flush_rate = 0;
    reg  [31:0] rtgt;
    reg  do_pop, want_jump;
    reg  [31:0] jt;
    reg  [31:0] cur_jt = 0;                    // the real target of the JALR at the queue head (the monitor uses it)
    reg         dir_en = 0;                    // directed phases: every JALR goes to dir_tgt
    reg  [31:0] dir_tgt = 0;
    // the real target of a JALR at pc: mostly the same one every time (the BTB can learn it), sometimes another, rarely a bad one
    function [31:0] real_tgt(input [31:0] pc);
        integer q;
        reg [31:0] t;
        begin
            q = {$random} % 100;
            t = ((pc[11:2] * 13 + 5) % 300) << 2;
            if      (q < 70) real_tgt = t;
            else if (q < 92) real_tgt = (({$random} % 300) << 2);
            else if (q < 94) real_tgt = (({$random} % 300) << 2) | 32'd2;                   // misaligned target: fetch exception
            else if (q < 96) real_tgt = (({$random} % 300) << 2) | (32'd1 << (12 + ({$random} % 20)));   // outside imem
            else             real_tgt = $random & 32'hFFFF_FFFE;
        end
    endfunction
    always @(negedge clk) if (rnd_en) begin
        flush_valid <= (({$random} % 1000) < flush_rate);
        flush_pc    <= (({$random} % 300) << 2) | ((({$random} % 40) == 0) ? 32'd2 : 32'd0);     // sometimes misaligned
        bht_we      <= ({$random} % 3 == 0);
        bht_idx     <= $random;
        bht_taken   <= $random;
    end
    // pop / jump decision: made a little after the negedge, when flush_valid of this cycle is known
    always @(negedge clk) begin
        #1;
        case (pop_mode)
            0: do_pop = 1'b0;
            1: do_pop = iq_valid;
            2: do_pop = iq_valid & $random;
            default: do_pop = $random;
        endcase
        if (flush_valid) do_pop = 1'b0;                       // dispatch_go has ~flush_valid
        iq_pop <= do_pop;
        // jump exactly as id_stage does it
        want_jump = 1'b0; jt = 32'd0;
        if (!iq_exc) begin
            if (is_jalr(iq_instr))                 begin jt = dir_en ? dir_tgt : real_tgt(iq_pc); want_jump = !(iq_pre && (iq_ptgt === jt)); end
            else if (!iq_pre && is_jal(iq_instr))  begin want_jump = 1'b1; jt = iq_pc + immJ(iq_instr); end
            else if (!iq_pre && is_br(iq_instr) && iq_pred) begin want_jump = 1'b1; jt = iq_pc + immB(iq_instr); end
        end
        cur_jt = jt;
        jump_valid <= do_pop & iq_valid & want_jump;
        jump_pc    <= want_jump ? jt : 32'hDEAD_BEE4;
        // every JALR that is dispatched teaches the BTB (id_stage: btb_we = dispatch_go & is_jalr)
        btb_we     <= do_pop & iq_valid & !iq_exc & is_jalr(iq_instr);
        btb_pc     <= iq_pc;
        btb_target <= jt;
        if (JUNK != 0 && rnd_en && !(do_pop & iq_valid & !iq_exc & is_jalr(iq_instr)) && ({$random} % 4 == 0)) begin
            btb_we     <= 1'b1;
            btb_pc     <= ({$random} % 2) ? iq_pc : (({$random} % 300) << 2);
            btb_target <= ({$random} % 300) << 2;
        end
    end

    // ---- the monitor ----
    reg [31:0] exp_pc = 0;
    reg        exp_en = 0;                     // exp_pc is only meaningful after the first redirect / from reset
    integer    n_jalr = 0, n_jhit = 0, n_jok = 0;
    integer    popped = 0, n_pre = 0, n_jal = 0, n_br = 0, n_brtk = 0, n_exc = 0, n_flush = 0;
    reg        mon_en = 0;
    reg [31:0] nxt;
    integer    cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    always @(posedge clk) if (reset_n && mon_en) begin
        // slot expectations for the words being written into the queue now
        if (dut.wr_en) begin
            if (is_br(imem_rdata)) begin
                case (PM)
                    0: exp_pred[dut.wr_ptr] = 1'b0;
                    1: exp_pred[dut.wr_ptr] = 1'b1;
                    2: exp_pred[dut.wr_ptr] = imem_rdata[31];
                    default: exp_pred[dut.wr_ptr] = m_bht[dut.pc_d[BB+1:2]][1];
                endcase
            end else exp_pred[dut.wr_ptr] = 1'b0;
            exp_ind[dut.wr_ptr] = (BT > 0) && (FAST != 0) && is_jalr(imem_rdata) && !dut.exc_d && b_hit(dut.pc_d) && !dut.stall;
            exp_pt[dut.wr_ptr]  = b_tgt(dut.pc_d);
        end
        if (iq_valid) begin
            chk(iq_instr === rom[iq_pc[11:2]], "iq_instr does not belong to iq_pc");
            chk(iq_exc === ((|iq_pc[31:12]) | (|iq_pc[1:0])), "iq_exc wrong for this pc");
            chk(iq_pred === exp_pred[dut.rd_ptr], "iq_pred is not the prediction of the rule / table model");
            if (iq_pre) begin
                chk(FAST != 0, "iq_pre set although FAST = 0");
                chk(!iq_exc && (is_jal(iq_instr) || (is_br(iq_instr) && iq_pred) || (is_jalr(iq_instr) && BT > 0)), "iq_pre set on something that is not a JAL / predicted-taken branch / JALR the BTB knows");
            end
            if (is_jalr(iq_instr) && !iq_exc) begin
                chk(iq_pre === exp_ind[dut.rd_ptr], "JALR: iq_pre does not match the BTB model (hit and no stall <=> redirected by fetch)");
                if (iq_pre) chk(iq_ptgt === exp_pt[dut.rd_ptr], "JALR: iq_ptgt is not the target the BTB model remembers");
            end
        end
        if (iq_pop && iq_valid) begin
            popped = popped + 1;
            if (exp_en) chk(iq_pc === exp_pc, "popped pc is not the expected next pc (lost / repeated / stale / wrong target)");
            if (iq_pre) n_pre = n_pre + 1;
            if (is_jalr(iq_instr) && !iq_exc) begin
                n_jalr = n_jalr + 1;
                if (iq_pre) begin n_jhit = n_jhit + 1; if (iq_ptgt === cur_jt) n_jok = n_jok + 1; end
            end
            if (iq_exc) n_exc = n_exc + 1;
            else begin
                if (is_jal(iq_instr)) n_jal = n_jal + 1;
                if (is_br(iq_instr))  begin n_br = n_br + 1; if (iq_pred) n_brtk = n_brtk + 1; end
            end
            // where does the stream go on after this instruction?
            nxt = iq_pc + 32'd4;
            if (!iq_exc) begin
                if (is_jal(iq_instr))                         nxt = iq_pc + immJ(iq_instr);
                else if (is_br(iq_instr) && iq_pred)          nxt = iq_pc + immB(iq_instr);
                else if (is_jalr(iq_instr))                   nxt = cur_jt;
            end
            exp_pc = nxt; exp_en = 1;
        end
        if (flush_valid) begin exp_pc = flush_pc; exp_en = 1; n_flush = n_flush + 1; end
        // the BTB model is updated at the end of this cycle (btb.v: a bad pc is ignored, a target that cannot be stored invalidates)
        if (BT > 0 && btb_we) begin
            b_pcok = (btb_pc[31:12] == 0) && (btb_pc[1:0] == 0);
            b_tok  = (btb_target[31:12] == 0) && (btb_target[1:0] == 0);
            bu     = btb_pc[BT+1:2];
            if (b_pcok) begin m_bv[bu] = b_tok; m_bp[bu] = btb_pc; m_bt[bu] = btb_target; end
        end
        // the history-table model is updated at the end of this cycle
        if (bht_we) begin
            if (bht_taken) m_bht[bht_idx] = (m_bht[bht_idx] == 2'b11) ? 2'b11 : m_bht[bht_idx] + 2'b01;
            else           m_bht[bht_idx] = (m_bht[bht_idx] == 2'b00) ? 2'b00 : m_bht[bht_idx] - 2'b01;
        end
    end

    // ---- directed timing checks ----
    integer t_a, t_b, t_c;
    reg     watch = 0;
    always @(posedge clk) if (watch && iq_pop && iq_valid) begin
        if (iq_pc == 32'h0000_0804 && t_a < 0) t_a = cyc;
        if (iq_pc == 32'h0000_0808 && t_b < 0) t_b = cyc;      // the JAL
        if (iq_pc == 32'h0000_081C && t_c < 0) t_c = cyc;      // its target
    end

    // pops of two given pcs after a flush to 0x840 (the JALR is at 0x848)
    reg [31:0] wp1, wp2;
    integer    tw1, tw2;
    reg        watch2 = 0;
    always @(posedge clk) if (watch2 && iq_pop && iq_valid) begin
        if (iq_pc == wp1 && tw1 < 0) tw1 = cyc;
        if (iq_pc == wp2 && tw2 < 0) tw2 = cyc;
    end
    task jalr_phase(input [31:0] tgt, input integer dummy);
        begin
            dir_tgt = tgt; wp1 = 32'h0000_0848; wp2 = tgt; tw1 = -1; tw2 = -1;
            pop_mode = 1; rnd_en = 0;
            @(negedge clk); flush_valid = 1; flush_pc = 32'h0000_0840;
            @(negedge clk); flush_valid = 0;
            watch2 = 1;
            repeat (25) @(negedge clk);
            watch2 = 0;
            repeat (3) @(negedge clk);
        end
    endtask

    integer i, f0;
    initial begin
        for (i = 0; i < 4; i = i + 1) exp_pred[i] = 1'b0;
        #12; run_reset;
        // ---------------- directed: timing of a JAL (pc 0x808 -> 0x81C) and of a flush ----------------
        pop_mode = 1; rnd_en = 0;
        t_a = -1; t_b = -1; t_c = -1;
        @(negedge clk); flush_valid = 1; flush_pc = 32'h0000_0800;
        @(negedge clk); flush_valid = 0;
        watch = 1;
        repeat (30) @(negedge clk);
        watch = 0;
        $display("directed: t_a %0d t_b %0d t_c %0d", t_a, t_b, t_c);
        chk(t_b == t_a + 1, "directed: the JAL is not popped right after its predecessor");
        if (FAST != 0) chk(t_c == t_b + 1, "directed: FAST: the JAL target is not popped in the very next cycle (bubble)");
        else           chk(t_c == t_b + 3, "directed: FAST = 0: a JAL should cost two bubbles");
        // flush timing: flush in cycle T, the head at the target must be valid in T+2 (FAST) / T+3
        pop_mode = 0;
        @(negedge clk); flush_valid = 1; flush_pc = 32'h0000_0900; f0 = cyc;
        @(negedge clk); flush_valid = 0;
        @(negedge clk);
        if (FAST != 0) chk(iq_valid === 1'b1 && iq_pc === 32'h0000_0900, "directed: FAST: flush target is not at the queue head two cycles later");
        else           chk(iq_valid === 1'b0, "directed: FAST = 0: the queue should still be empty two cycles after a flush");
        @(negedge clk);
        chk(iq_valid === 1'b1 && iq_pc === 32'h0000_0900, "directed: flush target is not at the queue head three cycles later");

        // ---------------- directed: timing of a JALR at pc 0x848 with and without the BTB ----------------
        // (the BTB has not seen this JALR yet; every JALR of this phase goes to dir_tgt)
        dir_en = 1;
        jalr_phase(32'h0000_08A0, 0);                       // first time: unknown to the BTB -> id_stage redirects: 2 bubbles
        if (FAST != 0 && BT > 0) chk(tw2 == tw1 + 3 && tw1 > 0, "directed JALR 1: an unknown JALR should cost two bubbles"); else chk(tw2 == tw1 + 3 && tw1 > 0, "directed JALR 1: without a BTB a JALR costs two bubbles");
        jalr_phase(32'h0000_08A0, 0);                       // second time: the BTB knows it -> no bubble
        if (FAST != 0 && BT > 0) chk(tw2 == tw1 + 1 && tw1 > 0, "directed JALR 2: a JALR the BTB knows should cost no bubble"); else chk(tw2 == tw1 + 3 && tw1 > 0, "directed JALR 2: without a BTB a JALR costs two bubbles");
        jalr_phase(32'h0000_08C0, 0);                       // the target changed: the guess is wrong -> id_stage repairs it: 2 bubbles
        chk(tw2 == tw1 + 3 && tw1 > 0, "directed JALR 3: a wrong BTB guess should cost two bubbles and still reach the real target");
        jalr_phase(32'h0000_08C0, 0);                       // learned the new target -> no bubble again
        if (FAST != 0 && BT > 0) chk(tw2 == tw1 + 1 && tw1 > 0, "directed JALR 4: after learning the new target there should be no bubble"); else chk(tw2 == tw1 + 3 && tw1 > 0, "directed JALR 4: without a BTB a JALR costs two bubbles");
        // a target the BTB cannot store (misaligned) must not leave a usable entry behind
        dir_tgt = 32'h0000_08A2;
        jalr_phase(32'h0000_08A2, 1);                       // (jt = 0x8A2: fetch exception at the target, the target is popped as an exception)
        jalr_phase(32'h0000_08A2, 1);
        chk(tw2 == tw1 + 3 && tw1 > 0, "directed JALR 5: a target that cannot be stored must not be predicted");
        dir_en = 0;

        // ---------------- random stress, all pop policies ----------------
        for (i = 0; i < 4; i = i + 1) begin
            pop_mode = i; rnd_en = 1; flush_rate = (i == 0) ? 0 : 30;
            repeat (30000) @(negedge clk);
            rnd_en = 0; flush_valid = 0; bht_we = 0;
            repeat (3) @(negedge clk);
        end
        // a queue that stays full (never popped) and then a flush into it
        pop_mode = 0; rnd_en = 1; flush_rate = 5;
        repeat (20000) @(negedge clk);
        rnd_en = 0; flush_valid = 0; bht_we = 0;
        // coverage of what the test exercised
        $display("popped %0d, pre-redirected %0d, JAL %0d, legal branches %0d (predicted taken %0d), exceptions %0d, flushes %0d", popped, n_pre, n_jal, n_br, n_brtk, n_exc, n_flush);
        $display("JALR popped %0d, redirected by the BTB %0d (of those with the right target %0d)", n_jalr, n_jhit, n_jok);
        chk(popped > 20000 && n_jal > 500 && n_br > 1000 && n_flush > 100, "coverage: too little happened");
        if (FAST != 0) chk(n_pre > 300, "coverage: FAST never pre-redirected");
        if (FAST != 0 && BT > 0) chk(n_jalr > 1000 && n_jhit > (JUNK != 0 ? 150 : 300) && n_jok > 100 && n_jhit > n_jok, "coverage: the BTB was hardly used, or never wrong");
        $display("tb_ifetch_btb (FAST=%0d PM=%0d BT=%0d%0s): %0d checks, %0d errors  -> %0s", FAST, PM, BT, JUNK != 0 ? " JUNK" : "", checks, errors, errors == 0 ? "PASS" : "FAIL");
        $finish;
    end

    task run_reset; begin
        reset_n = 0; repeat (3) @(negedge clk); reset_n = 1; mon_en = 1; exp_en = 0;
    end endtask
    initial begin #50000000; $display("TIMEOUT"); $finish; end
endmodule
