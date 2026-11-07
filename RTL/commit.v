  // commit.v  -  retire logic at the ROB head (purely combinational)
//
// Each cycle the ROB shows its oldest instruction on head_*. If head_valid is 1 the
// instruction retires NOW, and exactly one of these happens, by head_type:
//   REG    : write head_value into register head_rd, and release the RAT mapping
//   STORE  : tell the LSQ to write its oldest store to dmem (st_commit)
//   BRANCH : if the outcome differs from the prediction (head_taken != head_pred), flush the whole core and
//            restart fetch at head_target (the pc of the path that was NOT predicted)
//   NONE   : nothing architectural
// If head_exc is set, nothing architectural happens; the core just halts (v1).
//
// This module owns NO state. Registers and memory are changed by regfile.v / lsq.v,
// commit only gives the orders.


module commit (
    // from rob (head of the buffer)
    input  wire        head_valid,       // head exists AND is ready to retire
    input  wire [3:0]  head_tag,
    input  wire [1:0]  head_type,
    input  wire [4:0]  head_rd,
    input  wire [31:0] head_value,
    input  wire [31:0] head_target,
    input  wire        head_pred,        // what ID predicted for this branch
    input  wire        head_taken,       // what the branch really did
    input  wire        head_exc,
    output wire        rob_pop,          // to rob: retire the head
 
    // to regfile
    output wire        rf_we,
    output wire [4:0]  rf_waddr,
    output wire [31:0] rf_wdata,
 
    // to rat: release the mapping if it still points at this entry
    output wire        rat_clr_en,
    output wire [4:0]  rat_clr_rd,
    output wire [3:0]  rat_clr_tag,
 
    // to lsq
    output wire        st_commit,
 
    // to everyone: mispredicted branch
    output wire        flush_valid,
    output wire [31:0] flush_pc,
 
    // to core
    output wire        core_halt,
    output wire        dbg_commit_valid
);
 
    // ROB entry types (same encoding rob/id_stage use). Move to opcode.vh later.
    localparam [1:0] ROBT_REG    = 2'd0,
                     ROBT_STORE  = 2'd1,
                     ROBT_BRANCH = 2'd2,
                     ROBT_NONE   = 2'd3;
 
    // ---- decode of the head (written for you) ----
    wire is_reg    = (head_type == ROBT_REG);
    wire is_store  = (head_type == ROBT_STORE);
    wire is_branch = (head_type == ROBT_BRANCH);
 
    // An instruction that retires normally: there is a ready head and it did not fault.
    // Every architectural action below must use `ok`, NOT head_valid, so a faulting
    // instruction never changes registers, memory or the PC.
    wire ok = head_valid & ~head_exc;
 
    // ---- written for you ----
    // The head leaves the ROB every cycle it is valid (even a faulting one, it is
    // harmless: the core halts).
    assign rob_pop = head_valid;
 
    // Mispredicted branch -> flush. Note `ok`, and note it is the ONLY place the PC is redirected from commit.
    // A correctly predicted branch (taken or not) retires like a NONE.
    assign flush_valid = ok & is_branch & (head_taken != head_pred);
 
    // ------------------------------------------------------------------
    // TODO 1 (easy): flush_pc
    //   The address fetch restarts from. Which head_* field holds it?
    //   Only meaningful while flush_valid=1, but driving it always is fine.
    // ------------------------------------------------------------------
    assign flush_pc = head_target;
 
    // ------------------------------------------------------------------
    // TODO 2 (easy): register write  rf_we, rf_waddr, rf_wdata
    //   rf_we  : only for a normally retiring REG-type head.
    //   addr/data come straight from head_rd / head_value.
    //   Do NOT special-case rd = x0: regfile.v ignores writes to x0.
    // ------------------------------------------------------------------
    assign rf_we    = ok & is_reg;
    assign rf_waddr = head_rd;
    assign rf_wdata = head_value;
 
    // ------------------------------------------------------------------
    // TODO 3 (easy): RAT release  rat_clr_en, rat_clr_rd, rat_clr_tag
    //   Same condition as rf_we. The RAT itself checks that its stored tag equals
    //   rat_clr_tag, so a younger rename of the same register is not lost. What must
    //   you send as the tag so that check works?
    // ------------------------------------------------------------------
  
    assign rat_clr_en  = ok & is_reg;
    assign rat_clr_rd  = head_rd;
    assign rat_clr_tag = head_tag;
 
    // ------------------------------------------------------------------
    // TODO 4 (easy): st_commit
    //   Pulse for a normally retiring STORE-type head. The LSQ then writes its oldest
    //   store to dmem. (Why must a faulting store NOT trigger this?)
    // ------------------------------------------------------------------
    assign st_commit = ok & is_store;
 
    // ------------------------------------------------------------------
    // TODO 5 (easy): core_halt, dbg_commit_valid
    //   core_halt        : a faulting head has reached the head and is ready.
    //   dbg_commit_valid : trace strobe, one per instruction that retires normally.
    // ------------------------------------------------------------------
    assign core_halt        = head_valid & head_exc;
    assign dbg_commit_valid = ok;
 
endmodule
