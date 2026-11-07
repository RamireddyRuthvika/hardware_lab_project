// tb_rob.v - self-checking testbench for rob.v
// run: iverilog -g2005 -o sim tb_rob.v rob.v && vvp sim

`timescale 1ns/1ps
module tb_rob;
    reg clk = 0, reset_n = 0, flush_valid = 0;
    reg rob_alloc = 0; reg [1:0] alloc_type = 0; reg [4:0] alloc_rd = 0; reg [31:0] alloc_value = 0;
    reg alloc_ready = 0; reg [31:0] alloc_target = 0; reg alloc_exc = 0; reg alloc_pred = 0; wire head_pred;
    wire [3:0] rob_tail_tag; wire rob_full;
    reg cdb_valid = 0; reg [3:0] cdb_tag = 0; reg [31:0] cdb_data = 0; reg cdb_taken = 0;
    reg sq_done_valid = 0; reg [3:0] sq_done_tag = 0;
    reg [3:0] peek_tag1 = 0, peek_tag2 = 0; wire rob_rdy1, rob_rdy2; wire [31:0] rob_val1, rob_val2;
    wire head_valid; wire [3:0] head_tag; wire [1:0] head_type; wire [4:0] head_rd;
    wire [31:0] head_value, head_target; wire head_taken, head_exc; reg rob_pop = 0;

    rob dut (
        .clk(clk), .reset_n(reset_n), .flush_valid(flush_valid),
        .rob_alloc(rob_alloc), .alloc_type(alloc_type), .alloc_rd(alloc_rd), .alloc_value(alloc_value),
        .alloc_ready(alloc_ready), .alloc_target(alloc_target), .alloc_pred(alloc_pred), .alloc_exc(alloc_exc),
        .rob_tail_tag(rob_tail_tag), .rob_full(rob_full),
        .cdb_valid(cdb_valid), .cdb_tag(cdb_tag), .cdb_data(cdb_data), .cdb_taken(cdb_taken),
        .sq_done_valid(sq_done_valid), .sq_done_tag(sq_done_tag),
        .peek_tag1(peek_tag1), .peek_tag2(peek_tag2),
        .rob_rdy1(rob_rdy1), .rob_val1(rob_val1), .rob_rdy2(rob_rdy2), .rob_val2(rob_val2),
        .head_valid(head_valid), .head_tag(head_tag), .head_type(head_type), .head_rd(head_rd),
        .head_value(head_value), .head_target(head_target), .head_pred(head_pred), .head_taken(head_taken), .head_exc(head_exc),
        .rob_pop(rob_pop));

    always #5 clk = ~clk;
    integer errors = 0, checks = 0, i;
    task chk(input cond, input [255:0] name);
        begin checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL %0s (t=%0t)", name, $time); end end
    endtask
    
    // one operation per call; the signals are applied for exactly one clock edge
    task alloc(input [1:0] ty, input [4:0] rd, input [31:0] val, input rdy, input [31:0] tgt, input exc);
        begin @(negedge clk); rob_alloc=1; alloc_type=ty; alloc_rd=rd; alloc_value=val;
              alloc_ready=rdy; alloc_target=tgt; alloc_exc=exc; @(negedge clk); rob_alloc=0; end
    endtask
    task cdb(input [3:0] tag, input [31:0] d, input tk);
        begin @(negedge clk); cdb_valid=1; cdb_tag=tag; cdb_data=d; cdb_taken=tk;
              @(negedge clk); cdb_valid=0; end
    endtask
    task sqdone(input [3:0] tag);
        begin @(negedge clk); sq_done_valid=1; sq_done_tag=tag; @(negedge clk); sq_done_valid=0; end
    endtask
    task pop; begin @(negedge clk); rob_pop=1; @(negedge clk); rob_pop=0; end endtask
    task flush; begin @(negedge clk); flush_valid=1; @(negedge clk); flush_valid=0; end endtask

    initial begin
        $dumpfile("tb_rob.vcd"); $dumpvars(0, tb_rob);
        repeat (2) @(negedge clk); reset_n = 1; @(negedge clk);
        // 1. after reset: empty
        chk(rob_tail_tag==0 && !rob_full && !head_valid, "reset state");

        // 2. allocate three entries; tags are handed out in order
        chk(rob_tail_tag==0, "tag 0 next");
        alloc(2'd0, 5'd5, 32'd0, 1'b0, 32'd0, 1'b0);                 // 0: REG rd=5
        chk(rob_tail_tag==1, "tag 1 next");
        alloc(2'd1, 5'd0, 32'd0, 1'b0, 32'd0, 1'b0);                 // 1: STORE
        alloc(2'd2, 5'd0, 32'd0, 1'b0, 32'h0000_0100, 1'b0);         // 2: BRANCH, target 0x100
        chk(rob_tail_tag==3 && !head_valid, "three allocated, head not ready");

        // 3. results arrive out of order; head must wait for the oldest
        sqdone(4'd1);                                                 // store ready first
        cdb(4'd2, 32'd0, 1'b1);                                       // branch taken, before entry 0
        chk(!head_valid, "head waits for oldest");
        peek_tag1 = 4'd0; peek_tag2 = 4'd2; #1;
        chk(!rob_rdy1 && rob_rdy2, "peek: 0 not ready, 2 ready");
        cdb(4'd0, 32'hDEAD_BEEF, 1'b0);
        peek_tag1 = 4'd0; #1;
        chk(rob_rdy1 && rob_val1==32'hDEAD_BEEF, "peek value of entry 0");

        // 4. retire in order and check each head
        chk(head_valid && head_tag==0 && head_type==0 && head_rd==5 && head_value==32'hDEAD_BEEF && !head_taken, "head = REG");
        pop;
        chk(head_valid && head_tag==1 && head_type==1, "head = STORE");
        pop;
        chk(head_valid && head_tag==2 && head_type==2 && head_taken && head_target==32'h0000_0100, "head = taken BRANCH");
        pop;
        chk(!head_valid && rob_tail_tag==3, "empty again");

        // 5. entry allocated already ready (JAL link value) and exception entry
        alloc(2'd0, 5'd1, 32'h0000_0044, 1'b1, 32'd0, 1'b0);          // tag 3: ready at once
        chk(head_valid && head_value==32'h44 && head_rd==1, "alloc ready (JAL link)");
        pop;
        alloc(2'd3, 5'd0, 32'd0, 1'b1, 32'd0, 1'b1);                  // tag 4: exception
        chk(head_valid && head_exc && head_type==3, "exception entry");
        pop;

        // 6. stale CDB / SQ events for unallocated entries are ignored
        cdb(4'd9, 32'h1111_1111, 1'b1); sqdone(4'd9);
        peek_tag1 = 4'd9; #1;
        chk(!rob_rdy1, "stale tag ignored");
        alloc(2'd0, 5'd2, 32'd0, 1'b0, 32'd0, 1'b0);                  // tag 5, allocated AFTER the stale events
        chk(!head_valid, "stale events did not mark a later entry ready");
        cdb(4'd5, 32'd77, 1'b0); pop;

        // 7. fill to full, extra alloc ignored, pop frees a slot, pointers wrap
        for (i = 0; i < 16; i = i + 1) alloc(2'd0, i[4:0], i, 1'b0, 32'd0, 1'b0);
        chk(rob_full, "full after 16");
        alloc(2'd0, 5'd31, 32'd0, 1'b0, 32'd0, 1'b0);
        chk(rob_full, "alloc ignored while full");
        cdb(head_tag, 32'd1000, 1'b0);
        pop;
        chk(!rob_full, "pop frees a slot");
        alloc(2'd0, 5'd30, 32'd0, 1'b0, 32'd0, 1'b0);                 // wraps the tail
        chk(rob_full, "full again after wrap");
        for (i = 0; i < 15; i = i + 1) begin cdb(head_tag, i+1, 1'b0); pop; end
        chk(!head_valid && !rob_full, "drained to one pending entry");

        // 8. flush empties everything and resets the pointers
        flush;
        chk(!rob_full && !head_valid && rob_tail_tag==0, "flush empties");
        alloc(2'd0, 5'd3, 32'd0, 1'b0, 32'd0, 1'b0);
        chk(rob_tail_tag==1, "first tag after flush is 0");

        // 9. alloc and pop in the same cycle
        cdb(4'd0, 32'd5, 1'b0);
        alloc(2'd0, 5'd4, 32'd0, 1'b0, 32'd0, 1'b0);
        @(negedge clk); rob_pop = 1; rob_alloc = 1; alloc_type=0; alloc_rd=5'd6; alloc_ready=0; alloc_value=0; alloc_target=0; alloc_exc=0;
        @(negedge clk); rob_pop = 0; rob_alloc = 0;
        chk(rob_tail_tag==3 && !head_valid, "alloc + pop same cycle");

        // 9b. pop on a head that is not ready must do nothing
        alloc(2'd0, 5'd7, 32'd0, 1'b0, 32'd0, 1'b0);
        begin : popnr
            reg [3:0] h; h = head_tag;
            pop;
            chk(head_tag == h && !head_valid, "pop ignored while head not ready");
        end

        // 10. asynchronous reset between clock edges
        #2 reset_n = 0; #1;
        chk(!head_valid && !rob_full && rob_tail_tag==0, "async reset");
        #2 reset_n = 1;

        // 11. the prediction bit travels with its entry
        alloc_pred = 1; alloc(2'd2, 5'd0, 32'd0, 1'b0, 32'h0000_0040, 1'b0);   // tag 0: branch predicted taken
        alloc_pred = 0; alloc(2'd2, 5'd0, 32'd0, 1'b0, 32'h0000_0080, 1'b0);   // tag 1: branch predicted not taken
        alloc_pred = 1; alloc(2'd0, 5'd2, 32'd0, 1'b0, 32'd0, 1'b0);           // tag 2: any entry carries its bit
        cdb(4'd0, 32'd0, 1'b0); cdb(4'd1, 32'd0, 1'b1); cdb(4'd2, 32'd5, 1'b0);
        chk(head_valid && head_tag==0 && head_pred && !head_taken && head_target==32'h40, "pred: entry 0 pred=1 taken=0");
        pop;
        chk(head_valid && head_tag==1 && !head_pred && head_taken && head_target==32'h80, "pred: entry 1 pred=0 taken=1");
        pop;
        chk(head_valid && head_tag==2 && head_pred, "pred: entry 2 pred=1");
        pop;
        alloc_pred = 1; alloc(2'd2, 5'd0, 32'd0, 1'b0, 32'h0000_00C0, 1'b0);   // tag 3 (pred=1) then flush
        flush;
        alloc_pred = 0; alloc(2'd2, 5'd0, 32'd0, 1'b0, 32'h0000_0100, 1'b0);   // tag 0 again, pred=0
        cdb(4'd0, 32'd0, 1'b0);
        chk(head_valid && head_tag==0 && !head_pred && head_target==32'h100, "pred: no stale bit after flush");
        pop;
        alloc_pred = 0;

        $display("%0d checks, %0d errors -> %0s", checks, errors, errors==0 ? "PASS" : "FAIL");
        $finish;
    end
endmodule

