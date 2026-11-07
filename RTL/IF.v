// ifetch.v  -  instruction fetch
//   * the PC register and the next-PC mux
//   * the stall logic
//   * the "_d" registers that line imem's answer up with the pc it belongs to
//   * a 4-entry instruction queue (IQ) between fetch and id_stage
//
// TIMELINE of one instruction (imem has a 1-cycle synchronous read):
//
//   cycle t     imem_addr = pc           the ROM latches the word at the end of the cycle
//   cycle t+1   imem_rdata = that word   it is WRITTEN into the IQ (if the fetch was real)
//   cycle t+2   it sits in the IQ        id_stage sees iq_valid / iq_instr / iq_pc / iq_exc
//
// In cycle t+1 the pc register has already moved on, so everything that DESCRIBES the
// instruction arriving from imem (its pc, "was this a real fetch", "was that pc bad") must be
// delayed by one cycle: registers pc_d, valid_d, exc_d.
//
// REDIRECTS: flush_valid (from commit: a mispredicted branch retired, flush_pc is the right
// pc) and jump_valid (from id_stage: a JAL/JALR was resolved, jump_pc is its target). Both
// mean: the next pc is the given one, EVERYTHING already fetched is on the wrong path (the
// queue, the instruction arriving from imem this cycle, the address being read this cycle),
// so it all has to be thrown away. If both come in the same cycle, flush wins: the jump
// belongs to an instruction YOUNGER than the mispredicted branch, so it is wrong-path too.
//
// Reset is active-low and asynchronous; the pc starts at 0.
module ifetch #(
    // FAST = 1: the fetch stage pre-decodes the word that arrives from imem. A JAL or a branch that the static predictor
    //   takes redirects the fetch IN THE SAME CYCLE (no bubble at all), and a mispredicted branch retiring at commit
    //   redirects it in the same cycle too (one cycle less to refill). The queue entry remembers "already redirected"
    //   (iq_pre) so that id_stage does not redirect a second time. FAST = 0: the original timing (a taken branch costs
    //   two bubbles, the refill after a flush takes three cycles).
    parameter FAST      = 0,
    parameter PRED_MODE = 1,                 // must equal id_stage's PRED_MODE (0 not taken, 1 taken, 2 backward taken, 3 dynamic)
    parameter BHT_BITS  = 6                  // PRED_MODE 3: branch history table of 2**BHT_BITS two-bit counters, indexed by pc[BHT_BITS+1:2]
) (
    // global
    input  wire        clk,
    input  wire        reset_n,
    // redirects
    input  wire        flush_valid,
    input  wire [31:0] flush_pc,
    input  wire        jump_valid,
    input  wire [31:0] jump_pc,
    // PRED_MODE 3: training from commit (a conditional branch retired)
    input  wire        bht_we,
    input  wire [BHT_BITS-1:0] bht_idx,
    input  wire        bht_taken,
    // from ID / imem
    input  wire        iq_pop,               // id_stage takes the queue head this cycle
    input  wire [31:0] imem_rdata,
    // to imem
    output wire [31:0] imem_addr,
    // instruction queue head (to ID)
    output wire        iq_valid,
    output wire [31:0] iq_instr,
    output wire [31:0] iq_pc,
    output wire        iq_exc,               // fetch exception: this pc cannot be fetched
    output wire        iq_pred,              // PRED_MODE 3: the prediction made for this branch when it was fetched
    output wire        iq_pre,               // FAST: fetch already redirected for this instruction (JAL / predicted-taken branch)
    output wire        iq_full               // 4 entries inside (debug only)
);
 
    // ---- state (written for you) ----
    reg [31:0] pc;                           // address presented to imem this cycle
    reg [31:0] pc_d;                         // pc of the instruction arriving on imem_rdata
    reg        valid_d;                      // ... and "that fetch was real, not thrown away"
    reg        exc_d;                        // ... and "its pc was bad"
    reg        q_pred  [0:3];                // the direction predicted for the entry (conditional branches)
    reg        q_pre   [0:3];                // FAST: fetch was already redirected for this entry
 
    reg [31:0] q_instr [0:3];                // the queue: circular buffer of 4 entries
    reg [31:0] q_pc    [0:3];
    reg        q_exc   [0:3];
    reg [1:0]  wr_ptr;                       // next entry to write
    reg [1:0]  rd_ptr;                       // head of the queue
    reg [2:0]  cnt;                          // number of entries inside, 0 .. 4
 
    wire [31:0] fa;                          // the address really presented to imem this cycle (= pc unless FAST redirects)
    assign imem_addr = fa;
 
    // ---- REDIRECT SELECT ----
    // ------------------------------------------------------------------------------------
    // TODO 1 (easy): redirect_any = a flush or a jump; sel = which pc to take:
    //                2'd2 flush, 2'd1 jump, 2'd0 neither (go on with pc+4). Flush has priority.
    // ------------------------------------------------------------------------------------
    wire       redirect_any = flush_valid | jump_valid;          // TODO
    wire [1:0] sel          = flush_valid ? 2'd2 : (jump_valid ? 2'd1 : 2'd0);   // flush wins over jump
 
    // ---- NEXT PC ----
    reg [31:0] next_pc;
    wire [31:0] fa_p4 = fa + 32'd4;          // the address after the one presented now (fa = pc unless FAST redirects)
    always @(*) begin
        case (sel)
            2'd0: next_pc = fa_p4;
            // --------------------------------------------------------------------------
            // TODO 2 (easy): the other two labels (jump, flush)
            // --------------------------------------------------------------------------
            2'd1: next_pc = jump_pc;
            2'd2: next_pc = (FAST != 0) ? fa_p4 : flush_pc;   // FAST: flush_pc was fetched right now, so go on after it
            default: next_pc = fa_p4;   // (sel = 3 never happens; never leave a case without default)
        endcase
    end
 
    // ---- STALL ----
    // ------------------------------------------------------------------------------------
    // TODO 3 (hard): stall = "do not let a new instruction enter the pipeline this cycle".
    //   Then the pc holds and this cycle's imem read is thrown away (see TODO 6).
    //   The IQ must have a free slot for EVERY instruction already on its way:
    //     * the `cnt` entries inside it, and
    //     * the instruction arriving from imem THIS cycle (valid_d = 1), which is written
    //       at the end of this cycle,
    //   and this cycle's fetch would need one more slot next cycle.
    //   (a) iq_full (cnt == 4) is NOT early enough: think of cnt = 3 and valid_d = 1.
    //   (b) Ignore iq_pop here (a pop this cycle is only a bonus; using it would put the
    //       whole id_stage into the stall path).
    //   Write the condition so that the queue can never overflow, but also never stalls
    //   when popping every cycle (steady state: cnt = 1, valid_d = 1).
    // ------------------------------------------------------------------------------------
    wire stall = (valid_d & (cnt == 3'd3)) | (cnt == 3'd4);   // same as (cnt + valid_d) >= 4
 
    // ---- FAST: pre-decode of the word that arrives from imem this cycle ----
    //   A JAL, or a conditional branch that the static predictor takes (same rule as id_stage), is redirected NOW:
    //   the address presented to imem this cycle is the branch target instead of pc, so the target arrives one
    //   cycle behind the branch with no bubble. No redirect while stalled (the queue has no room for one more
    //   instruction); then id_stage redirects as before.
    wire [31:0] pw       = imem_rdata;
    wire        pre_jal  = (pw[6:0] == 7'h6F);
    wire        pre_br   = (pw[6:0] == 7'h63) & (pw[14:13] != 2'b01);          // funct3 010 / 011 are illegal
    // branch history table (PRED_MODE 3): 2-bit saturating counters, read with the pc of the arriving word, trained at commit.
    // The prediction is taken ONCE, here, and travels with the instruction (q_pred), because the table can change before
    // id_stage looks at the branch.
    reg [1:0] bht [0:(1<<BHT_BITS)-1];
    integer   bi;
    wire [1:0] bht_cur = bht[pc_d[BHT_BITS+1:2]];
    wire [1:0] bht_old = bht[bht_idx];
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            for (bi = 0; bi < (1 << BHT_BITS); bi = bi + 1) bht[bi] <= 2'b10;          // weakly taken
        end else if (bht_we) begin
            if (bht_taken) bht[bht_idx] <= (bht_old == 2'b11) ? 2'b11 : bht_old + 2'b01;
            else           bht[bht_idx] <= (bht_old == 2'b00) ? 2'b00 : bht_old - 2'b01;
        end
    end
    wire        pre_tkn  = (PRED_MODE == 1) | ((PRED_MODE == 2) & pw[31]) | ((PRED_MODE == 3) & bht_cur[1]);
    wire        pre_cand = (FAST != 0) & valid_d & ~exc_d & (pre_jal | (pre_br & pre_tkn));
    wire [31:0] pre_imm  = pre_jal ? {{12{pw[31]}}, pw[19:12], pw[20], pw[30:21], 1'b0}
                                   : {{20{pw[31]}}, pw[7], pw[30:25], pw[11:8], 1'b0};
    wire [31:0] pre_tgt  = pc_d + pre_imm;
    // No term for flush_valid / jump_valid here on purpose: when either one is active the arriving word is thrown away anyway (wr_en = 0), a flush
    // has priority in `fa` below, and for a jump the read made now is wasted (valid_d is 0 next cycle). Leaving them out keeps the long
    // id_stage path (jump_valid) out of the address that goes to the block RAM.
    wire        pre_hit  = pre_cand & ~stall;
    assign fa = ((FAST != 0) & flush_valid) ? flush_pc : (pre_hit ? pre_tgt : pc);
 
    // ---- PC REGISTER ----
    // ------------------------------------------------------------------------------------
    // TODO 4 (medium): pc_en and the pc register.
    //   pc_en: the pc loads next_pc unless we stall. BUT a redirect must work even while the
    //   queue is full and stalling. What happens if it does not? (the queue is cleared by the
    //   redirect, so it has room again)
    //   pc register: reset to 0 (async, active low), loads next_pc when pc_en.
    // ------------------------------------------------------------------------------------
    wire pc_en = redirect_any | !stall;      // a redirect works even while stalled
 
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n)    pc <= 32'd0;
        else if (pc_en)  pc <= next_pc;
    end
 
    // ---- ALIGNMENT REGISTERS: describe the instruction arriving on imem_rdata ----
    // ------------------------------------------------------------------------------------
    // TODO 5 (easy): pc_bad - this pc cannot be fetched. Two reasons:
    //   (i) it is outside imem (imem is 4 KB: word index = pc[11:2], so any bit above 11 set), 
    //   (ii) it is not word aligned (pc[1:0] != 0; a JALR can produce odd targets)
    // ------------------------------------------------------------------------------------
    wire pc_bad = (|fa[31:12]) | (|fa[1:0]);   // outside the 4 KB imem, or not word aligned
 
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            valid_d <= 1'b0;
            pc_d    <= 32'd0;
            exc_d   <= 1'b0;
        end else begin
            pc_d  <= fa;                     // the address that was presented this cycle ...
            exc_d <= pc_bad;                 // ... and whether it was bad
            // --------------------------------------------------------------------------
            // TODO 6 (hard): valid_d - will the word that imem returns next cycle be a REAL
            //   instruction that has to be queued? The read made THIS cycle is useless in
            //   two situations. Which two? (hint: one is about the stall, one about a
            //   redirect that happens right now.) If you forget one, a duplicate or a
            //   wrong-path instruction ends up in the queue.
            // --------------------------------------------------------------------------
            // a stalled read and a read made during a redirect are thrown away; FAST: the read made during a flush is the
            // real one (it fetches flush_pc), only a jump from id_stage still wastes it
            valid_d <= (FAST != 0) ? (flush_valid | (!stall & !jump_valid)) : (!stall & !redirect_any);
        end
    end
 
    // ---- QUEUE WRITE AND POP ----
    // ------------------------------------------------------------------------------------
    // TODO 7 (medium): wr_en  - write the arriving instruction into the queue this cycle.
    //                  pop_ok - the head really is consumed this cycle.
    //   wr_en: the arriving instruction is real (valid_d) and not wrong-path (a redirect
    //          in this very cycle kills it, too).
    //   pop_ok: id_stage asserts iq_pop, but a pop while the queue is EMPTY must be ignored
    //          (otherwise cnt underflows and the queue breaks).
    // ------------------------------------------------------------------------------------
    wire wr_en  = valid_d & !redirect_any;                      // TODO
    wire pop_ok = !(cnt == 0) & iq_pop;                      // TODO
 
    // entry data: no reset needed, only entries between rd_ptr and wr_ptr are ever looked at
    always @(posedge clk) begin
        if (wr_en) begin
            q_instr[wr_ptr] <= imem_rdata;
            // ----------------------------------------------------------------------
            // TODO 8a (easy): store the other two fields of the entry (what describes
            //                 the instruction? it is in the _d registers)
            // ----------------------------------------------------------------------
            q_pc[wr_ptr]  <= pc_d;
            q_exc[wr_ptr] <= exc_d;
            q_pre[wr_ptr] <= pre_hit;
            q_pred[wr_ptr] <= pre_br & pre_tkn;
        end
    end
 
    // pointers and count
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            wr_ptr <= 2'd0;
            rd_ptr <= 2'd0;
            cnt    <= 3'd0;
        end else if (redirect_any) begin
            // ----------------------------------------------------------------------
            // TODO 8b (easy): empty the queue (this has priority over everything below:
            //                 even if a pop happens in the same cycle, nothing survives)
            // ----------------------------------------------------------------------
            wr_ptr <= 2'd0;
            rd_ptr <= 2'd0;
            cnt    <= 3'd0;
        end else begin
            if (wr_en)  wr_ptr <= wr_ptr + 2'd1;
            if (pop_ok) rd_ptr <= rd_ptr + 2'd1;
            cnt <= cnt + {2'b00, wr_en} - {2'b00, pop_ok};
            // ----------------------------------------------------------------------
            // TODO 8c (hard): a write moves wr_ptr, a pop moves rd_ptr, and cnt follows
            //   both. Both can happen in the same cycle (then cnt stays the same).
            //   The pointers are 2 bits wide so they wrap 3 -> 0 by themselves. Take care
            //   with the width of cnt +/- a 1-bit value.
            // ----------------------------------------------------------------------
        end
    end
 
    // ---- QUEUE HEAD (to id_stage) ----
    assign iq_instr = q_instr[rd_ptr];
    // ------------------------------------------------------------------------------------
    // TODO 9 (easy): iq_pc, iq_exc (same idea as iq_instr), iq_valid (queue not empty),
    //                iq_full (queue completely full)
    // ------------------------------------------------------------------------------------
    assign iq_pc    = q_pc[rd_ptr];
    assign iq_exc   = q_exc[rd_ptr];
    assign iq_pre   = (FAST != 0) & q_pre[rd_ptr];
    assign iq_pred  = q_pred[rd_ptr];
    assign iq_valid = (cnt != 3'd0);
    assign iq_full  = (cnt == 3'd4);
 
endmodule

