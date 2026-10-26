// cdb.v  -  common data bus: 5-way arbiter + bus mux (purely combinational)
//
// Five functional units each hold a finished result in their own output register and
// raise `*_req`. The bus can carry ONE result per cycle, so this module
//   1. picks one winner (one-hot `*_grant`):
//        AGE = 0:  fixed priority   MUL > DIV > LD > ALU1 > ALU0
//        AGE = 1:  the OLDEST instruction wins (age = tag - head_tag, modulo 16, i.e. its distance from the ROB head).
//                  A result that an older instruction is waiting for is therefore never held up by a younger one;
//                  this matters for long dependent chains (the chain's results compete with independent ones).
//                  The tags of simultaneous requests are always different (one producer per ROB entry).
//   2. copies the winner's {tag, data, taken} onto the bus that RS / LSQ / ROB / ID listen to
// A unit that loses sees its grant stay 0, so it keeps its result and tries again next cycle.
//
// flush_valid (taken branch at commit) kills the broadcast: no grants, no bus. The units
// clear their own registers on that same flush, so nothing is lost.
module cdb #(parameter AGE = 0) (
    input  wire        flush_valid,
    input  wire [3:0]  head_tag,             // ROB head (oldest instruction in flight); only used when AGE = 1
 
    // requests: out_valid / out_tag / out_data (/ out_taken) of each unit
    input  wire        alu0_req,
    input  wire [3:0]  alu0_tag,
    input  wire [31:0] alu0_data,
    input  wire        alu0_taken,
    input  wire        alu1_req,
    input  wire [3:0]  alu1_tag,
    input  wire [31:0] alu1_data,
    input  wire        alu1_taken,
    input  wire        mul_req,
    input  wire [3:0]  mul_tag,
    input  wire [31:0] mul_data,
    input  wire        div_req,
    input  wire [3:0]  div_tag,
    input  wire [31:0] div_data,
    input  wire        ld_req,
    input  wire [3:0]  ld_tag,
    input  wire [31:0] ld_data,
 
    // grants back to each unit (one-hot)
    output wire        alu0_grant,
    output wire        alu1_grant,
    output wire        mul_grant,
    output wire        div_grant,
    output wire        ld_grant,
 
    // the bus
    output wire        cdb_valid,
    output wire [3:0]  cdb_tag,
    output wire [31:0] cdb_data,
    output wire        cdb_taken
);
 
    // ---- written for you ----
    wire go = ~flush_valid;                         // nothing is granted during a flush
 
    // The two highest-priority grants, as examples of the pattern: a unit wins when it
    // requests, nobody above it requests, and we are not flushing.
    // age of every request (31 = no request, older than nothing); only used when AGE = 1
    wire [4:0] ag_m = mul_req  ? {1'b0, mul_tag  - head_tag} : 5'd31;
    wire [4:0] ag_d = div_req  ? {1'b0, div_tag  - head_tag} : 5'd31;
    wire [4:0] ag_l = ld_req   ? {1'b0, ld_tag   - head_tag} : 5'd31;
    wire [4:0] ag_1 = alu1_req ? {1'b0, alu1_tag - head_tag} : 5'd31;
    wire [4:0] ag_0 = alu0_req ? {1'b0, alu0_tag - head_tag} : 5'd31;
 
    wire w_mul  = (AGE != 0) ? ((ag_m < ag_d) & (ag_m < ag_l) & (ag_m < ag_1) & (ag_m < ag_0)) : 1'b1;
    wire w_div  = (AGE != 0) ? ((ag_d < ag_m) & (ag_d < ag_l) & (ag_d < ag_1) & (ag_d < ag_0)) : ~mul_req;
    wire w_ld   = (AGE != 0) ? ((ag_l < ag_m) & (ag_l < ag_d) & (ag_l < ag_1) & (ag_l < ag_0)) : (~mul_req & ~div_req);
    wire w_alu1 = (AGE != 0) ? ((ag_1 < ag_m) & (ag_1 < ag_d) & (ag_1 < ag_l) & (ag_1 < ag_0)) : (~mul_req & ~div_req & ~ld_req);
    wire w_alu0 = (AGE != 0) ? ((ag_0 < ag_m) & (ag_0 < ag_d) & (ag_0 < ag_l) & (ag_0 < ag_1)) : (~mul_req & ~div_req & ~ld_req & ~alu1_req);
 
    assign mul_grant = go & mul_req & w_mul;
    assign div_grant = go & div_req & w_div;
 
    // ------------------------------------------------------------------
    // TODO 1 (medium): the three remaining grants   ld_grant, alu1_grant, alu0_grant
    //   Same pattern. Work out for each one exactly which requests are "above" it.
    //   The result must stay ONE-HOT: two grants in the same cycle would put two
    //   results on one wire.
    // ------------------------------------------------------------------
    assign ld_grant   = go & ld_req   & w_ld;
    assign alu1_grant = go & alu1_req & w_alu1;
    assign alu0_grant = go & alu0_req & w_alu0;
 
    // ------------------------------------------------------------------
    // TODO 2 (hard): cdb_valid + the bus multiplexer   cdb_tag, cdb_data, cdb_taken
    //   The bus must show the WINNER's tag and data and nobody else's, and be all zero
    //   when nothing is granted (clean values; no X, no stale data).
    //   Think about:
    //     * what drives the mux select: the REQUESTS or the GRANTS? (Consider a flush
    //       cycle: requests are still high, but must the bus show anything?)
    //     * cdb_taken exists only for ALUs: mul / div / ld have no `taken` input. A losing
    //       ALU that is requesting with taken = 1 must NOT leak onto the bus.
    //     * two styles are possible: a priority if/else chain, or an AND-OR mux driven by
    //       the one-hot grants (e.g. ({4{alu0_grant}} & alu0_tag) | ...). Pick one and be
    //       able to say why.
    // ------------------------------------------------------------------
    assign cdb_valid = mul_grant | div_grant | ld_grant | alu1_grant | alu0_grant;
    assign cdb_tag   = ({4{mul_grant}}  & mul_tag)  | ({4{div_grant}}  & div_tag)  |
                       ({4{ld_grant}}   & ld_tag)   | ({4{alu1_grant}} & alu1_tag) |
                       ({4{alu0_grant}} & alu0_tag);
    assign cdb_data  = ({32{mul_grant}}  & mul_data)  | ({32{div_grant}}  & div_data)  |
                       ({32{ld_grant}}   & ld_data)   | ({32{alu1_grant}} & alu1_data) |
                       ({32{alu0_grant}} & alu0_data);
    assign cdb_taken = (alu1_grant & alu1_taken) | (alu0_grant & alu0_taken);
 
    // ------------------------------------------------------------------
    // TODO 3 (hard): a simulation-only self-check of the arbiter (assertions)
    //   Write an always block, wrapped in  // synthesis translate_off ... translate_on,
    //   that prints  $display("CDB ASSERT: ...")  whenever one of these is violated:
    //     (a) a grant is high while that unit is NOT requesting
    //     (b) more than one grant is high at the same time
    //     (c) there is at least one request, no flush, and NO grant  (a lost request)
    //     (d) flush_valid is high and any grant or cdb_valid is high
    //   Pitfall: an `always @(*)` that fires the instant an input changes will see the
    //   grants BEFORE the continuous assigns have updated and raise false alarms. Sample
    //   after things settle (hint: a small delay inside the block).
    //   Then PROVE the checker works: temporarily break a grant on purpose and confirm
    //   your message appears when you run tb_cdb. Remove the deliberate bug afterwards.
    // ------------------------------------------------------------------
    // synthesis translate_off
    wire any_req = mul_req | div_req | ld_req | alu1_req | alu0_req;
    wire any_grant = mul_grant | div_grant | ld_grant | alu1_grant | alu0_grant;
    wire [2:0] ngrant = mul_grant + div_grant + ld_grant + alu1_grant + alu0_grant;
    always @(*) begin
        #1;
        if ((mul_grant & ~mul_req) | (div_grant & ~div_req) | (ld_grant & ~ld_req) |
            (alu1_grant & ~alu1_req) | (alu0_grant & ~alu0_req))
            $display("CDB ASSERT: grant without request (t=%0t)", $time);
        if (ngrant > 3'd1)
            $display("CDB ASSERT: more than one grant (t=%0t)", $time);
        if (any_req && !flush_valid && !any_grant)
            $display("CDB ASSERT: request lost, no grant (t=%0t)", $time);
        if (flush_valid && (any_grant || cdb_valid))
            $display("CDB ASSERT: grant or bus active during flush (t=%0t)", $time);
    end
    // synthesis translate_on
 
endmodule

