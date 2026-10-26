// tb_mul.v - self-checking testbench for mul.v
// Scoreboard: every accepted operation is queued with its expected result; every grant must pop the
// oldest entry and match tag + data. Random stalls (no grant) and random flushes. Also checks:
//   * result is held stable while not granted        * nothing appears after a flush
//   * minimum latency is exactly 4 cycles            * issue_ok is low only when output is full+ungranted
`timescale 1ns/1ps
module tb_mul;
    reg clk = 0, reset_n = 0, flush_valid = 0, issue_valid = 0;
    reg [3:0] issue_tag = 0; reg [2:0] issue_op = 0;
    reg [31:0] s1 = 0, s2 = 0;
    reg gnt_en = 1;
    wire cdb_grant = out_valid & gnt_en;
    wire issue_ok, out_valid; wire [3:0] out_tag; wire [31:0] out_data;

    mul dut(.clk(clk), .reset_n(reset_n), .flush_valid(flush_valid), .issue_valid(issue_valid),
            .issue_tag(issue_tag), .issue_op(issue_op), .issue_src1(s1), .issue_src2(s2),
            .cdb_grant(cdb_grant), .issue_ok(issue_ok), .out_valid(out_valid), .out_tag(out_tag), .out_data(out_data));

    always #5 clk = ~clk;

    integer checks = 0, errs = 0;
    task chk(input cond, input [255:0] msg);
        begin checks = checks + 1; if (!cond) begin errs = errs + 1; if (errs < 15) $display("FAIL: %0s  t=%0t", msg, $time); end end
    endtask

    // reference
    function [31:0] ref_mul(input [2:0] op, input [31:0] a, input [31:0] b);
        reg signed [63:0] sa, sb, p;
        reg [63:0] ua, ub;
        begin
            sa = {{32{a[31]}}, a}; sb = {{32{b[31]}}, b};
            ua = {32'd0, a};       ub = {32'd0, b};
            case (op[1:0])
                2'b00: p = ua * ub;                       // low word is the same for all
                2'b01: p = sa * sb;
                2'b10: p = sa * $signed(ub);
                default: p = ua * ub;
            endcase
            ref_mul = (op[1:0] == 2'b00) ? p[31:0] : p[63:32];
        end
    endfunction

    // expected-result queue
    reg [3:0]  qt [0:255]; reg [31:0] qd [0:255];
    integer qh = 0, qtl = 0;
    integer lat_cnt [0:255];
    integer cyc = 0;
    reg prev_hold; reg [3:0] prev_tag; reg [31:0] prev_data;

    always @(posedge clk) cyc <= cyc + 1;

    // monitor: sample just before the edge (at negedge+) to see settled values
    reg [31:0] e_data; reg [3:0] e_tag;
    always @(negedge clk) begin
        if (reset_n) begin
            // hold check: if last cycle out_valid was not granted, it must be unchanged now
            if (prev_hold) begin
                chk(out_valid, "output dropped without grant");
                chk(out_tag == prev_tag && out_data == prev_data, "output changed while waiting");
            end
        end
    end

    // scoreboard at the clock edge (use values before the edge: sample at posedge with blocking read of wires)
    reg acc;
    always @(posedge clk) begin
        if (reset_n) begin
            // 1. grant consumption
            if (out_valid && cdb_grant) begin
                chk(qh != qtl, "result with empty expectation queue");
                if (qh != qtl) begin
                    chk(out_tag == qt[qh[7:0]], "tag mismatch");
                    chk(out_data == qd[qh[7:0]], "data mismatch");
                    if (out_data != qd[qh[7:0]] && errs < 15) $display("   got %h expected %h", out_data, qd[qh[7:0]]);
                    qh = qh + 1;
                end
            end
            // 2. hold bookkeeping for next cycle
            prev_hold <= out_valid & ~cdb_grant & ~flush_valid;
            prev_tag  <= out_tag; prev_data <= out_data;
            // 3. flush empties the queue; else accept
            if (flush_valid) begin qh = qtl; end
            else if (issue_valid && issue_ok) begin
                qt[qtl[7:0]] = issue_tag; qd[qtl[7:0]] = ref_mul(issue_op, s1, s2); qtl = qtl + 1;
            end
            // 4. back-pressure rule
            chk(issue_ok == (~out_valid | cdb_grant), "issue_ok rule");
        end
    end

    // stimulus helpers
    reg [31:0] special [0:15];
    initial begin
        special[0]=0; special[1]=1; special[2]=32'hFFFFFFFF; special[3]=32'h80000000; special[4]=32'h7FFFFFFF;
        special[5]=32'h00010000; special[6]=32'h0001FFFF; special[7]=32'hFFFF0000; special[8]=32'h00020000;
        special[9]=32'hFFFE0000; special[10]=32'h12345678; special[11]=32'hDEADBEEF; special[12]=32'h0000FFFF;
        special[13]=32'h80000001; special[14]=32'h7FFF8000; special[15]=32'h00008000;
    end
    function [31:0] rnd_val(input integer sel);
        begin
            case (sel % 4)
                0: rnd_val = special[{$random} % 16];
                1: rnd_val = {$random};
                2: rnd_val = {{$random}} >> ({$random} % 32);
                default: rnd_val = -({{$random}} >> ({$random} % 32));
            endcase
        end
    endfunction

    integer i, j, k;
    initial begin
        #1; qh = 0; qtl = 0; prev_hold = 0;
        repeat (3) @(posedge clk);
        #1 reset_n = 1;

        // ---- latency test: single op, always granted ----
        gnt_en = 1;
        @(negedge clk); issue_valid = 1; issue_tag = 4'd5; issue_op = 3'd0; s1 = 32'd7; s2 = 32'd6;
        @(negedge clk); issue_valid = 0;
        k = 0;
        while (!out_valid && k < 20) begin @(negedge clk); k = k + 1; end
        chk(k == 3, "latency must be 4 cycles (valid 3 negedges after the one that follows issue)");
        chk(out_data == 42 && out_tag == 5, "7*6 = 42, tag 5");
        @(negedge clk);

        // ---- exhaustive on specials: all ops x all special pairs, one at a time and back-to-back ----
        for (i = 0; i < 4; i = i + 1)
          for (j = 0; j < 16; j = j + 1)
            for (k = 0; k < 16; k = k + 1) begin
                @(negedge clk);
                issue_valid = 1; issue_tag = (j * 16 + k) & 15; issue_op = i; s1 = special[j]; s2 = special[k];
            end
        @(negedge clk); issue_valid = 0;
        repeat (10) @(negedge clk);
        chk(qh == qtl, "queue drained after special sweep");

        // ---- random traffic with stalls and flushes ----
        for (i = 0; i < 60000; i = i + 1) begin
            @(negedge clk);
            gnt_en = ({$random} % 8) != 0 ? ({$random} % 4 != 0) : 1'b0;
            flush_valid = ({$random} % 40) == 0;
            issue_valid = ({$random} % 4) != 0;
            issue_tag = {$random}; issue_op = {$random} % 4;
            s1 = rnd_val({$random}); s2 = rnd_val({$random});
        end
        @(negedge clk); issue_valid = 0; flush_valid = 0; gnt_en = 1;
        repeat (12) @(negedge clk);
        chk(qh == qtl, "queue drained at end");
        // after a flush nothing may remain
        @(negedge clk); issue_valid = 1; issue_tag = 3; issue_op = 3; s1 = 32'hFFFFFFFF; s2 = 32'hFFFFFFFF;
        @(negedge clk); issue_valid = 0;
        @(negedge clk); flush_valid = 1; @(negedge clk); flush_valid = 0;
        repeat (8) begin @(negedge clk); chk(!out_valid, "result survived a flush"); end

        $display("tb_mul: %0d checks, %0d errors  -> %0s", checks, errs, errs == 0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule
