// tb_alu.v - self-checking testbench for alu.v
// run: iverilog -g2005 -o sim tb_alu.v alu.v && vvp sim
`timescale 1ns/1ps
module tb_alu;
    reg clk = 0, reset_n = 0, flush_valid = 0, issue_valid = 0, cdb_grant = 0;
    reg [3:0] issue_tag = 0; reg [4:0] issue_op = 0; reg [31:0] issue_src1 = 0, issue_src2 = 0;
    wire issue_ok, out_valid, out_taken; wire [3:0] out_tag; wire [31:0] out_data;
    alu dut (.clk(clk), .reset_n(reset_n), .flush_valid(flush_valid), .issue_valid(issue_valid),
        .issue_tag(issue_tag), .issue_op(issue_op), .issue_src1(issue_src1), .issue_src2(issue_src2),
        .cdb_grant(cdb_grant), .issue_ok(issue_ok), .out_valid(out_valid), .out_tag(out_tag),
        .out_data(out_data), .out_taken(out_taken));
    always #5 clk = ~clk;

    // issue_op = {is_branch, alt, funct3}
    localparam [4:0] ADD=5'b0_0_000, SUB=5'b0_1_000, SLL=5'b0_0_001, SLT=5'b0_0_010, SLTU=5'b0_0_011,
                     XOR=5'b0_0_100, SRL=5'b0_0_101, SRA=5'b0_1_101, OR=5'b0_0_110, AND=5'b0_0_111,
                     BEQ=5'b1_0_000, BNE=5'b1_0_001, BLT=5'b1_0_100, BGE=5'b1_0_101,
                     BLTU=5'b1_0_110, BGEU=5'b1_0_111;
    integer errors = 0, checks = 0; reg [3:0] tg = 4'd1;
    task chk(input cond, input [255:0] name);
        begin checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL %0s (t=%0t)", name, $time); end end
    endtask
    // issue one op, check the registered result, then let the CDB take it
    task run(input [4:0] op, input [31:0] a, input [31:0] b, input [31:0] exp_d, input exp_t, input [255:0] name);
        begin
            @(negedge clk); issue_valid=1; issue_op=op; issue_src1=a; issue_src2=b; issue_tag=tg;
            @(negedge clk); issue_valid=0;
            chk(out_valid && out_tag==tg && out_data===exp_d && out_taken===exp_t, name);
            cdb_grant=1; @(negedge clk); cdb_grant=0;
            chk(!out_valid, "consumed by grant");
            tg = tg + 1;
        end
    endtask

    initial begin
        $dumpfile("tb_alu.vcd"); $dumpvars(0, tb_alu);
        repeat (2) @(negedge clk); reset_n = 1; @(negedge clk);
        chk(!out_valid && issue_ok, "reset state");

        // ---- arithmetic / logic / shift ----
        run(ADD,  32'd7, 32'd5, 32'd12, 0, "ADD");
        run(ADD,  32'hFFFF_FFFF, 32'd1, 32'd0, 0, "ADD wraps");
        run(SUB,  32'd5, 32'd7, 32'hFFFF_FFFE, 0, "SUB negative");
        run(SLL,  32'd1, 32'd31, 32'h8000_0000, 0, "SLL by 31");
        run(SLL,  32'd1, 32'd33, 32'd2, 0, "SLL uses only low 5 bits of shamt");
        run(SLT,  32'hFFFF_FFFF, 32'd1, 32'd1, 0, "SLT signed: -1 < 1");
        run(SLT,  32'd1, 32'hFFFF_FFFF, 32'd0, 0, "SLT signed: 1 < -1 false");
        run(SLTU, 32'hFFFF_FFFF, 32'd1, 32'd0, 0, "SLTU unsigned: big < 1 false");
        run(SLTU, 32'd1, 32'hFFFF_FFFF, 32'd1, 0, "SLTU unsigned: 1 < big");
        run(XOR,  32'hF0F0_F0F0, 32'hFF00_FF00, 32'h0FF0_0FF0, 0, "XOR");
        run(SRL,  32'h8000_0000, 32'd4, 32'h0800_0000, 0, "SRL logical");
        run(SRA,  32'h8000_0000, 32'd4, 32'hF800_0000, 0, "SRA arithmetic");
        run(SRA,  32'h4000_0000, 32'd4, 32'h0400_0000, 0, "SRA positive");
        run(OR,   32'hF0F0_0000, 32'h0000_0F0F, 32'hF0F0_0F0F, 0, "OR");
        run(AND,  32'hFFFF_0000, 32'h0F0F_0F0F, 32'h0F0F_0000, 0, "AND");
        run(ADD,  32'd0, 32'h1234_5000, 32'h1234_5000, 0, "LUI as ADD with src1 = 0");

        // ---- branches: data is 0, taken carries the answer ----
        run(BEQ,  32'd9, 32'd9, 32'd0, 1, "BEQ taken");
        run(BEQ,  32'd9, 32'd8, 32'd0, 0, "BEQ not taken");
        run(BNE,  32'd9, 32'd8, 32'd0, 1, "BNE taken");
        run(BNE,  32'd9, 32'd9, 32'd0, 0, "BNE not taken");
        run(BLT,  32'hFFFF_FFFF, 32'd1, 32'd0, 1, "BLT signed: -1 < 1");
        run(BLT,  32'd1, 32'hFFFF_FFFF, 32'd0, 0, "BLT signed: 1 < -1 false");
        run(BGE,  32'd1, 32'hFFFF_FFFF, 32'd0, 1, "BGE signed: 1 >= -1");
        run(BGE,  32'hFFFF_FFFF, 32'd1, 32'd0, 0, "BGE signed: -1 >= 1 false");
        run(BGE,  32'd5, 32'd5, 32'd0, 1, "BGE equal");
        run(BLTU, 32'd1, 32'hFFFF_FFFF, 32'd0, 1, "BLTU: 1 < big");
        run(BLTU, 32'hFFFF_FFFF, 32'd1, 32'd0, 0, "BLTU: big < 1 false");
        run(BGEU, 32'hFFFF_FFFF, 32'd1, 32'd0, 1, "BGEU: big >= 1");
        run(BGEU, 32'd1, 32'hFFFF_FFFF, 32'd0, 0, "BGEU: 1 >= big false");

        // ---- back-pressure: result not granted must be HELD and new work refused ----
        @(negedge clk); issue_valid=1; issue_op=ADD; issue_src1=32'd100; issue_src2=32'd1; issue_tag=4'd9;
        @(negedge clk); issue_valid=0;
        chk(out_valid && out_tag==9 && out_data==101, "held: result present");
        chk(!issue_ok, "held: issue_ok low while register full and not granted");
        // offer another instruction anyway: it must be ignored
        issue_valid=1; issue_op=ADD; issue_src1=32'd1; issue_src2=32'd1; issue_tag=4'd10;
        repeat (3) @(negedge clk);
        issue_valid=0;
        chk(out_valid && out_tag==9 && out_data==101, "held: first result unchanged after 3 cycles");

        // ---- grant and new issue in the same cycle: register is replaced ----
        cdb_grant=1; #1; chk(issue_ok, "issue_ok high when granted");
        issue_valid=1; issue_op=SUB; issue_src1=32'd50; issue_src2=32'd8; issue_tag=4'd11;
        @(negedge clk); cdb_grant=0; issue_valid=0;
        chk(out_valid && out_tag==11 && out_data==42, "grant+issue same cycle: replaced");
        cdb_grant=1; @(negedge clk); cdb_grant=0;

        // ---- flush drops a pending result (even if it is also being offered new work) ----
        @(negedge clk); issue_valid=1; issue_op=ADD; issue_src1=1; issue_src2=2; issue_tag=4'd12;
        @(negedge clk); issue_valid=0; chk(out_valid, "pending before flush");
        flush_valid=1; @(negedge clk); flush_valid=0;
        chk(!out_valid && issue_ok, "flush clears the result");

        // ---- async reset ----
        @(negedge clk); issue_valid=1; issue_op=ADD; issue_src1=1; issue_src2=2; issue_tag=4'd13;
        @(negedge clk); issue_valid=0; chk(out_valid, "pending before reset");
        #2 reset_n = 0; #1; chk(!out_valid, "async reset clears");
        #2 reset_n = 1;

        $display("%0d checks, %0d errors -> %0s", checks, errors, errors==0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule
