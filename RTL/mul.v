
// mul.v  -  4-stage pipelined multiplier: MUL, MULH, MULHSU, MULHU. One new operation per cycle.
//
//   issue_op[2:0] = funct3:   000 MUL (low 32 bits)      001 MULH   (signed x signed, high 32)
//                             010 MULHSU (signed x unsigned, high 32)   011 MULHU (unsigned x unsigned, high 32)
//
//   cycle t     RS issues (issue_valid && issue_ok)
//   stage 1     operands are extended to 33-bit SIGNED numbers (sign- or zero-extension, depending on op)
//   stage 2     four partial products of the two 17-bit halves of each operand (maps onto DSP48s)
//   stage 3     partial products added into the full 66-bit product
//   stage 4     low or high 32 bits selected -> OUTPUT REGISTER (out_valid, out_tag, out_data)
//   cycle t+4   result is visible; it stays there until the CDB arbiter pulses cdb_grant
//
// Back-pressure: the whole pipeline moves only when the output register is free or being emptied
// (adv). Otherwise every stage holds and issue_ok = 0, so the RS keeps the instruction.
// flush_valid empties every stage (everything in flight is wrong-path).
module mul (
    input  wire        clk,
    input  wire        reset_n,
    input  wire        flush_valid,
    input  wire        issue_valid,
    input  wire [3:0]  issue_tag,
    input  wire [2:0]  issue_op,
    input  wire [31:0] issue_src1,
    input  wire [31:0] issue_src2,
    input  wire        cdb_grant,
    output wire        issue_ok,
    output wire        out_valid,
    output wire [3:0]  out_tag,
    output wire [31:0] out_data
);
 
    // ---- control ---------------------------------------------------------------------------
    reg        v1, v2, v3, v4;           // stage valid bits (v4 = output register full)
    reg [3:0]  t1, t2, t3, t4;
    reg        hi1, hi2, hi3;
 
    wire adv = ~v4 | cdb_grant;          // the pipeline may move this cycle
    assign issue_ok = adv;
    wire take = issue_valid & adv;
 
    // ---- stage 1: extend operands to 33-bit signed ------------------------------------------
    wire a_signed = (issue_op[1:0] == 2'b01) | (issue_op[1:0] == 2'b10);   // MULH, MULHSU: src1 is signed
    wire b_signed = (issue_op[1:0] == 2'b01);                              // MULH: src2 is signed
    wire [32:0] a_ext = {a_signed & issue_src1[31], issue_src1};
    wire [32:0] b_ext = {b_signed & issue_src2[31], issue_src2};
 
    reg signed [32:0] a1, b1;
 
    // ---- stage 2: partial products ----------------------------------------------------------
    //   a = ah * 2^17 + al   with al = a[16:0] (0..2^17-1, held as an 18-bit positive number)
    //                              ah = a[32:17] (signed 16 bit)
    wire signed [17:0] al = {1'b0, a1[16:0]};
    wire signed [17:0] bl = {1'b0, b1[16:0]};
    wire signed [15:0] ah = a1[32:17];
    wire signed [15:0] bh = b1[32:17];
 
    reg signed [35:0] p_ll;
    reg signed [33:0] p_lh, p_hl;
    reg signed [31:0] p_hh;
 
    // ---- stage 3: sum -------------------------------------------------------------------------
    reg signed [65:0] prod;
 
    wire signed [65:0] s_ll = p_ll;
    wire signed [65:0] s_lh = p_lh;
    wire signed [65:0] s_hl = p_hl;
    wire signed [65:0] s_hh = p_hh;
    wire signed [65:0] sum  = s_ll + ((s_lh + s_hl) <<< 17) + (s_hh <<< 34);
 
    // ---- output register ---------------------------------------------------------------------
    reg [31:0] data4;
 
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; v4 <= 1'b0;
        end else if (flush_valid) begin
            v1 <= 1'b0; v2 <= 1'b0; v3 <= 1'b0; v4 <= 1'b0;
        end else if (adv) begin
            v1 <= take;
            v2 <= v1;
            v3 <= v2;
            v4 <= v3;
        end
        // else: output register full and not granted -> everything holds
    end
 
    // datapath registers need no reset; they only matter when the matching valid bit is set
    always @(posedge clk) begin
        if (adv) begin
            // stage 1
            t1  <= issue_tag;
            hi1 <= (issue_op[1:0] != 2'b00);
            a1  <= a_ext;
            b1  <= b_ext;
            // stage 2
            t2  <= t1;
            hi2 <= hi1;
            p_ll <= al * bl;
            p_lh <= al * bh;
            p_hl <= ah * bl;
            p_hh <= ah * bh;
            // stage 3
            t3  <= t2;
            hi3 <= hi2;
            prod <= sum;
            // stage 4
            t4    <= t3;
            data4 <= hi3 ? prod[63:32] : prod[31:0];
        end
    end
 
    assign out_valid = v4;
    assign out_tag   = t4;
    assign out_data  = data4;
 
endmodule

