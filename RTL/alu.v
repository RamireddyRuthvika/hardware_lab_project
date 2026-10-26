// alu.v  -  integer ALU + branch comparator (instantiated twice: alu0, alu1)
//
// The operation is computed in the SAME cycle the reservation station issues it, and the
// answer is captured in an output register {valid, tag, data, taken}. That register waits
// there until the CDB arbiter grants this unit (cdb_grant). While it is full and not
// granted, the unit refuses new work (issue_ok = 0) so the RS keeps the instruction.
//
//   ordinary op : out_data = result,        out_taken = 0
//   branch op   : out_data = 0 (unused),    out_taken = condition true/false
//
// Reset is active-low and asynchronous. flush_valid (taken branch at commit) drops the
// pending result: every instruction in the core is being thrown away.
module alu (
    input  wire        clk,
    input  wire        reset_n,
    input  wire        flush_valid,
 
    // from rs
    input  wire        issue_valid,
    input  wire [3:0]  issue_tag,        // ROB tag of the instruction
    input  wire [4:0]  issue_op,         // {is_branch, alt, funct3}, see below
    input  wire [31:0] issue_src1,
    input  wire [31:0] issue_src2,       // register value OR immediate, already muxed by ID
 
    // from cdb
    input  wire        cdb_grant,        // this unit won arbitration: output reg is consumed
 
    // to rs
    output wire        issue_ok,         // can take a new instruction this cycle
 
    // to cdb
    output wire        out_valid,        // result waiting for the bus
    output wire [3:0]  out_tag,
    output wire [31:0] out_data,
    output wire        out_taken
);
 
    `include "opcode.vh"      // funct3 names: ADD SLL SLT SLTU XOR SR OR AND, BEQ BNE BLT BGE BLTU BGEU
 
    // issue_op = { is_branch , alt , funct3 }
    //   funct3    : the RISC-V funct3 field, so the names from opcode.vh apply directly
    //   alt       : inst[30] where it matters: 1 = SUB (when funct3 = ADD), 1 = SRA (when funct3 = SR)
    //               id_stage sets it to 0 for everything else (e.g. ADDI)
    //   is_branch : 1 = branch compare (funct3 is then BEQ/BNE/BLT/BGE/BLTU/BGEU)
    // LUI needs no code of its own: id_stage sends  ADD  with src1 = 0 and src2 = imm_U.
 
    // ---- operand helpers (written for you) ----
    wire [31:0]        a   = issue_src1;
    wire [31:0]        b   = issue_src2;
    wire [4:0]         sh  = b[4:0];           // RISC-V shifts use only the low 5 bits
    wire signed [31:0] a_s = a;                // signed views, for SLT / SRA / BLT / BGE
    wire signed [31:0] b_s = b;
    wire        [31:0] sra_res = a_s >>> sh;   // arithmetic shift, kept in its own wire on purpose
    wire               is_branch = issue_op[4];
    wire               alt       = issue_op[3];
    wire [2:0]         f3        = issue_op[2:0];
 
    // ------------------------------------------------------------------
    // TODO 1 (easy): finish the case for alu_res
    //   ADD, SLL and SLT are written as examples. Add the labels
    //   SLTU, XOR, SR, OR, AND  (same style, one line each).
    //   ADD is SUB when alt = 1 (done); SR is SRA when alt = 1, otherwise SRL.
    //   Traps: SLTU compares the unsigned a and b (SLT uses the signed views), and the
    //   1-bit compare result is widened to 32 bits.
    //   NASTY TRAP: never write  alt ? (a_s >>> sh) : (a >> sh)  in one expression. If
    //   any operand of a ?: is unsigned the WHOLE expression is unsigned and >>> silently
    //   becomes a logical shift. Use the ready-made sra_res wire for the arithmetic
    //   shift and pick between finished results.
    // ------------------------------------------------------------------
    reg [31:0] alu_res;
    always @(*) begin
        case (f3)
            ADD:  alu_res = alt ? (a - b) : (a + b);
            SLL:  alu_res = a << sh;
            SLT:  alu_res = {31'd0, (a_s < b_s)};
            SLTU: alu_res = {31'd0, (a < b)};
            XOR:  alu_res = a ^ b;
            SR:   alu_res = alt ? sra_res : (a >> sh);
            OR:   alu_res = a | b;
            AND:  alu_res = a & b;
            default: alu_res = 32'd0;
        endcase
    end
 
    // ------------------------------------------------------------------
    // TODO 2 (easy): finish the case for br_taken
    //   BEQ, BNE and BLT are written as examples. Add BGE, BLTU, BGEU.
    //   BGE is signed (a_s, b_s); BLTU and BGEU are unsigned (a, b).
    // ------------------------------------------------------------------
    reg br_taken;
    always @(*) begin
        case (f3)
            BEQ:  br_taken = (a == b);
            BNE:  br_taken = (a != b);
            BLT:  br_taken = (a_s < b_s);
            BGE:  br_taken = (a_s >= b_s);
            BLTU: br_taken = (a < b);
            BGEU: br_taken = (a >= b);
            default: br_taken = 1'b0;
        endcase
    end
 
    // ---- output register + back-pressure (written for you) ----
    reg        v_q, taken_q;
    reg [3:0]  tag_q;
    reg [31:0] data_q;
 
    // Free to accept new work when the register is empty, or is being emptied right now.
    assign issue_ok = ~v_q | cdb_grant;
 
    // An instruction is only really accepted when it is offered AND we can take it.
    wire take = issue_valid & issue_ok;
 
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            v_q <= 1'b0;
        else if (flush_valid)
            v_q <= 1'b0;                          // discard the pending result
        else if (take) begin
            v_q     <= 1'b1;                      // new result replaces/fills the register
            tag_q   <= issue_tag;
            data_q  <= is_branch ? 32'd0 : alu_res;
            taken_q <= is_branch & br_taken;
        end
        else if (cdb_grant)
            v_q <= 1'b0;                          // result went onto the bus, nothing new
        // else: not granted, nothing new -> HOLD everything
    end
 
    assign out_valid = v_q;
    assign out_tag   = tag_q;
    assign out_data  = data_q;
    assign out_taken = taken_q;
 
endmodule
