// tb_cdb.v - self-checking testbench for cdb.v
// Exhaustive: every combination of the 5 requests x flush x alu-taken values (256 vectors),
// compared with a priority model written independently of the DUT.
// run: iverilog -g2005 -o sim tb_cdb.v cdb.v && vvp sim
`timescale 1ns/1ps
module tb_cdb;
    reg flush_valid = 0;
    reg alu0_req = 0, alu1_req = 0, mul_req = 0, div_req = 0, ld_req = 0;
    reg alu0_taken = 0, alu1_taken = 0;
    // every unit always presents distinct, non-zero tag/data, requesting or not,
    // so that any leak from a non-winner shows up as a wrong value on the bus
    wire [3:0]  alu0_tag = 4'd1, alu1_tag = 4'd2, mul_tag = 4'd3, div_tag = 4'd4, ld_tag = 4'd5;
    wire [31:0] alu0_data = 32'hA0A0_A0A0, alu1_data = 32'hA1A1_A1A1, mul_data = 32'h3333_3333,
                div_data = 32'hD1D1_D1D1, ld_data = 32'h1D1D_1D1D;
    wire alu0_grant, alu1_grant, mul_grant, div_grant, ld_grant, cdb_valid, cdb_taken;
    wire [3:0] cdb_tag; wire [31:0] cdb_data;

    cdb dut (.flush_valid(flush_valid),
        .alu0_req(alu0_req), .alu0_tag(alu0_tag), .alu0_data(alu0_data), .alu0_taken(alu0_taken),
        .alu1_req(alu1_req), .alu1_tag(alu1_tag), .alu1_data(alu1_data), .alu1_taken(alu1_taken),
        .mul_req(mul_req), .mul_tag(mul_tag), .mul_data(mul_data),
        .div_req(div_req), .div_tag(div_tag), .div_data(div_data),
        .ld_req(ld_req), .ld_tag(ld_tag), .ld_data(ld_data),
        .alu0_grant(alu0_grant), .alu1_grant(alu1_grant), .mul_grant(mul_grant),
        .div_grant(div_grant), .ld_grant(ld_grant),
        .cdb_valid(cdb_valid), .cdb_tag(cdb_tag), .cdb_data(cdb_data), .cdb_taken(cdb_taken));

    integer errors = 0, checks = 0, v;
    // model
    reg [4:0] exp_grant;        // {mul, div, ld, alu1, alu0}
    reg [3:0] exp_tag; reg [31:0] exp_data; reg exp_taken, exp_valid;
    task model;
        begin
            exp_grant = 0; exp_tag = 0; exp_data = 0; exp_taken = 0; exp_valid = 0;
            if (!flush_valid) begin
                if      (mul_req)  begin exp_grant[4]=1; exp_tag=mul_tag;  exp_data=mul_data;  end
                else if (div_req)  begin exp_grant[3]=1; exp_tag=div_tag;  exp_data=div_data;  end
                else if (ld_req)   begin exp_grant[2]=1; exp_tag=ld_tag;   exp_data=ld_data;   end
                else if (alu1_req) begin exp_grant[1]=1; exp_tag=alu1_tag; exp_data=alu1_data; exp_taken=alu1_taken; end
                else if (alu0_req) begin exp_grant[0]=1; exp_tag=alu0_tag; exp_data=alu0_data; exp_taken=alu0_taken; end
                exp_valid = |exp_grant;
            end
        end
    endtask
    task check_vector;
        begin
            model; #1;
            checks = checks + 1;
            if ({mul_grant, div_grant, ld_grant, alu1_grant, alu0_grant} !== exp_grant ||
                cdb_valid !== exp_valid || cdb_tag !== exp_tag || cdb_data !== exp_data ||
                cdb_taken !== exp_taken) begin
                errors = errors + 1;
                $display("FAIL flush=%b req{mul,div,ld,a1,a0}=%b%b%b%b%b t{a1,a0}=%b%b : grant=%b%b%b%b%b valid=%b tag=%h data=%h taken=%b  (expected grant=%b valid=%b tag=%h data=%h taken=%b)",
                    flush_valid, mul_req, div_req, ld_req, alu1_req, alu0_req, alu1_taken, alu0_taken,
                    mul_grant, div_grant, ld_grant, alu1_grant, alu0_grant, cdb_valid, cdb_tag, cdb_data, cdb_taken,
                    exp_grant, exp_valid, exp_tag, exp_data, exp_taken);
            end
        end
    endtask

    initial begin
        $dumpfile("tb_cdb.vcd"); $dumpvars(0, tb_cdb);
        // exhaustive: 5 requests x 2 taken bits x flush = 256 vectors
        for (v = 0; v < 256; v = v + 1) begin
            {flush_valid, alu1_taken, alu0_taken, mul_req, div_req, ld_req, alu1_req, alu0_req} = v[7:0];
            #4 check_vector;
        end
        // a few directed reminders of the sharp edges
        {flush_valid, mul_req, div_req, ld_req, alu1_req, alu0_req} = 6'b0_00001; alu0_taken = 1; alu1_taken = 1; #4;
        checks = checks + 1;
        if (!(alu0_grant && !alu1_grant && cdb_taken && cdb_tag==1)) begin errors=errors+1; $display("FAIL alu0 alone with taken"); end
        {flush_valid, mul_req, div_req, ld_req, alu1_req, alu0_req} = 6'b0_10011; #4;   // mul wins; alu taken=1 must not leak
        checks = checks + 1;
        if (!(mul_grant && !cdb_taken && cdb_data==32'h3333_3333)) begin errors=errors+1; $display("FAIL taken leaked from a losing ALU"); end
        {flush_valid, mul_req, div_req, ld_req, alu1_req, alu0_req} = 6'b1_11111; #4;   // flush with everything requesting
        checks = checks + 1;
        if (!(!cdb_valid && cdb_data==0 && cdb_tag==0 && !(mul_grant|div_grant|ld_grant|alu1_grant|alu0_grant))) begin errors=errors+1; $display("FAIL flush must silence the bus"); end
        $display("%0d checks, %0d errors -> %0s", checks, errors, errors==0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule
