// rs.v  -  reservation station, N entries (parameter): ALU0 / ALU1 use N = 3, MUL / DIV use N = 2
//
// An instruction waits here until BOTH operands are real values, then it is issued to its
// functional unit and its entry is freed at once (the result goes through the FU's output
// register and the CDB, not through this module).
//
// An operand is either a VALUE (src_rdy = 1) or the ROB TAG of the instruction that will
// produce it (src_rdy = 0, tag in bits [3:0]). Every cycle the CDB broadcast {tag, data} is
// compared against each waiting tag; on a match the entry captures the data (WAKEUP).
//
// Design choice (so "oldest first" is trivial): the entries form a COLLAPSING QUEUE.
//   * valid entries occupy slots 0 .. cnt-1, slot 0 is the OLDEST
//   * a new instruction is written at the first free slot
//   * when slot `sel` issues, every slot above it moves down by one, so the order is kept
//   * "oldest ready" is then simply: the LOWEST slot whose two operands are both ready
//
// An entry issues only from operands already held in its registers (it does not use a
// CDB value arriving in the same cycle), which keeps the path CDB -> RS -> ALU short.
//
// FAST WAKE-UP (parameter EARLY = 1, used by the two ALU stations): back-to-back dependent ALU operations.
//   Without it a dependent instruction issues 2 cycles after its producer (producer issues, its result goes
//   onto the CDB one cycle later, the consumer captures it and issues the cycle after that).
//   With it, the moment an ALU operation ISSUES (cycle t) its tag is announced (e0_* / e1_* = early tags of
//   ALU0 / ALU1). A waiting operand with that tag is marked "bypass next cycle" (b1_q / b2_q, with s1_q / s2_q
//   = which ALU). In cycle t+1 the producer's result sits in its ALU output register, and the consumer may
//   issue at once, taking that operand from byp0_data / byp1_data (= the ALU output registers) instead of
//   from its own register. The window is ONE cycle: if the consumer does not issue in t+1 (its ALU is busy,
//   an older entry went first) the flag is dropped and the operand waits for the normal CDB broadcast, which
//   is still sent as before. With EARLY = 0 the module is the original one.
//
// Reset is active-low and asynchronous. flush_valid empties the station.
module rs #(parameter N = 3, parameter EARLY = 0) (
    input  wire        clk,
    input  wire        reset_n,
    input  wire        flush_valid,
 
    // dispatch (from id_stage); only used when rs_wr is 1
    input  wire        rs_wr,
    input  wire [3:0]  disp_tag,
    input  wire [4:0]  disp_op,
    input  wire        disp_src1_rdy,
    input  wire [31:0] disp_src1,          // value if rdy, else tag in [3:0]
    input  wire        disp_src2_rdy,
    input  wire [31:0] disp_src2,
 
    // wakeup (from cdb)
    input  wire        cdb_valid,
    input  wire [3:0]  cdb_tag,
    input  wire [31:0] cdb_data,
 
    // early wake-up (only used when EARLY = 1): the ALU operations that issue THIS cycle, and the ALU output registers
    input  wire        e0_valid,           // ALU0 issues a register-writing operation this cycle ...
    input  wire [3:0]  e0_tag,             // ... with this ROB tag
    input  wire        e1_valid,
    input  wire [3:0]  e1_tag,
    input  wire        e2_valid,           // the load unit writes a result into its output register this cycle ...
    input  wire [3:0]  e2_tag,             // ... for this tag
    input  wire [31:0] byp0_data,          // ALU0 output register data (valid in the cycle after e0_valid)
    input  wire [31:0] byp1_data,
    input  wire [31:0] byp2_data,          // load output register data (valid in the cycle after e2_valid)
 
    // issue (to the functional unit)
    input  wire        fu_ready,           // the unit can accept an instruction this cycle
    output wire        rs_full,
    output wire        issue_valid,
    output wire [3:0]  issue_tag,
    output wire [4:0]  issue_op,
    output wire [31:0] issue_src1,
    output wire [31:0] issue_src2
);
 
    // ---- storage and basic flags (written for you) ----
    reg [3:0]  t_q  [0:N-1];               // ROB tag of the instruction
    reg [4:0]  op_q [0:N-1];
    reg        r1_q [0:N-1];               // operand 1 is a value
    reg [31:0] v1_q [0:N-1];               //   value, or the tag we wait for in [3:0]
    reg        r2_q [0:N-1];
    reg [31:0] v2_q [0:N-1];
    reg [3:0]  cnt;                        // number of valid entries, 0 .. N
    reg        b1_q [0:N-1];               // operand 1: producer issued last cycle, take the value from its ALU output register
    reg [1:0]  s1_q [0:N-1];               //   ... of ALU0 (0), ALU1 (1) or the load unit (2)
    reg        b2_q [0:N-1];
    reg [1:0]  s2_q [0:N-1];
 
    assign rs_full = (cnt == N);
    wire   wr_ok   = rs_wr & ~rs_full;     // a dispatch while full is ignored
 
    // ---- WAKEUP: what every entry would look like after this cycle's CDB broadcast ----
    // nr1/nv1/nr2/nv2 = "new" ready bit and value of each entry's two operands.
    reg        nr1 [0:N-1];
    reg [31:0] nv1 [0:N-1];
    reg        nr2 [0:N-1];
    reg [31:0] nv2 [0:N-1];
    reg        nb1 [0:N-1];
    reg [1:0]  ns1 [0:N-1];
    reg        nb2 [0:N-1];
    reg [1:0]  ns2 [0:N-1];
    integer wi;                            // one loop variable per always block!
    always @(*) begin
        for (wi = 0; wi < N; wi = wi + 1) begin
            nr1[wi] = r1_q[wi];  nv1[wi] = v1_q[wi];
            nr2[wi] = r2_q[wi];  nv2[wi] = v2_q[wi];
            nb1[wi] = 1'b0;      ns1[wi] = 2'd0;      // the one-cycle bypass window closes unless it is reopened below
            nb2[wi] = 1'b0;      ns2[wi] = 2'd0;
            if (wi < cnt) begin
                if (EARLY != 0 && !r1_q[wi] && e0_valid && (v1_q[wi][3:0] == e0_tag)) begin nb1[wi] = 1'b1; ns1[wi] = 2'd0; end
                if (EARLY != 0 && !r1_q[wi] && e1_valid && (v1_q[wi][3:0] == e1_tag)) begin nb1[wi] = 1'b1; ns1[wi] = 2'd1; end
                if (EARLY != 0 && !r1_q[wi] && e2_valid && (v1_q[wi][3:0] == e2_tag)) begin nb1[wi] = 1'b1; ns1[wi] = 2'd2; end
                if (EARLY != 0 && !r2_q[wi] && e0_valid && (v2_q[wi][3:0] == e0_tag)) begin nb2[wi] = 1'b1; ns2[wi] = 2'd0; end
                if (EARLY != 0 && !r2_q[wi] && e1_valid && (v2_q[wi][3:0] == e1_tag)) begin nb2[wi] = 1'b1; ns2[wi] = 2'd1; end
                if (EARLY != 0 && !r2_q[wi] && e2_valid && (v2_q[wi][3:0] == e2_tag)) begin nb2[wi] = 1'b1; ns2[wi] = 2'd2; end
                // operand 1: still waiting, the bus carries a result, and its tag is ours
                if (!r1_q[wi] && cdb_valid && (v1_q[wi][3:0] == cdb_tag)) begin
                    nr1[wi] = 1'b1;
                    nv1[wi] = cdb_data;
                end
                // ------------------------------------------------------------
                // TODO 1 (easy): the same for operand 2 (r2_q / v2_q -> nr2 / nv2)
                // ------------------------------------------------------------
                if (!r2_q[wi] && cdb_valid && (v2_q[wi][3:0] == cdb_tag)) begin
                    nr2[wi] = 1'b1;
                    nv2[wi] = cdb_data;
                end
                // a value that arrives on the CDB wins over the bypass flag (the operand is then a real value)
                if (nr1[wi]) nb1[wi] = 1'b0;
                if (nr2[wi]) nb2[wi] = 1'b0;
            end
        end
    end
 
    // ---- ISSUE SELECT ----
    reg        sel_found;                  // some entry is ready to issue
    reg [3:0]  sel;                        // its slot
    integer si;
    always @(*) begin
        sel_found = 1'b0;
        sel       = 4'd0;
        // ------------------------------------------------------------------
        // TODO 2 (medium): find the OLDEST ready entry
        //   Loop over the slots (si = 0 .. N-1). An entry qualifies when it is valid
        //   (si < cnt) AND both operands are ready in the REGISTERS (r1_q, r2_q: not nr1 / nr2).
        //   Take the first (lowest) qualifying slot and ignore the rest: use sel_found
        //   as a "already found one" flag inside the loop. Remember `sel` is 4 bits and
        //   `si` is an integer.
        // ------------------------------------------------------------------
        for (si = 0; si < N; si = si + 1)
            if (!sel_found && (si < cnt) && (r1_q[si] || b1_q[si]) && (r2_q[si] || b2_q[si])) begin
                sel_found = 1'b1;
                sel       = si[3:0];
            end
    end
 
    assign issue_valid = fu_ready & sel_found;
    assign issue_tag   = t_q[sel];
    assign issue_op    = op_q[sel];
    // ------------------------------------------------------------------
    // TODO 3 (easy): the two operand outputs, same idea as issue_tag / issue_op
    // ------------------------------------------------------------------
    // an operand is its stored value, or (fast wake-up) the output register of the ALU that produced it last cycle
    wire [31:0] bypv1 = (s1_q[sel] == 2'd2) ? byp2_data : (s1_q[sel] == 2'd1) ? byp1_data : byp0_data;
    wire [31:0] bypv2 = (s2_q[sel] == 2'd2) ? byp2_data : (s2_q[sel] == 2'd1) ? byp1_data : byp0_data;
    assign issue_src1  = (EARLY != 0 && !r1_q[sel]) ? bypv1 : v1_q[sel];
    assign issue_src2  = (EARLY != 0 && !r2_q[sel]) ? bypv2 : v2_q[sel];
 
    wire do_issue = issue_valid;           // the entry in slot `sel` leaves at this clock edge
 
    // ---- DISPATCH WRITE POSITION ----
    // ------------------------------------------------------------------
    // TODO 4 (hard): wpos - the slot the new instruction is written to
    //   Normally the first free slot. But if an entry issues in this same cycle, the
    //   entries above it slide down by one, so the first free slot has moved. Work out
    //   wpos from cnt and do_issue.
    // ------------------------------------------------------------------
    wire [3:0] wpos = cnt - {3'b000, do_issue};
 
    // ---- ENTRY UPDATE (clocked, no reset needed: only slots < cnt are ever looked at) ----
    integer ui;
    always @(posedge clk) begin
        for (ui = 0; ui < N; ui = ui + 1) begin
            if (do_issue && (ui >= sel)) begin
                // ------------------------------------------------------------
                // TODO 5 (hard): slot ui is at or above the issuing slot, so it takes over
                //   the contents of slot ui+1 (slide down). The top slot has nothing above
                //   it. Which operand values must slot ui+1 hand down: the stored ones
                //   (v1_q ...) or the post-wakeup ones (nv1 ...)? Think about what happens if
                //   the CDB wakes slot ui+1 in the very cycle it moves.
                //   (t_q and op_q never change by wakeup.)
                // ------------------------------------------------------------
                if (ui + 1 < N) begin
                    t_q[ui]  <= t_q[ui+1];   op_q[ui] <= op_q[ui+1];
                    r1_q[ui] <= nr1[ui+1];   v1_q[ui] <= nv1[ui+1];
                    r2_q[ui] <= nr2[ui+1];   v2_q[ui] <= nv2[ui+1];
                    b1_q[ui] <= nb1[ui+1];   s1_q[ui] <= ns1[ui+1];
                    b2_q[ui] <= nb2[ui+1];   s2_q[ui] <= ns2[ui+1];
                end
            end else begin
                // slot stays where it is; it only picks up a wakeup
                r1_q[ui] <= nr1[ui];  v1_q[ui] <= nv1[ui];
                r2_q[ui] <= nr2[ui];  v2_q[ui] <= nv2[ui];
                b1_q[ui] <= nb1[ui];  s1_q[ui] <= ns1[ui];
                b2_q[ui] <= nb2[ui];  s2_q[ui] <= ns2[ui];
            end
        end
 
        // dispatch: write the new instruction into slot wpos (this comes AFTER the loop on
        // purpose: a non-blocking write later in the block wins over an earlier one)
        if (wr_ok) begin
            t_q[wpos]  <= disp_tag;
            op_q[wpos] <= disp_op;
            // --------------------------------------------------------------
            // TODO 6 (hard): the four operand fields of the new entry
            //   r1_q/v1_q from disp_src1_rdy / disp_src1, r2_q/v2_q from disp_src2_rdy / disp_src2.
            //   TRAP (a classic lost wakeup): the producer's result may be on the CDB
            //   IN THIS VERY CYCLE while the instruction is being dispatched with a tag. If
            //   you just store the tag, the broadcast has already passed and the entry waits
            //   forever. So an operand that arrives NOT ready must still be compared against
            //   cdb_tag / cdb_valid and captured on a match.
            //   TRAP 2: only compare the tag when the operand is NOT ready: a ready
            //   VALUE can look exactly like a tag in its low 4 bits.
            // --------------------------------------------------------------
            r1_q[wpos] <= disp_src1_rdy | (cdb_valid & (disp_src1[3:0] == cdb_tag));
            v1_q[wpos] <= (!disp_src1_rdy && cdb_valid && (disp_src1[3:0] == cdb_tag)) ? cdb_data : disp_src1;
            r2_q[wpos] <= disp_src2_rdy | (cdb_valid & (disp_src2[3:0] == cdb_tag));
            v2_q[wpos] <= (!disp_src2_rdy && cdb_valid && (disp_src2[3:0] == cdb_tag)) ? cdb_data : disp_src2;
            // fast wake-up: the producer issues in this very cycle -> bypass window next cycle (a CDB hit above wins)
            b1_q[wpos] <= (EARLY != 0) && !disp_src1_rdy && !(cdb_valid && (disp_src1[3:0] == cdb_tag)) &&
                          ((e0_valid && (disp_src1[3:0] == e0_tag)) || (e1_valid && (disp_src1[3:0] == e1_tag)) ||
                           (e2_valid && (disp_src1[3:0] == e2_tag)));
            s1_q[wpos] <= (e0_valid && (disp_src1[3:0] == e0_tag)) ? 2'd0 : (e1_valid && (disp_src1[3:0] == e1_tag)) ? 2'd1 : 2'd2;
            b2_q[wpos] <= (EARLY != 0) && !disp_src2_rdy && !(cdb_valid && (disp_src2[3:0] == cdb_tag)) &&
                          ((e0_valid && (disp_src2[3:0] == e0_tag)) || (e1_valid && (disp_src2[3:0] == e1_tag)) ||
                           (e2_valid && (disp_src2[3:0] == e2_tag)));
            s2_q[wpos] <= (e0_valid && (disp_src2[3:0] == e0_tag)) ? 2'd0 : (e1_valid && (disp_src2[3:0] == e1_tag)) ? 2'd1 : 2'd2;
        end
    end
 
    // ---- OCCUPANCY COUNTER ----
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            cnt <= 4'd0;
        else if (flush_valid)
            cnt <= 4'd0;
        else begin
            // --------------------------------------------------------------
            // TODO 7 (medium): new count from cnt, do_issue (one leaves) and wr_ok (one arrives)
            // --------------------------------------------------------------
            cnt <= cnt - {3'b000, do_issue} + {3'b000, wr_ok};
        end
    end
 
endmodule
