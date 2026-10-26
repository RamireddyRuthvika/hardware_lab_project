// tb_cdb_age.v - self-checking testbench for cdb.v with AGE = 1 (the oldest finished instruction wins the bus)
// run: iverilog -g2005 -o sim tb_cdb_age.v ../rtl/cdb.v && vvp sim
// Every combination of the 5 request lines x every ROB head (16) is tried with many random sets of DIFFERENT tags (simultaneous
// requests always belong to different ROB entries), random data / taken bits, and with flush_valid on and off.
// Checked: exactly one grant when there is a request and no flush (none during a flush), it goes to the request whose tag is
// closest behind the ROB head (age = tag - head modulo 16, smallest = oldest), and the bus shows that unit's tag, data and taken bit
// (taken only from an ALU) and is all zero when nothing is granted.
`timescale 1ns/1ps
module tb_cdb_age;
    reg        flush_valid = 0;
    reg  [3:0] head_tag = 0;
    reg        alu0_req = 0, alu1_req = 0, mul_req = 0, div_req = 0, ld_req = 0;
    reg  [3:0] alu0_tag = 0, alu1_tag = 0, mul_tag = 0, div_tag = 0, ld_tag = 0;
    reg [31:0] alu0_data = 0, alu1_data = 0, mul_data = 0, div_data = 0, ld_data = 0;
    reg        alu0_taken = 0, alu1_taken = 0;
    wire       alu0_grant, alu1_grant, mul_grant, div_grant, ld_grant, cdb_valid, cdb_taken;
    wire [3:0] cdb_tag; wire [31:0] cdb_data;

    cdb #(.AGE(1)) dut (.flush_valid(flush_valid), .head_tag(head_tag),
        .alu0_req(alu0_req), .alu0_tag(alu0_tag), .alu0_data(alu0_data), .alu0_taken(alu0_taken),
        .alu1_req(alu1_req), .alu1_tag(alu1_tag), .alu1_data(alu1_data), .alu1_taken(alu1_taken),
        .mul_req(mul_req), .mul_tag(mul_tag), .mul_data(mul_data), .div_req(div_req), .div_tag(div_tag), .div_data(div_data),
        .ld_req(ld_req), .ld_tag(ld_tag), .ld_data(ld_data),
        .alu0_grant(alu0_grant), .alu1_grant(alu1_grant), .mul_grant(mul_grant), .div_grant(div_grant), .ld_grant(ld_grant),
        .cdb_valid(cdb_valid), .cdb_tag(cdb_tag), .cdb_data(cdb_data), .cdb_taken(cdb_taken));

    integer errors = 0, checks = 0;
    task chk(input cond, input [639:0] name);
        begin checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors <= 20) $display("FAIL %0s (t=%0t)", name, $time); end end
    endtask

    integer mask, h, n, k, f, w, best_age, age;
    reg [3:0] t [0:4];                  // 0 mul, 1 div, 2 ld, 3 alu1, 4 alu0
    reg [4:0] req;
    reg [4:0] exp_grant;
    reg [31:0] exp_data; reg [3:0] exp_tag; reg exp_taken;
    reg ok;
    initial begin
        for (mask = 0; mask < 32; mask = mask + 1)
          for (h = 0; h < 16; h = h + 1)
            for (n = 0; n < 150; n = n + 1)
              for (f = 0; f < 2; f = f + 1) begin
                // distinct random tags
                for (k = 0; k < 5; k = k + 1) begin
                    ok = 0;
                    while (!ok) begin
                        t[k] = $random; ok = 1;
                        for (w = 0; w < k; w = w + 1) if (t[w] == t[k]) ok = 0;
                    end
                end
                req = mask[4:0];
                {mul_req, div_req, ld_req, alu1_req, alu0_req} = req;
                mul_tag = t[0]; div_tag = t[1]; ld_tag = t[2]; alu1_tag = t[3]; alu0_tag = t[4];
                mul_data = $random; div_data = $random; ld_data = $random; alu1_data = $random; alu0_data = $random;
                alu0_taken = $random; alu1_taken = $random;
                head_tag = h; flush_valid = f;
                #2;
                // expected winner
                exp_grant = 5'b0; best_age = 99;
                for (k = 0; k < 5; k = k + 1)
                    if (req[4 - k]) begin
                        age = (t[k] - h) & 15;
                        if (age < best_age) begin best_age = age; exp_grant = 5'b0; exp_grant[4 - k] = 1'b1; end
                    end
                if (f) exp_grant = 5'b0;
                exp_data = 0; exp_tag = 0; exp_taken = 0;
                if (exp_grant[4]) begin exp_data = mul_data;  exp_tag = mul_tag; end
                if (exp_grant[3]) begin exp_data = div_data;  exp_tag = div_tag; end
                if (exp_grant[2]) begin exp_data = ld_data;   exp_tag = ld_tag; end
                if (exp_grant[1]) begin exp_data = alu1_data; exp_tag = alu1_tag; exp_taken = alu1_taken; end
                if (exp_grant[0]) begin exp_data = alu0_data; exp_tag = alu0_tag; exp_taken = alu0_taken; end
                chk({mul_grant, div_grant, ld_grant, alu1_grant, alu0_grant} === exp_grant, "grant vector (oldest request wins, none during flush)");
                chk(cdb_valid === (|exp_grant), "cdb_valid");
                chk(cdb_tag === exp_tag, "cdb_tag shows the winner's tag, zero without a grant");
                chk(cdb_data === exp_data, "cdb_data shows the winner's data, zero without a grant");
                chk(cdb_taken === exp_taken, "cdb_taken only from a winning ALU");
              end
        $display("tb_cdb_age: %0d checks, %0d errors  -> %0s", checks, errors, errors == 0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule
