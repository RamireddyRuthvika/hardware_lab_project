// tb_ifetch.v - self-checking testbench for ifetch.v
// run: iverilog -g2005 -o sim tb_ifetch.v ifetch.v && vvp sim
//
// The testbench contains its own tiny imem (1-cycle synchronous read, word w holds 32'hC0DE_0000 | w)
// and plays the part of id_stage: it pops the queue head and sometimes asks for a jump / a flush.
// A monitor watches every clock edge and checks these rules:
//   * every instruction that is popped has the pc the stream should have (pc+4 after the last one,
//     or the target of the latest redirect): nothing lost, nothing repeated, nothing stale
//   * iq_instr belongs to iq_pc, iq_exc is 1 exactly for a pc that is outside imem or misaligned
//   * an unpopped queue head does not change
//   * the cycle after a redirect the queue is empty and imem_addr is the target (flush beats jump)
`timescale 1ns/1ps
module tb_ifetch;
    reg clk = 0;
    always #5 clk = ~clk;

    reg         reset_n = 0;
    reg         flush_valid = 0, jump_valid = 0, iq_pop = 0;
    reg  [31:0] flush_pc = 32'hDEAD_BEE0, jump_pc = 32'hDEAD_BEE4;
    reg  [31:0] imem_rdata;
    wire [31:0] imem_addr, iq_instr, iq_pc;
    wire        iq_valid, iq_exc, iq_full;

    ifetch dut (.clk(clk), .reset_n(reset_n), .flush_valid(flush_valid), .flush_pc(flush_pc),
                .jump_valid(jump_valid), .jump_pc(jump_pc), .iq_pop(iq_pop), .imem_rdata(imem_rdata),
                .imem_addr(imem_addr), .iq_valid(iq_valid), .iq_instr(iq_instr), .iq_pc(iq_pc),
                .iq_exc(iq_exc), .iq_full(iq_full));

    // ---- the test imem ----
    function [31:0] rom(input [9:0] w); rom = 32'hC0DE_0000 | w; endfunction
    always @(posedge clk) imem_rdata <= rom(imem_addr[11:2]);

    integer errors = 0, checks = 0;
    task chk(input cond, input [639:0] name);
        begin checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors <= 25) $display("FAIL %0s (t=%0t)", name, $time); end end
    endtask

    // ---- the id_stage stand-in: pop policy, chosen per test phase, applied at the falling edge ----
    //  0 never   1 whenever the queue head is valid   2 half of the valid cycles
    //  3 EVERY cycle (also when the queue is empty: a pop of nothing must be ignored)   4 random, also when empty
    integer pop_mode = 0;
    // random redirects (per mille, per cycle) when rnd_en = 1
    reg     rnd_en = 0;
    integer flush_rate = 0, jump_rate = 0;
    reg  [31:0] rt;

    function [31:0] rtarget(input integer dummy);
        integer r;
        begin
            r = {$random} % 24;
            if      (r == 0) rtarget = 32'h0000_0FF8 + (({$random} % 3) * 4);       // runs over the 4 KB limit
            else if (r == 1) rtarget = ((({$random} % 256) << 2) | (1 + ({$random} % 3)));    // misaligned (bit 0 and/or bit 1 set)
            else if (r == 2) rtarget = 32'h0001_0000 + (({$random} % 16) << 2);      // far outside imem
            else             rtarget = (({$random} % 256) << 2);
        end
    endfunction

    always @(negedge clk) begin
        case (pop_mode)
            0: iq_pop <= 1'b0;
            1: iq_pop <= iq_valid;
            2: iq_pop <= iq_valid & $random;
            3: iq_pop <= 1'b1;
            default: iq_pop <= $random;
        endcase
        if (rnd_en) begin
            flush_valid <= ({$random} % 1000) < flush_rate;
            jump_valid  <= ({$random} % 1000) < jump_rate;
            flush_pc    <= rtarget(0);
            jump_pc     <= rtarget(0);
        end
    end

    // ---- directed redirects (used with rnd_en = 0): one-cycle pulse, then garbage on the pc inputs ----
    task do_flush(input [31:0] t);
        begin flush_valid = 1; flush_pc = t; @(negedge clk); flush_valid = 0; flush_pc = 32'hDEAD_BEE0; end
    endtask
    task do_jump(input [31:0] t);
        begin jump_valid = 1; jump_pc = t; @(negedge clk); jump_valid = 0; jump_pc = 32'hDEAD_BEE4; end
    endtask
    task do_both(input [31:0] tf, input [31:0] tj);
        begin flush_valid = 1; flush_pc = tf; jump_valid = 1; jump_pc = tj; @(negedge clk);
              flush_valid = 0; jump_valid = 0; flush_pc = 32'hDEAD_BEE0; jump_pc = 32'hDEAD_BEE4; end
    endtask
    task run(input integer n); begin repeat (n) @(negedge clk); end endtask

    // ---- the monitor ----
    reg  [31:0] exp_pc = 0;
    integer     popped = 0, saw_exc = 0, saw_valid = 0;
    reg         p_valid = 0, p_pop = 0, p_redir = 0, p_arm = 0;
    reg  [31:0] p_instr, p_pc, p_target;
    reg         p_exc;
    reg         mon_en = 0;

    always @(posedge clk) if (reset_n && mon_en) begin
        if (iq_valid) saw_valid = saw_valid + 1;
        // the head must not change unless it was popped or the queue was cleared
        if (p_arm && p_valid && !p_pop && !p_redir) begin
            chk(iq_valid === 1'b1, "queue head disappeared without a pop");
            chk(iq_instr === p_instr && iq_pc === p_pc && iq_exc === p_exc, "queue head changed without a pop");
        end
        // the cycle after a redirect
        if (p_arm && p_redir) begin
            chk(iq_valid === 1'b0, "queue not empty in the cycle after a redirect");
            chk(imem_addr === p_target, "imem_addr is not the redirect target in the next cycle");
        end
        // consistency of whatever is at the head
        if (iq_valid) begin
            chk(iq_instr === rom(iq_pc[11:2]), "iq_instr does not belong to iq_pc (alignment)");
            chk(iq_exc === ((|iq_pc[31:12]) | (|iq_pc[1:0])), "iq_exc wrong for this pc");
            if (iq_exc === 1'b1) saw_exc = saw_exc + 1;
        end
        // consumed instruction: must be exactly the next one of the stream
        if (iq_pop && iq_valid) begin
            chk(iq_pc === exp_pc, "popped pc is not the expected next pc (lost / repeated / stale)");
            exp_pc = iq_pc + 32'd4;
            popped = popped + 1;
        end
        // a redirect in this cycle changes the stream from the next entry on
        if (flush_valid)     exp_pc = flush_pc;
        else if (jump_valid) exp_pc = jump_pc;
        p_valid <= iq_valid; p_pop <= iq_pop & iq_valid; p_redir <= flush_valid | jump_valid;
        p_instr <= iq_instr; p_pc <= iq_pc; p_exc <= iq_exc;
        p_target <= flush_valid ? flush_pc : jump_pc;
        p_arm <= 1;
    end

    task monitor_restart; begin exp_pc = 0; p_arm = 0; popped = 0; end endtask

    integer i, o, base_popped;
    initial begin
        $dumpfile("tb_ifetch.vcd"); $dumpvars(0, tb_ifetch);
        // ---------------- reset ----------------
        #12;
        chk(imem_addr === 32'h0, "reset: pc = 0");
        chk(iq_valid === 1'b0 && iq_full === 1'b0, "reset: queue empty");
        run(2); reset_n = 1; mon_en = 1; monitor_restart;

        // ---------------- streaming, no stalls ----------------
        pop_mode = 1;
        run(2);
        chk(iq_valid === 1'b1 && iq_pc === 32'h0, "first instruction is at the queue head 2 cycles after reset is released");
        run(1);
        base_popped = popped;
        run(60);
        chk(popped - base_popped >= 58, "full speed: one instruction per cycle");

        // ---------------- timing after a redirect (nobody pops, so the entries stay visible) ----------------
        pop_mode = 0;
        do_flush(32'h140);
        chk(iq_valid === 1'b0 && imem_addr === 32'h140, "cycle after a flush: queue empty, pc = target");
        run(1); chk(iq_valid === 1'b0, "2nd cycle after a flush: instruction still coming out of imem");
        run(1); chk(iq_valid === 1'b1 && iq_pc === 32'h140 && iq_full === 1'b0, "3rd cycle after a flush: target instruction is the queue head");
        run(1); chk(iq_full === 1'b0, "2 entries: not full");
        run(1); chk(iq_full === 1'b0, "3 entries: not full");
        run(1); chk(iq_full === 1'b1, "4 entries: full");
        do_jump(32'h180);
        chk(iq_valid === 1'b0 && imem_addr === 32'h180, "cycle after a jump: queue empty, pc = target");
        run(2); chk(iq_valid === 1'b1 && iq_pc === 32'h180, "3rd cycle after a jump: target instruction is the queue head");
        pop_mode = 1; run(6);

        // ---------------- redirects at every phase of the pipeline, popping all the time ----------------
        for (o = 0; o < 8; o = o + 1) begin
            run(o); do_flush(32'h100 + o * 32'h40);
            run(8);
        end
        for (o = 0; o < 8; o = o + 1) begin
            run(o); do_jump(32'h200 + o * 32'h40);
            run(8);
        end
        do_both(32'h300, 32'h400);                  // flush beats jump
        run(8);
        do_both(32'h500, 32'h600);
        run(2);
        do_both(32'h700, 32'h800);                  // two cycles in a row
        run(8);
        do_flush(32'h900); do_jump(32'hA00); do_flush(32'hB00); run(8);   // back-to-back redirects

        // ---------------- back-pressure: nobody pops, the queue fills ----------------
        do_flush(32'h0); run(1);
        pop_mode = 0;
        run(30);
        chk(iq_full === 1'b1, "queue is full after 30 cycles without a pop");
        chk(iq_valid === 1'b1 && iq_pc === 32'h0, "full queue: head is still the first instruction");
        chk(imem_addr === 32'h10, "full queue holds exactly 4 instructions and the pc waits at 0x10");
        pop_mode = 1;
        run(30);                                    // monitor: stream continues 0x0, 0x4, ... without a gap
        chk(iq_full === 1'b0, "queue drains and refills but is not stuck full when popping every cycle");

        // ---------------- redirect while the queue is full (and stalled) ----------------
        pop_mode = 0; run(30);
        chk(iq_full === 1'b1, "full again");
        do_jump(32'h80);
        chk(iq_valid === 1'b0 && iq_full === 1'b0, "jump empties the full queue");
        run(8);
        chk(iq_valid === 1'b1 && iq_pc === 32'h80, "fetch restarts from the jump target after a stall");
        pop_mode = 1; run(10);
        pop_mode = 0; run(30);
        do_flush(32'h40);
        run(8);
        chk(iq_valid === 1'b1 && iq_pc === 32'h40, "fetch restarts from the flush target after a stall");
        pop_mode = 1; run(10);

        // ---------------- exceptions: pc outside imem / misaligned ----------------
        saw_exc = 0;
        do_jump(32'h0FF8); run(12);                 // 0xFF8, 0xFFC fine, then 0x1000, 0x1004 ... flagged
        chk(saw_exc >= 3, "fetch exception seen for pc >= 0x1000");
        saw_exc = 0;
        do_flush(32'h0000_0102); run(8);
        chk(saw_exc >= 3, "fetch exception seen for a misaligned pc");
        saw_exc = 0;
        do_jump(32'h0000_0201); run(8);
        chk(saw_exc >= 3, "fetch exception seen for a pc with bit 0 set");
        do_jump(32'h40); run(10);                   // back to a good pc: flag must be gone (monitor checks)

        // ---------------- popping when the queue is empty must do nothing ----------------
        pop_mode = 3;
        do_flush(32'h20); run(12);
        do_jump(32'h60);  run(12);
        pop_mode = 4; run(100);

        // ---------------- reset in the middle of operation (asynchronous) ----------------
        pop_mode = 0; run(10);
        @(posedge clk); #2 reset_n = 0; #1;
        chk(imem_addr === 32'h0, "async reset: pc = 0 at once");
        chk(iq_valid === 1'b0 && iq_full === 1'b0, "async reset: queue empty at once");
        @(negedge clk); @(negedge clk); reset_n = 1; monitor_restart; mon_en = 1;
        pop_mode = 1; run(20);
        chk(popped >= 15, "runs again after reset");

        // ---------------- random phases ----------------
        rnd_en = 1;
        for (i = 0; i < 6; i = i + 1) begin
            case (i)
                0: begin pop_mode = 2; flush_rate = 20;  jump_rate = 50;  end   // typical
                1: begin pop_mode = 1; flush_rate = 5;   jump_rate = 200; end   // jump storm
                2: begin pop_mode = 2; flush_rate = 100; jump_rate = 100; end   // redirects everywhere
                3: begin pop_mode = 4; flush_rate = 30;  jump_rate = 30;  end   // spurious pops
                4: begin pop_mode = 0; flush_rate = 8;   jump_rate = 8;   end   // mostly full queue
                default: begin pop_mode = 2; flush_rate = 0; jump_rate = 0; end // pure back-pressure
            endcase
            run(5000);
        end
        rnd_en = 0; flush_valid = 0; jump_valid = 0;
        pop_mode = 1; run(10);
        chk(saw_valid > 1000 && popped > 1000, "random phases really ran");

        $display("%0d checks, %0d errors -> %0s", checks, errors, errors == 0 ? "PASS" : "FAIL");
        $finish;
    end
    initial begin #8000 $dumpoff; end                 // waveform of the first 800 cycles only
    initial begin #200_000_000; $display("TIMEOUT"); $finish; end
endmodule
