//  OPCODE and parameter definitions

`define OPCODE      6:0
`define FUNC3       14:12
`define FUNCT7      31:25
`define SUBTYPE     30
`define RD          11:7
`define RS1         19:15
`define RS2         24:20


localparam  [31: 0] NOP        = 32'h0000_0013;     // addi x0, x0, 0

// OPCODE, INST[6:0]
localparam  [ 6: 0] LUI     = 7'b0110111,        // U-type
                    JAL     = 7'b1101111,        // J-type
                    JALR    = 7'b1100111,        // I-type
                    BRANCH  = 7'b1100011,        // B-type
                    LOAD    = 7'b0000011,        // I-type
                    STORE   = 7'b0100011,        // S-type
                    ARITHI  = 7'b0010011,        // I-type
                    ARITHR  = 7'b0110011;        // R-type



// FUNC3, INST[14:12], INST[6:0] = 7'b1100011
localparam  [ 2: 0] BEQ     = 3'b000,
                    BNE     = 3'b001,
                    BLT     = 3'b100,
                    BGE     = 3'b101,
                    BLTU    = 3'b110,
                    BGEU    = 3'b111;

// FUNC3, INST[14:12], INST[6:0] = 7'b0000011
localparam  [ 2: 0] LB      = 3'b000,
                    LH      = 3'b001,
                    LW      = 3'b010,
                    LBU     = 3'b100,
                    LHU     = 3'b101;

// FUNC3, INST[14:12], INST[6:0] = 7'b0100011
localparam  [ 2: 0] SB      = 3'b000,
                    SH      = 3'b001,
                    SW      = 3'b010;

// FUNC3, INST[14:12], INST[6:0] = 7'b0110011, 7'b0010011
localparam  [ 2: 0] ADD     = 3'b000,    // inst[30] == 0: ADD, inst[30] == 1: SUB
                    SLL     = 3'b001,
                    SLT     = 3'b010,
                    SLTU    = 3'b011,
                    XOR     = 3'b100,
                    SR      = 3'b101,    // inst[30] == 0: SRL, inst[30] == 1: SRA
                    OR      = 3'b110,
                    AND     = 3'b111;

// RV32M: FUNC3, INST[14:12]
// Valid ONLY when INST[6:0] = ARITHR (7'b0110011) and INST[31:25] = 7'b0000001.
// These values overlap the ADD..AND group above, so decode with a separate case
// (never in the same case as ADD..AND), and gate with opcode == ARITHR
// (in ARITHI, inst[25] is an immediate bit).
localparam  [ 2: 0] MUL     = 3'b000,
                    MULH    = 3'b001,
                    MULHSU  = 3'b010,
                    MULHU   = 3'b011,
                    DIV     = 3'b100,
                    DIVU    = 3'b101,
                    REM     = 3'b110,
                    REMU    = 3'b111;


// ---------------------------------------------------------------------------------
// FUNCTIONAL-UNIT CLASS, decoder output fu_class (decoder -> id_stage chooses the RS from it)
// ---------------------------------------------------------------------------------
localparam  [ 2: 0] FU_ALU    = 3'd0,
                    FU_MUL    = 3'd1,
                    FU_DIV    = 3'd2,
                    FU_LOAD   = 3'd3,
                    FU_STORE  = 3'd4,
                    FU_BRANCH = 3'd5,    // executes on an ALU, own class only so the ROB type is known at dispatch
                    FU_JUMP   = 3'd6;    // JAL/JALR and ILLEGAL instructions: handled in ID, never enter an RS
