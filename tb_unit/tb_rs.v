// tb_rs.v - self-checking testbench for rs.v  (instantiates N = 3 and N = 2)
// run: iverilog -g2005 -o sim tb_rs.v rs.v && vvp sim
`timescale 1ns/1ps
module tb_rs;
    reg clk = 0, reset_n = 0, flush_valid = 0;
    reg rs_wr = 0; reg [3:0] disp_tag = 0; reg [4:0] disp_op = 0;
    reg disp_src1_rdy = 0, disp_src2_rdy = 0; reg [31:0] disp_src1 = 0, disp_src2 = 0;
    reg cdb_valid = 0; reg [3:0] cdb_tag = 0; reg [31:0] cdb_data = 0;
    reg fu_ready = 0;
    wire rs_full, issue_valid; wire [3:0] issue_tag; wire [4:0] issue_op; wire [31:0] issue_src1, issue_src2;

    rs #(.N(3)) dut (.clk(clk), .reset_n(reset_n), .flush_valid(flush_valid),
        .rs_wr(rs_wr), .disp_tag(disp_tag), .disp_op(disp_op),
        .disp_src1_rdy(disp_src1_rdy), .disp_src1(disp_src1),
        .disp_src2_rdy(disp_src2_rdy), .disp_src2(disp_src2),
        .cdb_valid(cdb_valid), .cdb_tag(cdb_tag), .cdb_data(cdb_data),
        .fu_ready(fu_ready), .rs_full(rs_full), .issue_valid(issue_valid),
        .issue_tag(issue_tag), .issue_op(issue_op), .issue_src1(issue_src1), .issue_src2(issue_src2));

    // second instance, N = 2, only to check its capacity
    reg wr2 = 0; wire full2, iv2; wire [3:0] it2; wire [4:0] io2; wire [31:0] is12, is22;
    rs #(.N(2)) dut2 (.clk(clk), .reset_n(reset_n), .flush_valid(flush_valid),
        .rs_wr(wr2), .disp_tag(disp_tag), .disp_op(disp_op),
        .disp_src1_rdy(1'b1), .disp_src1(32'd1), .disp_src2_rdy(1'b1), .disp_src2(32'd2),
        .cdb_valid(1'b0), .cdb_tag(4'd0), .cdb_data(32'd0),
        .fu_ready(fu_ready), .rs_full(full2), .issue_valid(iv2),
        .issue_tag(it2), .issue_op(io2), .issue_src1(is12), .issue_src2(is22));

    always #5 clk = ~clk;
    integer errors = 0, checks = 0;
    task chk(input cond, input [255:0] name);
        begin checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL %0s (t=%0t)", name, $time); end end
    endtask

    // ---- one-cycle actions: inputs are applied right after a negedge, taken at the next posedge ----
    task disp(input [3:0] tag, input [4:0] op, input r1, input [31:0] s1, input r2, input [31:0] s2);
        begin rs_wr=1; disp_tag=tag; disp_op=op; disp_src1_rdy=r1; disp_src1=s1; disp_src2_rdy=r2; disp_src2=s2;
              @(negedge clk); rs_wr=0; end
    endtask
    task bcast(input [3:0] tag, input [31:0] data);
        begin cdb_valid=1; cdb_tag=tag; cdb_data=data; @(negedge clk); cdb_valid=0; end
    endtask
    task idle; begin @(negedge clk); end endtask
    // issue the oldest ready entry: check it, let it leave
    task take(input [3:0] tag, input [4:0] op, input [31:0] s1, input [31:0] s2, input [255:0] name);
        begin fu_ready=1; #1;
              chk(issue_valid && issue_tag==tag && issue_op==op && issue_src1==s1 && issue_src2==s2, name);
              @(negedge clk); fu_ready=0; end
    endtask
    task nothing_ready(input [255:0] name);
        begin fu_ready=1; #1; chk(!issue_valid, name); fu_ready=0; end
    endtask

    integer j;
    initial begin
        $dumpfile("tb_rs.vcd"); $dumpvars(0, tb_rs);
        repeat (2) @(negedge clk); reset_n = 1; @(negedge clk);
        chk(!rs_full, "reset: not full"); nothing_ready("reset: nothing to issue");

        // 1. a ready instruction issues from the registers, one cycle after dispatch, then is gone
        disp(4'd1, 5'd9, 1'b1, 32'h1111, 1'b1, 32'h2222);
        take(4'd1, 5'd9, 32'h1111, 32'h2222, "ready entry issues");
        nothing_ready("entry freed at issue");

        // 2. fu_ready low: entry waits, then issues when the unit frees up
        disp(4'd2, 5'd3, 1'b1, 32'hAAAA, 1'b1, 32'hBBBB);
        idle; idle;
        fu_ready = 0; #1; chk(!issue_valid, "no issue while the unit is busy (fu_ready=0)");
        take(4'd2, 5'd3, 32'hAAAA, 32'hBBBB, "issues when fu_ready returns");

        // 3. waiting operand: wrong tag does nothing, right tag wakes it
        disp(4'd3, 5'd1, 1'b0, 32'h0000_0007, 1'b1, 32'hCCCC);          // src1 waits for tag 7
        nothing_ready("waiting entry does not issue");
        bcast(4'd5, 32'hDEAD);                                         // not our tag
        nothing_ready("wrong tag ignored");
        cdb_valid = 1; cdb_tag = 4'd7; cdb_data = 32'h7777_7777; fu_ready = 1; #1;   // our tag, on the bus right now
        chk(!issue_valid, "no same-cycle bypass: issue only from registered operands");
        @(negedge clk); cdb_valid = 0; fu_ready = 0;
        take(4'd3, 5'd1, 32'h7777_7777, 32'hCCCC, "woken by matching tag");

        // 4. both operands wait on the SAME producer: one broadcast wakes both
        disp(4'd4, 5'd2, 1'b0, 32'd6, 1'b0, 32'd6);
        bcast(4'd6, 32'h0606_0606);
        take(4'd4, 5'd2, 32'h0606_0606, 32'h0606_0606, "src1 and src2 on the same tag");

        // 5. cdb_valid low: a matching tag with no valid broadcast must not wake anything
        disp(4'd5, 5'd0, 1'b0, 32'd8, 1'b1, 32'd1);
        cdb_valid = 0; cdb_tag = 4'd8; cdb_data = 32'hBAD0; idle;
        nothing_ready("no wakeup without cdb_valid");
        bcast(4'd8, 32'h8888);
        take(4'd5, 5'd0, 32'h8888, 32'd1, "wakes only with cdb_valid");

        // 6. OLDEST ready first: A waits, B and C are ready -> B, C go first, A when woken
        disp(4'd1, 5'd10, 1'b0, 32'd9, 1'b1, 32'h1);                   // A, waiting on 9
        disp(4'd2, 5'd11, 1'b1, 32'h2, 1'b1, 32'h2);                   // B, ready
        disp(4'd3, 5'd12, 1'b1, 32'h3, 1'b1, 32'h3);                   // C, ready
        chk(rs_full, "3 entries -> full");
        take(4'd2, 5'd11, 32'h2, 32'h2, "oldest READY first (B, not the waiting A)");
        take(4'd3, 5'd12, 32'h3, 32'h3, "then C");
        bcast(4'd9, 32'h9999);
        take(4'd1, 5'd10, 32'h9999, 32'h1, "then A after its wakeup");

        // 7. both ready: the OLDER one goes first (even though it became ready later)
        disp(4'd1, 5'd20, 1'b0, 32'd4, 1'b1, 32'h1);                   // older, waiting on 4
        disp(4'd2, 5'd21, 1'b1, 32'h2, 1'b1, 32'h2);                   // younger, ready
        bcast(4'd4, 32'h4444);                                         // now both are ready, unit busy
        take(4'd1, 5'd20, 32'h4444, 32'h1, "both ready: older first");
        take(4'd2, 5'd21, 32'h2, 32'h2, "younger second");

        // 8. full: extra dispatch ignored; issuing frees a slot
        disp(4'd1, 5'd1, 1'b1, 1, 1'b1, 1); disp(4'd2, 5'd2, 1'b1, 2, 1'b1, 2); disp(4'd3, 5'd3, 1'b1, 3, 1'b1, 3);
        chk(rs_full, "full after 3");
        disp(4'd4, 5'd4, 1'b1, 4, 1'b1, 4);                            // must be dropped
        chk(rs_full, "still full");
        take(4'd1, 5'd1, 1, 1, "full: oldest out first");
        chk(!rs_full, "issue frees a slot");
        take(4'd2, 5'd2, 2, 2, "second");
        take(4'd3, 5'd3, 3, 3, "third");
        nothing_ready("dropped dispatch never appears");

        // 9. dispatch and issue in the SAME cycle (compaction + write position)
        disp(4'd1, 5'd1, 1'b1, 1, 1'b1, 1);
        disp(4'd2, 5'd2, 1'b0, 32'd12, 1'b1, 2);                       // waiting on 12
        fu_ready = 1; rs_wr = 1; disp_tag = 4'd9; disp_op = 5'd13;     // entry 1 issues while entry 9 arrives
        disp_src1_rdy = 1; disp_src1 = 32'h99; disp_src2_rdy = 1; disp_src2 = 32'h98;
        #1; chk(issue_valid && issue_tag == 1, "same cycle: oldest issues");
        @(negedge clk); rs_wr = 0; fu_ready = 0;
        take(4'd9, 5'd13, 32'h99, 32'h98, "same cycle: new entry landed in the right slot (entry 2 still waits)");
        bcast(4'd12, 32'h1212);
        take(4'd2, 5'd2, 32'h1212, 2, "same cycle: waiting entry kept its place");

        // 10. dispatch with a tag whose result is on the CDB IN THIS CYCLE (lost-wakeup trap)
        cdb_valid = 1; cdb_tag = 4'd5; cdb_data = 32'h5555_5555;
        disp(4'd6, 5'd6, 1'b0, 32'd5, 1'b1, 32'h66);                   // src1 waits for 5, which is broadcast right now
        cdb_valid = 0;
        take(4'd6, 5'd6, 32'h5555_5555, 32'h66, "captures a broadcast that coincides with dispatch");
        // ...and for operand 2
        cdb_valid = 1; cdb_tag = 4'd3; cdb_data = 32'h3333_3333;
        disp(4'd7, 5'd7, 1'b1, 32'h77, 1'b0, 32'd3);
        cdb_valid = 0;
        take(4'd7, 5'd7, 32'h77, 32'h3333_3333, "same for operand 2");

        // 11. a READY value that looks like the broadcast tag must NOT be replaced
        cdb_valid = 1; cdb_tag = 4'd5; cdb_data = 32'hBAD_BAD0;
        disp(4'd8, 5'd8, 1'b1, 32'h0000_0015, 1'b1, 32'h0000_0025);    // low nibble 5 == cdb_tag, but they are values
        cdb_valid = 0;
        take(4'd8, 5'd8, 32'h0000_0015, 32'h0000_0025, "ready values are not mistaken for tags");

        // 12. wakeup of an entry in the very cycle it slides down
        disp(4'd1, 5'd1, 1'b1, 1, 1'b1, 1);                            // slot 0, ready
        disp(4'd2, 5'd2, 1'b0, 32'd14, 1'b1, 2);                       // slot 1, waits on 14
        fu_ready = 1; cdb_valid = 1; cdb_tag = 4'd14; cdb_data = 32'h1414;   // slot 0 issues, slot 1 slides AND is woken
        #1; chk(issue_valid && issue_tag == 1, "slide+wakeup: first issues");
        @(negedge clk); fu_ready = 0; cdb_valid = 0;
        take(4'd2, 5'd2, 32'h1414, 2, "slide+wakeup: woken value survives the slide");

        // 12b. same, but the woken operand is operand 2
        disp(4'd1, 5'd1, 1'b1, 1, 1'b1, 1);
        disp(4'd2, 5'd2, 1'b1, 32'h22, 1'b0, 32'd13);                  // waits on 13 in operand 2
        fu_ready = 1; cdb_valid = 1; cdb_tag = 4'd13; cdb_data = 32'h1313;
        #1; chk(issue_valid && issue_tag == 1, "slide+wakeup op2: first issues");
        @(negedge clk); fu_ready = 0; cdb_valid = 0;
        take(4'd2, 5'd2, 32'h22, 32'h1313, "slide+wakeup op2: woken value survives the slide");

        // 13. flush empties a full station
        disp(4'd1, 5'd1, 1'b1, 1, 1'b1, 1); disp(4'd2, 5'd2, 1'b0, 32'd3, 1'b1, 2); disp(4'd3, 5'd3, 1'b1, 3, 1'b1, 3);
        chk(rs_full, "full before flush");
        flush_valid = 1; @(negedge clk); flush_valid = 0;
        chk(!rs_full, "flush: not full"); nothing_ready("flush: nothing left");
        bcast(4'd3, 32'h3);                                            // a late result for a flushed entry
        nothing_ready("flush: late broadcast wakes nothing");

        // 14. N = 2 instance: capacity
        @(negedge clk); wr2 = 1; disp_tag = 4'd1; disp_op = 5'd1; @(negedge clk); wr2 = 0;
        chk(!full2, "N=2: one entry, not full");
        @(negedge clk); wr2 = 1; disp_tag = 4'd2; @(negedge clk); wr2 = 0;
        chk(full2, "N=2: two entries, full");
        @(negedge clk); wr2 = 1; disp_tag = 4'd3; @(negedge clk); wr2 = 0;
        fu_ready = 1; #1; chk(iv2 && it2 == 1, "N=2: oldest first"); @(negedge clk);
        #1; chk(iv2 && it2 == 2, "N=2: second (third was dropped)"); @(negedge clk); fu_ready = 0;
        #1; chk(!full2 && !iv2, "N=2: empty again");

        // 15. async reset
        disp(4'd1, 5'd1, 1'b1, 1, 1'b1, 1);
        #2 reset_n = 0; #1; chk(!rs_full, "async reset: count cleared"); fu_ready = 1; #1; chk(!issue_valid, "async reset: nothing issues"); fu_ready = 0;
        #2 reset_n = 1;

        $display("%0d checks, %0d errors -> %0s", checks, errors, errors==0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule
