// tb_regfile.v - self-checking testbench for regfile.v
// run: iverilog -g2005 -o sim tb_regfile.v regfile.v && vvp sim
`timescale 1ns/1ps
module tb_regfile;
    reg clk = 0; reg [4:0] rs1_idx = 0, rs2_idx = 0; wire [31:0] rf_rdata1, rf_rdata2;
    reg rf_we = 0; reg [4:0] rf_waddr = 0; reg [31:0] rf_wdata = 0;
    regfile dut (.clk(clk), .rs1_idx(rs1_idx), .rs2_idx(rs2_idx), .rf_rdata1(rf_rdata1),
                 .rf_rdata2(rf_rdata2), .rf_we(rf_we), .rf_waddr(rf_waddr), .rf_wdata(rf_wdata));
    always #5 clk = ~clk;
    integer errors = 0, checks = 0, i;
    task chk(input cond, input [255:0] name);
        begin checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL %0s (t=%0t)", name, $time); end end
    endtask
    task write(input [4:0] a, input [31:0] d);
        begin @(negedge clk); rf_we=1; rf_waddr=a; rf_wdata=d; @(negedge clk); rf_we=0; end
    endtask
    initial begin
        $dumpfile("tb_regfile.vcd"); $dumpvars(0, tb_regfile);
        // 1. power-up: everything reads 0 (no X)
        for (i = 0; i < 32; i = i + 1) begin
            rs1_idx = i; rs2_idx = 31 - i; #1;
            chk(rf_rdata1 === 32'd0 && rf_rdata2 === 32'd0, "power-up zero");
        end
        // 2. write then read through both ports
        write(5'd5, 32'hDEAD_BEEF); write(5'd31, 32'h1234_5678);
        rs1_idx = 5; rs2_idx = 31; #1;
        chk(rf_rdata1 == 32'hDEAD_BEEF && rf_rdata2 == 32'h1234_5678, "write/read both ports");
        rs1_idx = 31; rs2_idx = 5; #1;
        chk(rf_rdata1 == 32'h1234_5678 && rf_rdata2 == 32'hDEAD_BEEF, "ports swap");
        // 3. other registers untouched
        rs1_idx = 6; rs2_idx = 30; #1;
        chk(rf_rdata1 == 0 && rf_rdata2 == 0, "neighbours untouched");
        // 4. x0 stays 0 after an attempted write
        write(5'd0, 32'hFFFF_FFFF);
        rs1_idx = 0; rs2_idx = 0; #1;
        chk(rf_rdata1 == 0 && rf_rdata2 == 0, "x0 write ignored");
        // 5. rf_we = 0 must not write
        @(negedge clk); rf_we = 0; rf_waddr = 5'd7; rf_wdata = 32'h7777; @(negedge clk);
        rs1_idx = 7; #1; chk(rf_rdata1 == 0, "no write when rf_we=0");
        // 6. overwrite
        write(5'd5, 32'hA5A5_A5A5); rs1_idx = 5; #1;
        chk(rf_rdata1 == 32'hA5A5_A5A5, "overwrite");
        // 7. read during write returns the OLD value (no bypass), new value after the edge
        @(negedge clk); rf_we = 1; rf_waddr = 5'd9; rf_wdata = 32'h9999_9999; rs1_idx = 9; #1;
        chk(rf_rdata1 == 0, "same-cycle read sees old value");
        @(negedge clk); rf_we = 0; #1;
        chk(rf_rdata1 == 32'h9999_9999, "new value after the edge");
        // 8. write every register, read back all
        for (i = 1; i < 32; i = i + 1) write(i[4:0], 32'h1000 + i);
        for (i = 1; i < 32; i = i + 1) begin rs1_idx = i; #1; chk(rf_rdata1 == 32'h1000 + i, "all registers"); end
        $display("%0d checks, %0d errors -> %0s", checks, errors, errors==0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule
