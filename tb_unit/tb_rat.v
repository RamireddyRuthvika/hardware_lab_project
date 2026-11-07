// tb_rat.v - self-checking testbench for rat.v
// run: iverilog -g2005 -o sim tb_rat.v rat.v && vvp sim

`timescale 1ns/1ps
module tb_rat;
    reg clk = 0, reset_n = 0, flush_valid = 0;
    reg [4:0] rs1_idx = 0, rs2_idx = 0;
    wire rs1_busy, rs2_busy; wire [3:0] rs1_tag, rs2_tag;
    reg rat_wr_en = 0; reg [4:0] rat_wr_rd = 0; reg [3:0] rat_wr_tag = 0;
    reg rat_clr_en = 0; reg [4:0] rat_clr_rd = 0; reg [3:0] rat_clr_tag = 0;
    rat dut (
        .clk(clk), .reset_n(reset_n), .flush_valid(flush_valid),
        .rs1_idx(rs1_idx), .rs2_idx(rs2_idx),
        .rs1_busy(rs1_busy), .rs1_tag(rs1_tag), .rs2_busy(rs2_busy), .rs2_tag(rs2_tag),
        .rat_wr_en(rat_wr_en), .rat_wr_rd(rat_wr_rd), .rat_wr_tag(rat_wr_tag),
        .rat_clr_en(rat_clr_en), .rat_clr_rd(rat_clr_rd), .rat_clr_tag(rat_clr_tag)
    );
    always #5 clk = ~clk;
    integer errors = 0, checks = 0;
    task expect_b1(input b, input [3:0] t, input sh_t, input [255:0] name);
        begin
            #1; checks = checks + 1;
            if (rs1_busy !== b || (sh_t && rs1_tag !== t)) begin
                errors = errors + 1;
                $display("FAIL %0s: busy=%b tag=%0d (expected busy=%b tag=%0d)", name, rs1_busy, rs1_tag, b, t);
            end
        end
    endtask
    
    task idle; begin rat_wr_en=0; rat_clr_en=0; flush_valid=0; end endtask
    task rename(input [4:0] rd, input [3:0] t);
        begin @(negedge clk); rat_wr_en=1; rat_wr_rd=rd; rat_wr_tag=t; @(negedge clk); idle; end
    endtask
    task clear(input [4:0] rd, input [3:0] t);
        begin @(negedge clk); rat_clr_en=1; rat_clr_rd=rd; rat_clr_tag=t; @(negedge clk); idle; end
    endtask
    integer i;
    initial begin
        $dumpfile("tb_rat.vcd"); $dumpvars(0, tb_rat);   // for GTKWave
        repeat (2) @(negedge clk); reset_n = 1;
        // reset: nothing busy
        for (i = 0; i < 32; i = i + 1) begin rs1_idx = i; expect_b1(0, 0, 0, "reset"); end
        // rename then lookup (both ports)
        rename(5'd7, 4'd3); rs1_idx = 7; rs2_idx = 7; #1;
        expect_b1(1, 3, 1, "rename lookup p1");
        if (rs2_busy !== 1 || rs2_tag !== 3) begin errors=errors+1; $display("FAIL rename lookup p2"); end
        // other registers unaffected
        rs1_idx = 8; expect_b1(0, 0, 0, "other reg");
        // clear with a STALE tag must not clear
        clear(5'd7, 4'd9); rs1_idx = 7; expect_b1(1, 3, 1, "stale clear ignored");
        // clear with the matching tag
        clear(5'd7, 4'd3); rs1_idx = 7; expect_b1(0, 0, 0, "matching clear");
        // WAW: rename twice, old producer retires, new producer must stay
        rename(5'd9, 4'd1); rename(5'd9, 4'd2);
        rs1_idx = 9; expect_b1(1, 2, 1, "second rename overwrites tag");
        clear(5'd9, 4'd1); rs1_idx = 9; expect_b1(1, 2, 1, "old producer retire keeps busy");
        clear(5'd9, 4'd2); rs1_idx = 9; expect_b1(0, 0, 0, "new producer retire clears");
        // rename + clear same register same cycle -> rename wins
        rename(5'd12, 4'd5);
        @(negedge clk); rat_wr_en=1; rat_wr_rd=12; rat_wr_tag=4'd6; rat_clr_en=1; rat_clr_rd=12; rat_clr_tag=4'd5;
        @(negedge clk); idle; rs1_idx = 12; expect_b1(1, 6, 1, "rename beats clear");
        // x0 never busy
        rename(5'd0, 4'd4); rs1_idx = 0; expect_b1(0, 0, 0, "x0 rename ignored");
        // flush clears everything, even with a rename on the same cycle
        rename(5'd20, 4'd10); rename(5'd21, 4'd11);
        @(negedge clk); flush_valid=1; rat_wr_en=1; rat_wr_rd=22; rat_wr_tag=4'd12;
        @(negedge clk); idle;
        for (i = 0; i < 32; i = i + 1) begin rs1_idx = i; expect_b1(0, 0, 0, "flush"); end
        // asynchronous reset: asserted between clock edges, takes effect immediately
        rename(5'd25, 4'd13); rs1_idx = 25; expect_b1(1, 13, 1, "pre-async-reset");
        #2 reset_n = 0; #1;                       // no clock edge in between
        expect_b1(0, 0, 0, "async reset clears at once");
        #2 reset_n = 1;
        $display("%0d checks, %0d errors -> %0s", checks, errors, errors==0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule
