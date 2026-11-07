// tb_commit.v - self-checking testbench for commit.v (combinational: drive, wait, check)
// run: iverilog -g2005 -o sim tb_commit.v commit.v && vvp sim

`timescale 1ns/1ps
module tb_commit;
    reg head_valid = 0; reg [3:0] head_tag = 0; reg [1:0] head_type = 0; reg [4:0] head_rd = 0;
    reg [31:0] head_value = 0, head_target = 0; reg head_taken = 0, head_exc = 0, head_pred = 0;
    wire rob_pop, rf_we, rat_clr_en, st_commit, flush_valid, core_halt, dbg_commit_valid;
    wire [4:0] rf_waddr, rat_clr_rd; wire [31:0] rf_wdata, flush_pc; wire [3:0] rat_clr_tag;

    commit dut (
        .head_valid(head_valid), .head_tag(head_tag), .head_type(head_type), .head_rd(head_rd),
        .head_value(head_value), .head_target(head_target), .head_pred(head_pred), .head_taken(head_taken), .head_exc(head_exc),
        .rob_pop(rob_pop), .rf_we(rf_we), .rf_waddr(rf_waddr), .rf_wdata(rf_wdata),
        .rat_clr_en(rat_clr_en), .rat_clr_rd(rat_clr_rd), .rat_clr_tag(rat_clr_tag),
        .st_commit(st_commit), .flush_valid(flush_valid), .flush_pc(flush_pc),
        .core_halt(core_halt), .dbg_commit_valid(dbg_commit_valid));

    integer errors = 0, checks = 0;
    task chk(input cond, input [255:0] name);
        begin checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL %0s (t=%0t)", name, $time); end end
    endtask
    task drive(input v, input [3:0] tag, input [1:0] ty, input [4:0] rd, input [31:0] val,
               input [31:0] tgt, input tk, input ex);
        begin head_valid=v; head_tag=tag; head_type=ty; head_rd=rd; head_value=val;
              head_target=tgt; head_taken=tk; head_exc=ex; #1; end
    endtask
    
    // "nothing happens" check: every action output low
    task quiet(input [255:0] name);
        begin chk(!rf_we && !rat_clr_en && !st_commit && !flush_valid && !core_halt && !dbg_commit_valid, name); end
    endtask

    initial begin
        $dumpfile("tb_commit.vcd"); $dumpvars(0, tb_commit);
        // 1. no head: nothing at all
        drive(0, 4'd3, 2'd0, 5'd5, 32'h1234, 32'h40, 1, 0);
        chk(!rob_pop, "idle: no pop"); quiet("idle: quiet");

        // 2. REG retire
        drive(1, 4'd7, 2'd0, 5'd9, 32'hCAFE_F00D, 32'd0, 0, 0);
        chk(rob_pop, "reg: pop");
        chk(rf_we && rf_waddr==9 && rf_wdata==32'hCAFE_F00D, "reg: regfile write");
        chk(rat_clr_en && rat_clr_rd==9 && rat_clr_tag==7, "reg: rat clear with own tag");
        chk(!st_commit && !flush_valid && !core_halt, "reg: no store/flush/halt");
        chk(dbg_commit_valid, "reg: trace strobe");

        // 3. STORE retire
        drive(1, 4'd2, 2'd1, 5'd0, 32'd0, 32'd0, 0, 0);
        chk(rob_pop && st_commit, "store: pop + st_commit");
        chk(!rf_we && !rat_clr_en && !flush_valid, "store: no reg write / rat clear / flush");
        chk(dbg_commit_valid, "store: trace strobe");

        // 4. BRANCH taken -> flush to target
        drive(1, 4'd4, 2'd2, 5'd0, 32'd0, 32'h0000_0100, 1, 0);
        chk(rob_pop && flush_valid && flush_pc==32'h100, "branch taken: flush to target");
        chk(!rf_we && !rat_clr_en && !st_commit, "branch taken: nothing else");
        chk(dbg_commit_valid, "branch taken: trace strobe");

        // 5. BRANCH not taken -> just retires
        drive(1, 4'd4, 2'd2, 5'd0, 32'd0, 32'h0000_0100, 0, 0);
        chk(rob_pop && !flush_valid, "branch not taken: no flush");
        chk(!rf_we && !rat_clr_en && !st_commit, "branch not taken: nothing else");
        chk(dbg_commit_valid, "branch not taken: trace strobe");

        // 6. NONE retires with no effect
        drive(1, 4'd1, 2'd3, 5'd0, 32'd0, 32'd0, 0, 0);
        chk(rob_pop, "none: pop");
        chk(!rf_we && !rat_clr_en && !st_commit && !flush_valid && !core_halt, "none: no effect");
        chk(dbg_commit_valid, "none: trace strobe");

        // 7. exception: halt, and NOTHING architectural, whatever the type
        drive(1, 4'd6, 2'd3, 5'd0, 32'd0, 32'd0, 0, 1);
        chk(core_halt, "exc: halt");
        chk(!rf_we && !rat_clr_en && !st_commit && !flush_valid && !dbg_commit_valid, "exc(NONE): no effect");
        drive(1, 4'd6, 2'd0, 5'd4, 32'hBAD0_BAD0, 32'd0, 0, 1);
        chk(core_halt && !rf_we && !rat_clr_en, "exc(REG): halt, no reg write, no rat clear");
        drive(1, 4'd6, 2'd1, 5'd0, 32'd0, 32'd0, 0, 1);
        chk(core_halt && !st_commit, "exc(STORE): no store");
        drive(1, 4'd6, 2'd2, 5'd0, 32'd0, 32'h200, 1, 1);
        chk(core_halt && !flush_valid, "exc(BRANCH taken): no flush");

        // 8. head_valid=0 gates everything even if fields look like an event
        drive(0, 4'd6, 2'd0, 5'd4, 32'h5555, 32'd0, 1, 1);
        chk(!rob_pop, "not valid: no pop"); quiet("not valid: all gated (incl. halt)");
        drive(0, 4'd6, 2'd2, 5'd0, 32'd0, 32'h300, 1, 0);
        quiet("not valid: no flush");

        // 9. x0 destination is passed through (regfile ignores it)
        drive(1, 4'd8, 2'd0, 5'd0, 32'h77, 32'd0, 0, 0);
        chk(rf_we && rf_waddr==0, "x0 passes through to regfile");

        // 10. prediction: a branch flushes only when its outcome differs from the prediction
        head_pred = 1;
        drive(1, 4'd4, 2'd2, 5'd0, 32'd0, 32'h0000_0200, 1, 0);
        chk(rob_pop && !flush_valid && dbg_commit_valid, "branch taken, predicted taken: no flush");
        drive(1, 4'd4, 2'd2, 5'd0, 32'd0, 32'h0000_0200, 0, 0);
        chk(rob_pop && flush_valid && flush_pc==32'h200 && dbg_commit_valid, "branch not taken, predicted taken: flush to recovery pc");
        chk(!rf_we && !rat_clr_en && !st_commit, "mispredict: nothing else");
        head_pred = 0;
        drive(1, 4'd4, 2'd2, 5'd0, 32'd0, 32'h0000_0200, 0, 0);
        chk(rob_pop && !flush_valid, "branch not taken, predicted not taken: no flush");
        drive(1, 4'd4, 2'd2, 5'd0, 32'd0, 32'h0000_0200, 1, 0);
        chk(rob_pop && flush_valid && flush_pc==32'h200, "branch taken, predicted not taken: flush");

        // 11. exhaustive: valid x type x exc x taken x pred  -> flush only for a normal mispredicted branch
        begin : exh
            integer v, ty, ex, tk, pr;
            for (v = 0; v < 2; v = v + 1) for (ty = 0; ty < 4; ty = ty + 1) for (ex = 0; ex < 2; ex = ex + 1)
              for (tk = 0; tk < 2; tk = tk + 1) for (pr = 0; pr < 2; pr = pr + 1) begin
                head_pred = pr; drive(v, 4'd5, ty[1:0], 5'd3, 32'h1234, 32'h300, tk, ex);
                chk(flush_valid === (v==1 && ex==0 && ty==2 && tk != pr), "exhaustive flush rule");
                chk(flush_pc === 32'h300, "flush_pc is head_target");
              end
        end

        $display("%0d checks, %0d errors -> %0s", checks, errors, errors==0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule
