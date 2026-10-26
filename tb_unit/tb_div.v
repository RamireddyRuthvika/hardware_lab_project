// tb_div.v - self-checking testbench for div.v (run for several K via  -Ptb_div.KK=<n>)
`timescale 1ns/1ps
module tb_div;
    parameter KK = 4;
    reg clk = 0, reset_n = 0, flush_valid = 0, issue_valid = 0;
    reg [3:0] issue_tag = 0; reg [2:0] issue_op = 3'b100;
    reg [31:0] s1 = 0, s2 = 0;
    reg gnt_en = 1;
    wire issue_ok, out_valid; wire [3:0] out_tag; wire [31:0] out_data;
    wire cdb_grant = out_valid & gnt_en;

    div #(.K(KK)) dut(.clk(clk), .reset_n(reset_n), .flush_valid(flush_valid), .issue_valid(issue_valid),
            .issue_tag(issue_tag), .issue_op(issue_op), .issue_src1(s1), .issue_src2(s2),
            .cdb_grant(cdb_grant), .issue_ok(issue_ok), .out_valid(out_valid), .out_tag(out_tag), .out_data(out_data));
    always #5 clk = ~clk;

    integer checks = 0, errs = 0;
    task chk(input cond, input [255:0] msg);
        begin checks = checks + 1; if (!cond) begin errs = errs + 1; if (errs < 15) $display("FAIL: %0s  t=%0t", msg, $time); end end
    endtask

    // reference: explicit RISC-V rules, using the simulator's own / and % on 64-bit values
    function [31:0] ref_div(input [2:0] op, input [31:0] a, input [31:0] b);
        reg signed [63:0] sa, sb, sq, sr;      // the signed / % results live in their own signed variables:
        reg [63:0] ua, ub, uq, ur;             // mixing them inside a ?: with an unsigned constant would make
        begin                                  // the whole expression unsigned (the classic Verilog trap)
            sa = {{32{a[31]}}, a}; sb = {{32{b[31]}}, b};
            ua = {32'd0, a};       ub = {32'd0, b};
            sq = 0; sr = 0; uq = 0; ur = 0;
            if (b != 0) begin sq = sa / sb; sr = sa % sb; uq = ua / ub; ur = ua % ub; end
            case (op[1:0])
                2'b00: if (b == 0) ref_div = 32'hFFFFFFFF; else ref_div = sq[31:0];   // INT_MIN/-1 = +2^31 -> low word INT_MIN
                2'b01: if (b == 0) ref_div = 32'hFFFFFFFF; else ref_div = uq[31:0];
                2'b10: if (b == 0) ref_div = a;
                       else if (a == 32'h80000000 && b == 32'hFFFFFFFF) ref_div = 32'd0;
                       else ref_div = sr[31:0];
                default: if (b == 0) ref_div = a; else ref_div = ur[31:0];
            endcase
        end
    endfunction

    // one operation in flight at most
    reg        out_pend = 0;               // accepted, not yet granted/flushed
    reg [3:0]  e_tag; reg [31:0] e_data; reg [2:0] e_op; reg [31:0] e_a, e_b;
    reg        prev_hold = 0; reg [3:0] prev_tag; reg [31:0] prev_data;
    integer    acc_cyc, cyc = 0, lat_checks = 0;
    always @(posedge clk) cyc <= cyc + 1;

    always @(negedge clk) begin
        if (reset_n && prev_hold) begin
            chk(out_valid, "output dropped without grant");
            chk(out_tag == prev_tag && out_data == prev_data, "output changed while waiting");
        end
    end

    always @(posedge clk) begin
        if (reset_n) begin
            chk(!(out_valid && !out_pend), "out_valid with nothing outstanding");
            chk(issue_ok == (!out_pend || (out_valid && cdb_grant)), "issue_ok rule");
            if (out_valid && cdb_grant) begin
                chk(out_pend, "result with nothing outstanding");
                chk(out_tag == e_tag, "tag mismatch");
                chk(out_data == e_data, "data mismatch");
                if (out_data != e_data && errs < 15) $display("   op=%b a=%h b=%h got %h expected %h", e_op, e_a, e_b, out_data, e_data);
                out_pend = 0;
            end
            prev_hold <= out_valid & ~cdb_grant & ~flush_valid;
            prev_tag <= out_tag; prev_data <= out_data;
            if (flush_valid) out_pend = 0;
            else if (issue_valid && issue_ok) begin
                chk(!out_pend || (out_valid && cdb_grant), "accepted while busy");
                out_pend = 1; e_tag = issue_tag; e_data = ref_div(issue_op, s1, s2); e_op = issue_op; e_a = s1; e_b = s2; acc_cyc = cyc;
            end
        end
    end

    reg [31:0] special [0:15];
    initial begin
        special[0]=0; special[1]=1; special[2]=32'hFFFFFFFF; special[3]=32'h80000000; special[4]=32'h7FFFFFFF;
        special[5]=2; special[6]=32'hFFFFFFFE; special[7]=32'h80000001; special[8]=32'h0000FFFF;
        special[9]=32'h00010000; special[10]=32'h12345678; special[11]=32'hDEADBEEF; special[12]=3;
        special[13]=32'hFFFFFFFD; special[14]=10; special[15]=32'hFFFFFFF6;
    end
    function [31:0] rnd_val(input integer sel);
        begin
            case (sel % 4)
                0: rnd_val = special[{$random} % 16];
                1: rnd_val = $random;
                2: rnd_val = {$random} >> ({$random} % 32);
                default: rnd_val = -({$random} >> ({$random} % 32));
            endcase
        end
    endfunction

    integer i, j, k, n, w;
    initial begin
        #1; repeat (3) @(posedge clk);
        #1 reset_n = 1;

        // ---- latency: 32/K + 1 ----
        gnt_en = 1;
        @(negedge clk); issue_valid = 1; issue_tag = 4'd9; issue_op = 3'b100; s1 = 32'd100; s2 = 32'd7;
        @(negedge clk); issue_valid = 0;
        k = 0;
        while (!out_valid && k < 100) begin @(negedge clk); k = k + 1; end
        chk(k == 32 / KK - 1 + 0 || k == 32 / KK, "latency check");
        $display("K=%0d: result visible %0d cycles after issue (expect %0d)", KK, k + 1, 32 / KK + 1);
        chk(k + 1 == 32 / KK + 1, "latency = 32/K + 1");
        chk(out_data == 14 && out_tag == 9, "100/7 = 14");
        @(negedge clk);

        // ---- all ops x all special pairs, always granted ----
        for (i = 0; i < 4; i = i + 1)
          for (j = 0; j < 16; j = j + 1)
            for (k = 0; k < 16; k = k + 1) begin
                @(negedge clk);
                while (!issue_ok) @(negedge clk);          // wait until the unit is free
                issue_valid = 1; issue_tag = (j * 16 + k) & 15; issue_op = {1'b1, i[1:0]}; s1 = special[j]; s2 = special[k];
                @(negedge clk); issue_valid = 0;
            end
        repeat (40) @(negedge clk);

        // ---- random traffic: stalls, flushes ----
        for (n = 0; n < 40000; n = n + 1) begin
            @(negedge clk);
            gnt_en = ({$random} % 4) != 0;
            flush_valid = ({$random} % 60) == 0;
            issue_valid = ({$random} % 3) != 0;
            issue_tag = $random; issue_op = {1'b1, 2'b00} | ({$random} % 4);
            s1 = rnd_val($random); s2 = rnd_val($random);
        end
        @(negedge clk); issue_valid = 0; flush_valid = 0; gnt_en = 1;
        repeat (60) @(negedge clk);
        chk(!out_pend, "drained");
        // flush in the middle of an operation: nothing may come out
        @(negedge clk); issue_valid = 1; issue_tag = 1; issue_op = 3'b100; s1 = 32'd1000; s2 = 32'd3;
        @(negedge clk); issue_valid = 0;
        repeat (2) @(negedge clk);
        flush_valid = 1; @(negedge clk); flush_valid = 0;
        repeat (50) begin @(negedge clk); chk(!out_valid, "result survived a flush"); end
        // and the unit must work again afterwards
        issue_valid = 1; issue_tag = 2; issue_op = 3'b101; s1 = 32'd1000; s2 = 32'd3;
        @(negedge clk); issue_valid = 0;
        repeat (40) @(negedge clk);
        chk(!out_pend, "usable after flush");

        $display("tb_div(K=%0d): %0d checks, %0d errors  -> %0s", KK, checks, errs, errs == 0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule
