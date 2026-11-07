
// decoder.v  -  combinational instruction decoder (instantiated inside id_stage)
//
// Implements RV32I (LUI, JAL, JALR, branches, loads, stores, ALU immediate and register
// operations) + RV32M. AUIPC, FENCE, ECALL/EBREAK and CSR instructions are NOT implemented:
// they are ILLEGAL. The lab's IF_ID.v already contains the immediate formats; reuse them.
//
// WHAT THE REST OF THE CORE EXPECTS FROM EACH OUTPUT
//   rs1, rs2, rd   the raw register fields, always (also when the instruction doesn't use them)
//   uses_rs1/2     the instruction really reads that register (0 for LUI, JAL: "no false dependency")
//   use_imm        operand 2 is the immediate instead of rs2 (ALU-immediate and LUI)
//   has_rd         the instruction writes a register AND rd != x0
//   imm            the immediate that belongs to the instruction's format (I, S, B, U or J)
//   fu_class       which unit executes it (constants FU_* are in the opcode.vh that comes with this file)
//   op             5-bit operation code that travels with the instruction into the reservation station
//                    ALU group  : {is_branch, alt, funct3}   (alt = "the other one": SUB, SRA)
//                    MUL / DIV  : {2'b00, funct3}
//                    LOAD/STORE : {2'b00, funct3}             (width and sign)
//                  (LUI is executed as ADD: op = 0. JAL/JALR never reach a unit: op is a don't care)
//   is_branch/jal/jalr   class flags for id_stage
//   illegal        not an instruction of the set above
//
// AN ILLEGAL INSTRUCTION MUST BE HARMLESS: id_stage still gives it a ROB entry (marked as an
// exception) but it must not rename a register, redirect fetch or enter a reservation station.
// So when illegal = 1: has_rd, uses_rs1, uses_rs2, use_imm, is_branch, is_jal, is_jalr are all 0
// and fu_class = FU_JUMP (the class that never enters an RS). imm and op are don't cares.
module decoder (
    input  wire [31:0] instr,
    output wire [4:0]  rs1,
    output wire [4:0]  rs2,
    output wire [4:0]  rd,
    output wire        uses_rs1,
    output wire        uses_rs2,
    output wire        use_imm,
    output wire        has_rd,
    output wire [31:0] imm,
    output wire [2:0]  fu_class,
    output wire [4:0]  op,
    output wire        is_branch,
    output wire        is_jal,
    output wire        is_jalr,
    output wire        illegal
);
 
    `include "opcode.vh"
 
    // ---- fields (written for you) ----
    wire [6:0] opc = instr[`OPCODE];
    wire [2:0] f3  = instr[`FUNC3];
    wire [6:0] f7  = instr[31:25];
 
    assign rs1 = instr[`RS1];
    assign rs2 = instr[`RS2];
    assign rd  = instr[`RD];
 
    // ---- the five immediate formats ----
    wire [31:0] imm_i = {{20{instr[31]}}, instr[31:20]};
    wire [31:0] imm_u = {instr[31:12], 12'd0};
    // ------------------------------------------------------------------------------------
    // TODO 1 (medium): imm_s, imm_b, imm_j. Same bit assembly as in IF_ID.v. Every one must
    //                  come out exactly 32 bits wide; instr[31] is the sign bit of all of them;
    //                  B and J immediates have bit 0 = 0 (they are multiples of 2). 
    // based on the opcode it select correct multiplexer
    // ------------------------------------------------------------------------------------
    wire [31:0] imm_s = {{20{instr[31]}}, instr[31:25], instr[11:7]};
    wire [31:0] imm_b = {{20{instr[31]}}, instr[7], instr[30:25], instr[11:8], 1'b0};
    wire [31:0] imm_j = {{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0};
 
    reg [31:0] imm_r;
    always @(*) begin
        case (opc)
            LUI:     imm_r = imm_u;
            JAL:     imm_r = imm_j;
            BRANCH:  imm_r = imm_b;
            STORE:   imm_r = imm_s;
            // --------------------------------------------------------------------------
            // TODO 2 (easy): which format belongs to JAL, BRANCH, STORE?
            //                (JALR, LOAD and ALU-immediate all use the I format: default)
            // --------------------------------------------------------------------------
            default: imm_r = imm_i;
        endcase
    end
    assign imm = imm_r;
 
    // ---- two helper bits ----
    // ------------------------------------------------------------------------------------
    // TODO 3 (hard): is_m  - this is an RV32M instruction (MUL, MULH, ..., REMU).
    //   funct7 == 0000001 AND the opcode that is allowed to carry it (see the comment above
    //   the MUL..REMU constants in opcode.vh). In an ALU-immediate instruction those bits are
    //   part of the immediate:  addi x1,x1,0x20  has instr[31:25] = 0000001 and is NOT a
    //   multiply.
    //
    // TODO 4 (hard): alt  - the "other" version of an ALU operation: SUB and SRA/SRAI.
    //   It is instr[30], but ONLY where that bit really is the sub-type:
    //     * register operations with funct3 = ADD (SUB) or SR (SRA)
    //     * immediate operations with funct3 = SR (SRAI)
    //   NOT for ADDI (instr[30] is then an immediate bit: addi x1,x1,0x400), and NOT for any
    //   other funct3. Constants ADD and SR are in opcode.vh. multiply detection and sub and sra dectection
    // ------------------------------------------------------------------------------------
    wire is_m = (opc == ARITHR) && (f7 == 7'b0000001);
    wire alt  = instr[30] && ( ((opc == ARITHR) && (f3 == ADD || f3 == SR)) || ((opc == ARITHI) && (f3 == SR)) );
 
    // ---- ILLEGAL ----whether an instruction belongs to the supported instruction set
    reg bad;
    always @(*) begin
        case (opc)
            LUI, JAL: bad = 1'b0;
            JALR:     bad = (f3 != 3'b000);
            BRANCH:   bad = (f3 == 3'b010) || (f3 == 3'b011);
            // --------------------------------------------------------------------------
            // TODO 5 (hard): the remaining opcodes. When is each of them illegal?
            //   LOAD   : only LB LH LW LBU LHU exist (constants in opcode.vh)
            //   STORE  : only SB SH SW exist
            //   ARITHI : SLLI needs instr[31:25] = 0000000. SR (SRLI/SRAI) needs 0000000 or
            //            0100000. For every OTHER funct3 the upper bits belong to the
            //            immediate, so such an instruction is always legal.
            //   ARITHR : instr[31:25] must be 0000000, or 0100000 (only with funct3 ADD or SR:
            //            SUB, SRA), or 0000001 (RV32M, any funct3). Anything else is illegal.
            // --------------------------------------------------------------------------
            LOAD:     bad = !(f3 == LB || f3 == LH || f3 == LW || f3 == LBU || f3 == LHU);
            STORE:    bad = !(f3 == SB || f3 == SH || f3 == SW);
            ARITHI:   bad = (f3 == SLL) ? (f7 != 7'b0000000) : (f3 == SR) ? (f7 != 7'b0000000 && f7 != 7'b0100000) : 1'b0;
            ARITHR:   bad = !( f7 == 7'b0000000 || (f7 == 7'b0100000 && (f3 == ADD || f3 == SR)) || f7 == 7'b0000001 );
            default:  bad = 1'b1;            // AUIPC, FENCE, SYSTEM, all-zeros, ... (unused opcodes)
        endcase
    end
    assign illegal = bad;
 
    // ---- FUNCTIONAL-UNIT CLASS ----which execution unit should receive the instruction 
    //the most significant func3 determines the group
    reg [2:0] fu_r;
    always @(*) begin
        case (opc)
            LUI:        fu_r = FU_ALU;
            JAL, JALR:  fu_r = FU_JUMP;
            BRANCH:     fu_r = FU_BRANCH;
            LOAD:       fu_r = FU_LOAD;
            STORE:      fu_r = FU_STORE;
            ARITHI:     fu_r = FU_ALU;
            ARITHR:     fu_r = is_m ? (f3[2] ? FU_DIV : FU_MUL) : FU_ALU;
            // --------------------------------------------------------------------------
            // TODO 6 (medium): LOAD, STORE, ARITHI. And ARITHR: an ALU operation, or - when
            //   is_m - MUL (funct3 0..3: MUL MULH MULHSU MULHU) or DIV (funct3 4..7: DIV
            //   DIVU REM REMU). One funct3 bit tells MUL from DIV.
            // --------------------------------------------------------------------------
            default:    fu_r = FU_JUMP;
        endcase
    end
    // ------------------------------------------------------------------------------------
    // TODO 7 (medium): fu_class = fu_r, except for an illegal instruction. Think: LOAD with
    //   funct3 = 3 is illegal but its opcode says LOAD. Which class may it have?
    // ------------------------------------------------------------------------------------
    assign fu_class = bad ? FU_JUMP : fu_r;
 
    // ---- OPERATION CODE ----creates a 5 bit operation code tells the excetution unit which operation to perform
    reg [4:0] op_r;
    always @(*) begin
        case (opc)
            BRANCH:  op_r = {2'b10, f3};     // {is_branch = 1, alt = 0, funct3}
            ARITHI:  op_r = {1'b0, alt, f3};
            ARITHR:  op_r = is_m ? {2'b00, f3} : {1'b0, alt, f3};
            LOAD, STORE: op_r = {2'b00, f3};
            // --------------------------------------------------------------------------
            // TODO 8 (hard): ARITHI -> {0, alt, funct3}.  ARITHR -> RV32M: {2'b00, funct3},
            //   otherwise {0, alt, funct3}.  LOAD and STORE -> {2'b00, funct3}.
            //   (LUI and the jumps fall into the default: op = 0)
            // --------------------------------------------------------------------------
            default: op_r = 5'd0;
        endcase
    end
    assign op = op_r;
 
    // ---- FLAGS ----
    // ------------------------------------------------------------------------------------
    // TODO 9 (hard): is_branch, is_jal, is_jalr, uses_rs1, uses_rs2, use_imm, has_rd.
    //   Every one of them is 0 when the instruction is illegal.
    //   uses_rs1 : every legal instruction except LUI and JAL
    //   uses_rs2 : register ALU/M operations, branches, stores
    //   use_imm  : ALU-immediate operations and LUI
    //   has_rd   : LUI, JAL, JALR, LOAD, ALU-immediate, ALU-register/M, and rd is not x0
    // ------------------------------------------------------------------------------------
    assign is_branch = !bad && (opc == BRANCH);
    assign is_jal    = !bad && (opc == JAL);
    assign is_jalr   = !bad && (opc == JALR);
    assign uses_rs1  = !bad && (opc != LUI) && (opc != JAL);
    assign uses_rs2  = !bad && (opc == ARITHR || opc == BRANCH || opc == STORE);
    assign use_imm   = !bad && (opc == ARITHI || opc == LUI);
    assign has_rd    = !bad && (rd != 5'd0) && (opc == LUI || opc == JAL || opc == JALR || opc == LOAD || opc == ARITHI || opc == ARITHR);
 
endmodule
 

