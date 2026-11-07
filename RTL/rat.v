
// rat.v
//
// Register alias table (rename table).
//   32 entries, one per architectural register:  { busy, tag[3:0] }
//     busy = 1 : the newest value of that register is still being computed
//                by the in-flight instruction whose ROB index is `tag`
//     busy = 0 : the register file holds the newest value
//   x0 is never busy.
//
// Written at dispatch (rename), cleared at commit, cleared completely on flush.
// Reset is active-low and asynchronous (same style as the lab files).
// Priority when several things hit one register in the same cycle:
//        reset  >  flush  >  rename  >  clear

module rat (
    input  wire        clk,
    input  wire        reset_n,         // active-low, asynchronous reset
    input  wire        flush_valid,     // taken branch at commit: forget all renames (synchronous)
 
    // lookup (from ID) - combinational
    input  wire [4:0]  rs1_idx,
    input  wire [4:0]  rs2_idx,
    output wire        rs1_busy,
    output wire [3:0]  rs1_tag,
    output wire        rs2_busy,
    output wire [3:0]  rs2_tag,
 
    // rename (from ID) - at dispatch of an instruction that writes rd != x0
    input  wire        rat_wr_en,
    input  wire [4:0]  rat_wr_rd,
    input  wire [3:0]  rat_wr_tag,      // = rob_tail_tag of the new instruction
 
    // clear (from commit) - the instruction with this tag just retired
    input  wire        rat_clr_en,
    input  wire [4:0]  rat_clr_rd,
    input  wire [3:0]  rat_clr_tag
);
 
    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------
    reg [31:0] busy;            // busy[i]  : register i has an in-flight producer
    reg [3:0]  tag_q [0:31];    // tag_q[i] : ROB index of that producer
 
    // ------------------------------------------------------------------
    // Lookup (combinational, reads the registered state)
    // x0 always reads "not busy".
    // ------------------------------------------------------------------
    
    assign rs1_busy = (rs1_idx != 5'd0) & busy[rs1_idx];
    assign rs1_tag  = tag_q[rs1_idx];
 
    assign rs2_busy = (rs2_idx != 5'd0) & busy[rs2_idx];
    assign rs2_tag  = tag_q[rs2_idx];
 
    // ------------------------------------------------------------------
    // Update
    // ------------------------------------------------------------------
    
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            // reset: nothing is renamed
            busy <= 32'b0;
        end else if (flush_valid) begin
            // flush: the register file is the truth again
            busy <= 32'b0;
        end else begin
            // 1) clear: only if this register is still waiting for THIS tag.
            //    A newer instruction may have renamed the register since, in
            //    which case the stored tag differs and the entry must stay busy.
            if (rat_clr_en && (rat_clr_rd != 5'd0) &&
                busy[rat_clr_rd] && (tag_q[rat_clr_rd] == rat_clr_tag))
                busy[rat_clr_rd] <= 1'b0;
 
            // 2) rename: written after the clear in the same block, so if both
            //    hit the same register in one cycle the rename wins.
            if (rat_wr_en && (rat_wr_rd != 5'd0)) begin
                busy[rat_wr_rd]  <= 1'b1;
                tag_q[rat_wr_rd] <= rat_wr_tag;
            end
        end
    end
 
endmodule

