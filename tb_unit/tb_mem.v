// tb_mem.v - self-checking testbench for memory.v (imem and dmem)
// needs tb_imem.hex in the folder you run from
// run: iverilog -g2005 -o sim tb_mem.v memory.v && vvp sim
`timescale 1ns/1ps
module tb_mem;
    reg clk = 0;
    always #5 clk = ~clk;
    integer errors = 0, checks = 0;
    task chk(input cond, input [255:0] name);
        begin checks = checks + 1;
            if (!cond) begin errors = errors + 1; if (errors <= 25) $display("FAIL %0s (t=%0t)", name, $time); end end
    endtask

    // ------------------------------------------------------------------ imem
    reg  [31:0] ia = 0;
    wire [31:0] ir;
    imem #(.INIT_FILE("tb_imem.hex")) u_imem (.clk(clk), .imem_addr(ia), .imem_rdata(ir));
    reg  [31:0] ia2 = 0;
    wire [31:0] ir2;
    imem u_imem_noinit (.clk(clk), .imem_addr(ia2), .imem_rdata(ir2));    // INIT_FILE left empty

    function [31:0] iexp(input [9:0] w);        // what the hex file says
        case (w)
            10'd0:    iexp = 32'hDEADBEEF;
            10'd1:    iexp = 32'h00000013;
            10'd2:    iexp = 32'h12345678;
            10'd1023: iexp = 32'hCAFEF00D;
            default:  iexp = 32'h0;
        endcase
    endfunction

    // ------------------------------------------------------------------ dmem
    reg         re = 0, we = 0;
    reg  [31:0] ra = 0, wa = 0, wd = 0;
    reg  [3:0]  be = 0;
    wire [31:0] dr;
    dmem u_dmem (.clk(clk), .dmem_re(re), .dmem_raddr(ra), .dmem_rdata(dr),
                 .dmem_we(we), .dmem_waddr(wa), .dmem_wdata(wd), .dmem_be(be));

    reg [31:0] m [0:1023];                      // reference model
    reg [31:0] exp_r;                           // what rdata must show after the edge
    integer q;
    initial begin for (q = 0; q < 1024; q = q + 1) m[q] = 0; exp_r = 0; end

    // one clock cycle: drive the inputs, update the model (read-first), compare after the edge
    task cyc(input r, input [31:0] raddr, input w, input [31:0] waddr, input [31:0] wdata, input [3:0] b);
        reg [9:0] wi, ri;
        begin
            re = r; ra = raddr; we = w; wa = waddr; wd = wdata; be = b;
            wi = waddr[11:2]; ri = raddr[11:2];
            if (r) exp_r = m[ri];                              // old data: the read comes first
            if (w) begin
                if (b[0]) m[wi][7:0]   = wdata[7:0];
                if (b[1]) m[wi][15:8]  = wdata[15:8];
                if (b[2]) m[wi][23:16] = wdata[23:16];
                if (b[3]) m[wi][31:24] = wdata[31:24];
            end
            @(negedge clk);
            chk(dr === exp_r, "dmem rdata");
        end
    endtask

    integer i, seed;
    reg [31:0] t1;
    initial begin
        $dumpfile("tb_mem.vcd"); $dumpvars(0, tb_mem);
        @(negedge clk);

        // ============================ imem ============================
        ia = 32'h0; @(negedge clk);
        chk(ir === 32'hDEADBEEF, "imem word 0");
        ia = 32'h4; @(negedge clk);
        chk(ir === 32'h00000013, "imem word 1");
        ia = 32'h4 | 32'h3; @(negedge clk);
        chk(ir === 32'h00000013, "imem: byte offset bits [1:0] ignored");
        ia = 32'hFFFF_F004; @(negedge clk);
        chk(ir === 32'h00000013, "imem: bits above 11 ignored");
        ia = 32'h8; @(negedge clk);
        chk(ir === 32'h12345678, "imem word 2");
        ia = 32'hFFC; @(negedge clk);
        chk(ir === 32'hCAFEF00D, "imem last word (@3FF)");
        ia = 32'hC; @(negedge clk);
        chk(ir === 32'h0, "imem: word the file does not mention is 0, not x");

        // read is REGISTERED: a new address must not show before the clock edge
        ia = 32'h0; @(negedge clk);                              // rdata = DEADBEEF
        ia = 32'h8; #1;
        chk(ir === 32'hDEADBEEF, "imem: rdata is registered (no combinational read)");
        @(negedge clk);
        chk(ir === 32'h12345678, "imem: new word one edge later");

        // sweep
        for (i = 0; i < 1024; i = i + 1) begin
            ia = i << 2; @(negedge clk);
            chk(ir === iexp(i[9:0]), "imem sweep");
        end
        // instance without INIT_FILE: all zero, no error
        for (i = 0; i < 1024; i = i + 97) begin
            ia2 = i << 2; @(negedge clk);
            chk(ir2 === 32'h0, "imem without INIT_FILE reads 0");
        end

        // ============================ dmem ============================
        re = 0; we = 0;
        // never-written memory reads 0
        cyc(1, 32'h0, 0, 0, 0, 4'h0);
        cyc(1, 32'h7FC, 0, 0, 0, 4'h0);
        cyc(1, 32'hFFC, 0, 0, 0, 4'h0);

        // word write + read
        cyc(0, 0, 1, 32'h10, 32'h11223344, 4'hF);
        cyc(1, 32'h10, 0, 0, 0, 4'h0);
        chk(dr === 32'h11223344, "dmem word write then read");

        // each byte lane alone (leaves the others alone)
        cyc(0, 0, 1, 32'h20, 32'hFFFFFFFF, 4'hF);
        cyc(0, 0, 1, 32'h20, 32'h000000AA, 4'b0001);
        cyc(1, 32'h20, 0, 0, 0, 4'h0); chk(dr === 32'hFFFFFFAA, "dmem byte 0 only");
        cyc(0, 0, 1, 32'h20, 32'h0000BB00, 4'b0010);
        cyc(1, 32'h20, 0, 0, 0, 4'h0); chk(dr === 32'hFFFFBBAA, "dmem byte 1 only");
        cyc(0, 0, 1, 32'h20, 32'h00CC0000, 4'b0100);
        cyc(1, 32'h20, 0, 0, 0, 4'h0); chk(dr === 32'hFFCCBBAA, "dmem byte 2 only");
        cyc(0, 0, 1, 32'h20, 32'hDD000000, 4'b1000);
        cyc(1, 32'h20, 0, 0, 0, 4'h0); chk(dr === 32'hDDCCBBAA, "dmem byte 3 only");
        cyc(0, 0, 1, 32'h20, 32'h12345678, 4'b1010);               // halfword-like, scattered lanes
        cyc(1, 32'h20, 0, 0, 0, 4'h0); chk(dr === 32'h12CC56AA, "dmem lanes 1 and 3");
        // half-word stores (SH): strobe 0011 = lower half, 1100 = upper half
        cyc(0, 0, 1, 32'h60, 32'hFFFFFFFF, 4'hF);
        cyc(0, 0, 1, 32'h60, 32'h0000_1234, 4'b0011);
        cyc(1, 32'h60, 0, 0, 0, 4'h0); chk(dr === 32'hFFFF1234, "dmem SH lower half only");
        cyc(0, 0, 1, 32'h62, 32'h5678_0000, 4'b1100);              // SH at byte offset 2
        cyc(1, 32'h60, 0, 0, 0, 4'h0); chk(dr === 32'h56781234, "dmem SH upper half only");
        cyc(0, 0, 1, 32'h60, 32'hAAAA_BBBB, 4'b0011);
        cyc(1, 32'h60, 0, 0, 0, 4'h0); chk(dr === 32'h5678BBBB, "dmem SH lower half again, upper kept");
        // a full word store followed by SB in each lane, then SH, in one word
        cyc(0, 0, 1, 32'h64, 32'h0, 4'hF);
        cyc(0, 0, 1, 32'h65, 32'h0000_AA00, 4'b0010);
        cyc(0, 0, 1, 32'h67, 32'h7700_0000, 4'b1000);
        cyc(1, 32'h64, 0, 0, 0, 4'h0); chk(dr === 32'h7700AA00, "dmem SB at offsets 1 and 3");
        cyc(0, 0, 1, 32'h64, 32'h0000_CCDD, 4'b0011);
        cyc(1, 32'h64, 0, 0, 0, 4'h0); chk(dr === 32'h7700CCDD, "dmem SH over two SB bytes");
        cyc(0, 0, 1, 32'h20, 32'h99999999, 4'b0000);               // we=1 but no byte enabled
        cyc(1, 32'h20, 0, 0, 0, 4'h0); chk(dr === 32'h12CC56AA, "dmem: be=0 writes nothing");
        cyc(0, 0, 0, 32'h20, 32'h77777777, 4'hF);                  // we=0
        cyc(1, 32'h20, 0, 0, 0, 4'h0); chk(dr === 32'h12CC56AA, "dmem: we=0 writes nothing");

        // read-first: store and load to the same word in the same cycle -> the load sees the OLD word
        cyc(0, 0, 1, 32'h30, 32'hAAAAAAAA, 4'hF);
        cyc(1, 32'h30, 1, 32'h30, 32'hBBBBBBBB, 4'hF);
        chk(dr === 32'hAAAAAAAA, "dmem: same-cycle read+write returns the OLD word");
        cyc(1, 32'h30, 0, 0, 0, 4'h0);
        chk(dr === 32'hBBBBBBBB, "dmem: ... and the new word one cycle later");

        // read enable: rdata holds when re = 0 even if the address changes
        cyc(1, 32'h10, 0, 0, 0, 4'h0);                             // rdata = 11223344
        cyc(0, 32'h30, 0, 0, 0, 4'h0);
        chk(dr === 32'h11223344, "dmem: rdata holds when re=0");
        cyc(0, 32'h40, 1, 32'h40, 32'h5A5A5A5A, 4'hF);
        chk(dr === 32'h11223344, "dmem: rdata holds during a write with re=0");

        // two ports at once, different words
        cyc(1, 32'h10, 1, 32'h50, 32'hCAFE0001, 4'hF);
        chk(dr === 32'h11223344, "dmem: read port independent of write port");
        cyc(1, 32'h50, 0, 0, 0, 4'h0);
        chk(dr === 32'hCAFE0001, "dmem: other word was written");

        // addressing: low bits ignored, bits above 11 ignored (alias), on both ports
        cyc(0, 0, 1, 32'h0000_1068, 32'h13579BDF, 4'hF);           // writes word 0x1A (0x68>>2)
        cyc(1, 32'h0000_006B, 0, 0, 0, 4'h0);
        chk(dr === 32'h13579BDF, "dmem: aliasing / low address bits ignored");
        cyc(0, 0, 1, 32'h0000_00C3, 32'h2468ACE0, 4'hF);           // low bits 3 -> word 0x30>>... (0xC0>>2)
        cyc(1, 32'hABCD_E0C0, 0, 0, 0, 4'h0);
        chk(dr === 32'h2468ACE0, "dmem: write low bits ignored, upper bits ignored on read");

        // last word of memory
        cyc(0, 0, 1, 32'hFFC, 32'hFEEDFACE, 4'hF);
        cyc(1, 32'hFFC, 0, 0, 0, 4'h0);
        chk(dr === 32'hFEEDFACE, "dmem last word");
        cyc(1, 32'h0, 0, 0, 0, 4'h0);
        chk(dr === 32'h0, "dmem: writing the last word did not disturb word 0");

        // random cycles against the model (small pool of words so that collisions happen often)
        seed = 7;
        for (i = 0; i < 6000; i = i + 1) begin
            t1 = $random(seed);
            cyc(t1[0], {$random(seed)} % 12 * 4 + (t1[5] ? 32'h1000 : 0) + t1[2:1],
                t1[3] | t1[4], {$random(seed)} % 12 * 4 + (t1[6] ? 32'h2000 : 0) + t1[8:7],
                $random(seed), (t1[10:9] == 0) ? 4'hF : $random(seed));
        end

        $display("%0d checks, %0d errors -> %0s", checks, errors, errors == 0 ? "PASS" : "FAIL");
        $finish;
    end
    initial begin #50_000_000; $display("TIMEOUT"); $finish; end
endmodule
