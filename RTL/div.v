
// div.v  -  iterative (non-pipelined) divider: DIV, DIVU, REM, REMU
//
//   issue_op[2:0] = funct3:  100 DIV   101 DIVU   110 REM   111 REMU     (bit 2 is always 1 here, only [1:0] is used)
//
// Method: unsigned restoring division on the absolute values, K quotient bits per clock cycle,
// then the sign of the quotient / remainder is fixed up.
//   latency  = 32/K + 1 cycles from the cycle the RS issues until out_valid
//              (1 cycle to load the operands, 32/K iteration cycles, the last of which writes the output register)
//   K = 1 -> 33 cycles, K = 2 -> 17, K = 4 -> 9, K = 8 -> 5.   K must divide 32.  Larger K = shorter latency
//   but a longer combinational path; pick it from the Fmax report.
// Performs K restoring division iterations in parallel within one clock cycle.
// Each iteration shifts in one dividend bit, compares the partial remainder
// with the divisor, and conditionally subtracts it to generate a quotient bit.
//
// RISC-V corner cases (no traps):
//   x / 0  : DIV, DIVU -> all ones (-1)         x % 0 : REM, REMU -> x
//   INT_MIN / -1 : DIV -> INT_MIN (overflow)    INT_MIN % -1 : REM -> 0
//   REM takes the sign of the dividend, DIV truncates toward zero.
//
// Handshake as in the other units: result waits in the output register until cdb_grant.
// A new operation is accepted only while idle and the output register is free (or being emptied).
module div #(
    parameter K = 4
) (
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
 
    localparam STEPS = 32 / K;                         // iteration cycles
 
    reg        busy;                                   // iterating
    reg        out_v;                                  // result waiting for the bus
    reg [31:0] out_d;
    reg [3:0]  out_t;
 
    // working registers
    reg [3:0]  tag_w;
    reg        want_rem;                               // 1 = REM/REMU, 0 = DIV/DIVU
    reg        neg_q, neg_r;                           // sign fix-ups
    reg        dz;                                     // divisor was zero
    reg [31:0] dvs;                                    // divisor (absolute value)
    // The partial remainder uses 33 bits to preserve the extra carry bit
    // generated during the left shift before comparison and subtraction.
    reg [32:0] rem_r;
    reg [31:0] num;                                    // dividend bits still to shift out; collects quotient bits
    reg [7:0]  cnt;                                    // iteration cycles left
 
    assign issue_ok = ~busy & (~out_v | cdb_grant);
    wire   take     = issue_valid & issue_ok;
 
    // ---- decode of the accepted operation ----
    wire is_signed = ~issue_op[0];                     // DIV(100) REM(110) are signed, DIVU(101) REMU(111) unsigned
    wire a_neg     = is_signed & issue_src1[31];
    wire b_neg     = is_signed & issue_src2[31];
    wire [31:0] a_abs = a_neg ? (~issue_src1 + 32'd1) : issue_src1;
    wire [31:0] b_abs = b_neg ? (~issue_src2 + 32'd1) : issue_src2;
 
    // ---- K restoring steps in one clock cycle ----
    reg [32:0] r_n;
    reg [31:0] n_n;
    reg [32:0] t;
    integer i;
    always @(*) begin
        r_n = rem_r;
        n_n = num;
        for (i = 0; i < K; i = i + 1) begin
            t = {r_n[31:0], n_n[31]};                  // shift the next dividend bit into the remainder
            n_n = {n_n[30:0], 1'b0};
            if (t >= {1'b0, dvs}) begin
                r_n = t - {1'b0, dvs};
                n_n[0] = 1'b1;                         // quotient bit = 1
            end else begin
                r_n = t;
            end
        end
    end
 
    // ---- final result (computed from the values after the LAST iteration) ----
    wire [31:0] q_abs = n_n;
    wire [31:0] r_abs = r_n[31:0];
    wire [31:0] q_fix = dz ? 32'hFFFFFFFF : (neg_q ? (~q_abs + 32'd1) : q_abs);
    wire [31:0] r_fix = neg_r ? (~r_abs + 32'd1) : r_abs;       // x % 0: r_abs = |x| and neg_r = sign(x) -> x
    wire [31:0] result = want_rem ? r_fix : q_fix;
 
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            busy <= 1'b0;
            out_v <= 1'b0;
        end else if (flush_valid) begin
            busy <= 1'b0;
            out_v <= 1'b0;
        end else begin
            if (cdb_grant) out_v <= 1'b0;              // result consumed (may be overwritten below)
            if (take) begin
                busy <= 1'b1;
            end else if (busy && cnt == 8'd1) begin
                busy <= 1'b0;
                out_v <= 1'b1;
            end
        end
    end
 
    always @(posedge clk) begin
        if (take) begin
            tag_w    <= issue_tag;
            want_rem <= issue_op[1];
            neg_q    <= (a_neg ^ b_neg);
            neg_r    <= a_neg;
            dz       <= (issue_src2 == 32'd0);
            dvs      <= b_abs;
            rem_r    <= 33'd0;
            num      <= a_abs;
            cnt      <= STEPS[7:0];
        end else if (busy) begin
            rem_r <= r_n;
            num   <= n_n;
            cnt   <= cnt - 8'd1;
            if (cnt == 8'd1) begin
                out_d <= result;
                out_t <= tag_w;
            end
        end
    end
 
    assign out_valid = out_v;
    assign out_tag   = out_t;
    assign out_data  = out_d;
 
endmodule
