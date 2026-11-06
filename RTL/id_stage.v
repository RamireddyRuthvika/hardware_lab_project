// id_stage.v  -  issue / dispatch stage
//
// Takes the instruction at the head of the instruction queue and, in ONE cycle:
//   1. decodes it (decoder.v)
//   2. looks up its source operands: RAT -> register file / ROB value / CDB (same-cycle) / "wait for tag"
//   3. checks that there is room (ROB, the reservation station or load/store queue it needs)
//   4. allocates a ROB entry, renames the destination register in the RAT
//   5. writes it into the right reservation station (or LSQ) with its operands
//   6. for JAL / JALR, and for a branch predicted taken: redirects the instruction fetch right here
// This module has no state except one bit that alternates between the two ALUs.
//
// dispatch_go = "the instruction at the queue head leaves the queue and enters the machine this
// cycle". Everything below that has a side effect is gated with it.
module id_stage #(
    // branch prediction made right here in ID:
    //   0 = always NOT taken   1 = always TAKEN   2 = backward taken / forward not taken (BTFN)   3 = history table in ifetch
    parameter PRED_MODE = 1
) (
    // global
    input  wire clk,
    input  wire reset_n,
    input  wire flush_valid,
    // from instruction queue
    input  wire iq_valid,
    input  wire [31:0] iq_instr,
    input  wire [31:0] iq_pc,
    input  wire iq_exc,
    input  wire iq_pred,                     // PRED_MODE 3: the direction ifetch's history table predicted for this branch
    input  wire iq_pre,                      // fetch already redirected for this JAL / predicted-taken branch (ifetch FAST)
    // from RAT / register file / ROB
    input  wire rs1_busy,
    input  wire [3:0] rs1_tag,
    input  wire rs2_busy,
    input  wire [3:0] rs2_tag,
    input  wire [31:0] rf_rdata1,
    input  wire [31:0] rf_rdata2,
    input  wire rob_rdy1,
    input  wire [31:0] rob_val1,
    input  wire rob_rdy2,
    input  wire [31:0] rob_val2,
    input  wire [3:0] rob_tail_tag,
    input  wire rob_full,
    // structural-hazard inputs
    input  wire rs_alu0_full,
    input  wire rs_alu1_full,
    input  wire rs_mul_full,
    input  wire rs_div_full,
    input  wire lq_full,
    input  wire sq_full,
    // same-cycle CDB bypass
    input  wire cdb_valid,
    input  wire [3:0] cdb_tag,
    input  wire [31:0] cdb_data,
    // to instruction queue / IF
    output wire iq_pop,
    output wire jump_valid,
    output wire [31:0] jump_pc,
    // to RAT / register file / ROB (lookup)
    output wire [4:0] rs1_idx,
    output wire [4:0] rs2_idx,
    output wire [3:0] peek_tag1,
    output wire [3:0] peek_tag2,
    // rename
    output wire rat_wr_en,
    output wire [4:0] rat_wr_rd,
    output wire [3:0] rat_wr_tag,
    // ROB allocate
    output wire rob_alloc,
    output wire [1:0] alloc_type,
    output wire [4:0] alloc_rd,
    output wire [31:0] alloc_value,
    output wire alloc_ready,
    output wire [31:0] alloc_target,         // branch: pc to restart from if the prediction was WRONG
    output wire alloc_pred,                  // branch: predicted taken
    output wire alloc_exc,
    // dispatch bundle
    output wire [3:0] disp_tag,
    output wire [4:0] disp_op,
    output wire disp_src1_rdy,
    output wire [31:0] disp_src1,
    output wire disp_src2_rdy,
    output wire [31:0] disp_src2,
    output wire [31:0] disp_imm,
    output wire rs_alu0_wr,
    output wire rs_alu1_wr,
    output wire rs_mul_wr,
    output wire rs_div_wr,
    output wire lq_wr,
    output wire sq_wr
);
 
    `include "opcode.vh"                     // FU_* classes
 
    // ROB entry types. Same values as in rob.v / commit.v; local names (T_*) so that they can
    // never clash with ROBT_* if you later move those constants into opcode.vh.
    localparam [1:0] T_REG = 2'd0, T_STORE = 2'd1, T_BRANCH = 2'd2, T_NONE = 2'd3;
 
    // =====================================================================================
    // 1. DECODE
    // =====================================================================================
    wire [4:0]  dec_rs1, dec_rs2, dec_rd;
    wire        dec_uses_rs1, dec_uses_rs2, dec_use_imm, dec_has_rd;
    wire [31:0] dec_imm;
    wire [2:0]  dec_fu_class;
    wire [4:0]  dec_op;
    wire        dec_is_branch, dec_is_jal, dec_is_jalr, dec_illegal;
 
    decoder u_decoder (
        .instr(iq_instr),
        .rs1(dec_rs1), .rs2(dec_rs2), .rd(dec_rd),
        .uses_rs1(dec_uses_rs1), .uses_rs2(dec_uses_rs2), .use_imm(dec_use_imm), .has_rd(dec_has_rd),
        .imm(dec_imm), .fu_class(dec_fu_class), .op(dec_op),
        .is_branch(dec_is_branch), .is_jal(dec_is_jal), .is_jalr(dec_is_jalr), .illegal(dec_illegal)
    );
 
    // An instruction is "exceptional" if its word is illegal OR it was fetched from a bad pc
    // (iq_exc). Such an instruction still gets a ROB entry (so that it reaches commit in order
    // and halts the core there) but does nothing else: no rename, no unit, no jump.
    // The decoder already zeroes its flags for an illegal word; iq_exc needs the same here.
    wire exc      = dec_illegal | iq_exc;
    wire is_jal   = dec_is_jal    & ~iq_exc;
    wire is_jalr  = dec_is_jalr   & ~iq_exc;
    wire is_br    = dec_is_branch & ~iq_exc;
    wire has_rd   = dec_has_rd    & ~iq_exc;
    wire [2:0] fu = iq_exc ? FU_JUMP : dec_fu_class;
 
    wire is_alu_c = (fu == FU_ALU) | (fu == FU_BRANCH);   // branches run on the ALUs
    wire is_mul_c = (fu == FU_MUL);
    wire is_div_c = (fu == FU_DIV);
    wire is_load  = (fu == FU_LOAD);
    wire is_store = (fu == FU_STORE);
 
    // ALU / MUL / DIV instruction that writes x0 has no effect at all (nop, li x0, ...):
    // it needs no unit, its ROB entry is born ready.
    wire no_exec  = ((fu == FU_ALU) | is_mul_c | is_div_c) & ~has_rd;
 
    // =====================================================================================
    // 2. SOURCE OPERANDS
    //    Priority: unused -> 0 | not renamed (x0 too) -> register file | producer already
    //    finished (ROB) -> ROB value | producer broadcasting THIS cycle -> CDB data |
    //    otherwise wait: the operand field carries the producer's ROB tag.
    // =====================================================================================
    assign rs1_idx   = dec_rs1;
    assign rs2_idx   = dec_rs2;
    assign peek_tag1 = rs1_tag;
    assign peek_tag2 = rs2_tag;
 
    wire byp1 = cdb_valid & (cdb_tag == rs1_tag);
    wire byp2 = cdb_valid & (cdb_tag == rs2_tag);
 
    reg        s1_rdy, s2_rdy;
    reg [31:0] s1_val, s2_val;
 
    always @(*) begin
        if (!dec_uses_rs1)   begin s1_rdy = 1'b1; s1_val = 32'd0;           end   // LUI, JAL: src1 = 0
        else if (!rs1_busy)  begin s1_rdy = 1'b1; s1_val = rf_rdata1;       end
        else if (rob_rdy1)   begin s1_rdy = 1'b1; s1_val = rob_val1;        end
        else if (byp1)       begin s1_rdy = 1'b1; s1_val = cdb_data;         end
        else                 begin s1_rdy = 1'b0; s1_val = {28'd0, rs1_tag}; end
    end
 
    always @(*) begin
        if (dec_use_imm)      begin s2_rdy = 1'b1; s2_val = dec_imm;           end   // I-type ALU, LUI
        else if (!dec_uses_rs2) begin s2_rdy = 1'b1; s2_val = 32'd0;           end   // load, jumps
        else if (!rs2_busy)   begin s2_rdy = 1'b1; s2_val = rf_rdata2;         end
        else if (rob_rdy2)    begin s2_rdy = 1'b1; s2_val = rob_val2;          end
        else if (byp2)        begin s2_rdy = 1'b1; s2_val = cdb_data;          end
        else                  begin s2_rdy = 1'b0; s2_val = {28'd0, rs2_tag};  end
    end
 
    // =====================================================================================
    // 3. STRUCTURAL HAZARDS AND DISPATCH
    // =====================================================================================
    reg  alu_rr;                                               // which ALU to try first
    // pick ALU1 if ALU0 is full, ALU0 if ALU1 is full, otherwise take turns
    wire alu_pick1 = rs_alu0_full ? 1'b1 : (rs_alu1_full ? 1'b0 : alu_rr);
 
    wire dest_full = no_exec ? 1'b0 :
                     is_alu_c ? (rs_alu0_full & rs_alu1_full) :
                     is_mul_c ? rs_mul_full :
                     is_div_c ? rs_div_full :
                     is_load  ? lq_full     :
                     is_store ? sq_full     : 1'b0;           // jumps / exceptions need no unit
 
    // a JALR needs its base register VALUE now (the target is computed here)
    wire jalr_wait = is_jalr & ~s1_rdy;
 
    wire dispatch_go = iq_valid & ~rob_full & ~dest_full & ~jalr_wait & ~flush_valid;
 
    assign iq_pop    = dispatch_go;
    assign rob_alloc = dispatch_go;
 
    assign rs_alu0_wr = dispatch_go & is_alu_c & ~no_exec & ~alu_pick1;
    assign rs_alu1_wr = dispatch_go & is_alu_c & ~no_exec &  alu_pick1;
    assign rs_mul_wr  = dispatch_go & is_mul_c & ~no_exec;
    assign rs_div_wr  = dispatch_go & is_div_c & ~no_exec;
    assign lq_wr      = dispatch_go & is_load;
    assign sq_wr      = dispatch_go & is_store;
 
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n)                       alu_rr <= 1'b0;
        else if (rs_alu0_wr | rs_alu1_wr)   alu_rr <= ~alu_pick1;   // next time start with the other one
    end
 
    // =====================================================================================
    // 4. RENAME AND ROB ENTRY
    // =====================================================================================
    assign rat_wr_en  = dispatch_go & has_rd;
    assign rat_wr_rd  = dec_rd;
    assign rat_wr_tag = rob_tail_tag;
 
    wire [31:0] pc_plus4 = iq_pc + 32'd4;
 
    assign alloc_type   = exc      ? T_NONE   :
                          is_store ? T_STORE  :
                          is_br    ? T_BRANCH :
                          has_rd   ? T_REG    : T_NONE;
    assign alloc_rd     = dec_rd;
    assign alloc_value  = (is_jal | is_jalr) ? pc_plus4 : 32'd0;          // the link value
    assign alloc_ready  = exc | is_jal | is_jalr | no_exec;               // nothing left to wait for
    // Branch prediction (static, decided in ID). The branch is still executed by an ALU and checked at commit:
    // a prediction of "taken" sends fetch to the branch target NOW (just like a JAL); if the branch then turns
    // out NOT taken, commit restarts fetch at pc+4. A prediction of "not taken" keeps fetching sequentially;
    // if the branch turns out taken, commit restarts fetch at the branch target.
    wire pred_taken = is_br & ((PRED_MODE == 1) | ((PRED_MODE == 2) & dec_imm[31]) | ((PRED_MODE == 3) & iq_pred));
    wire [31:0] br_target = iq_pc + dec_imm;
    assign alloc_pred   = pred_taken;
    assign alloc_target = pred_taken ? pc_plus4 : br_target;              // recovery pc (only branches use it)
    assign alloc_exc    = exc;
 
    // =====================================================================================
    // 5. DISPATCH BUNDLE (to the reservation stations / LSQ; only the enabled one latches it)
    // =====================================================================================
    assign disp_tag      = rob_tail_tag;
    assign disp_op       = dec_op;
    assign disp_src1_rdy = s1_rdy;
    assign disp_src1     = s1_val;
    assign disp_src2_rdy = s2_rdy;
    assign disp_src2     = s2_val;
    assign disp_imm      = dec_imm;
 
    // =====================================================================================
    // 6. JAL / JALR / predicted-taken branch: fetch is redirected here (the queue behind them is wrong-path)
    // =====================================================================================
    wire [31:0] jalr_sum = s1_val + dec_imm;
    //   (ifetch FAST has already redirected a JAL / predicted-taken branch when iq_pre = 1; a JALR is always done here)
    assign jump_valid = dispatch_go & (is_jalr | ((is_jal | pred_taken) & ~iq_pre));
    assign jump_pc    = is_jalr ? {jalr_sum[31:1], 1'b0} : br_target;             // JAL and predicted-taken branch: pc + imm
 
endmodule

