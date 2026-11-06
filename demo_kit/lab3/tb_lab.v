// =====================================================================================
// tb_lab.v : simulation testbench for the 3-stage LAB pipeline (module pipe + instr_mem + data_mem)
//
// Same idea as tb_sim.v for the Tomasulo core, so the same imem.hex / dmem.hex run on both and the
// cycle counts can be compared. It loads the hex files, releases reset, runs until the program's end
// marker (the illegal word .word 0) reaches the execute stage, then prints a summary: cycles,
// instructions, IPC, branch / jump statistics, a0 (decimal and hex) and all registers.
//
// COMPILE (one folder with pipeline.v IF_ID.v execute.v wb.v memory.v opcode.vh and this file):
//   iverilog -g2005 -I. -o lab tb_lab.v pipeline.v IF_ID.v execute.v wb.v memory.v
//   vvp lab
//
// RUN-TIME OPTIONS (iverilog; in Vivado edit the parameters below instead):
//   +imem=<file> +dmem=<file>   other hex files        +TRACE   print every register write
//   +DUMPMEM                    non-zero data words    +EXPECT_A0=<dec> / +EXPECT_A0X=<hex>  PASS / FAIL on x10
//   +MAXCYC=<n>                 timeout in cycles (default: parameter MAXCYC = 2000000)
//
// VIVADO: set IMEM_FILE / DMEM_FILE to absolute paths (forward slashes), exactly as for tb_sim.v: xsim may
// keep an older copy of imem.hex inside the project. The first lines printed show what was really loaded.
//
// How the end of the program is detected: the lab core's `exception` output also pulses for the wrong-path
// instructions behind a taken jump or branch (the word after "jal main" is the illegal marker), so it cannot be
// used as the stop signal. The testbench stops when an illegal instruction is in the EXECUTE stage while no
// branch/jump is squashing that stage (branch_stall = 0): the architecturally executed end marker.
//
// Instructions are counted in the execute stage: a real instruction (it sets one of alu/lui/jal/jalr/branch/
// mem_write/mem_to_reg) and not squashed (branch_stall = 0). Pipeline-fill bubbles and the two wrong-path slots
// behind every taken branch / jump are not counted: they show up as "bubble cycles". The instruction at address 0
// passes through EX twice after reset (this core fetches it twice); it is counted once.
//
// Cycle counting matches tb_sim.v: cycles since reset was released, sampled when the end marker is detected
// (Tomasulo: at commit; this core: in execute, one stage earlier, so up to ~1 cycle difference).
// =====================================================================================
`timescale 1ns/1ps

module tb_lab;
    parameter IMEM_FILE = "imem.hex";
    parameter DMEM_FILE = "dmem.hex";
    parameter DECIMAL   = 1;     // 1: also print the registers in signed decimal
    parameter DUMP_DMEM = 0;     // 1: print the non-zero data memory words at the end (same as +DUMPMEM)
    parameter MAXCYC    = 2000000; // timeout in cycles (same as +MAXCYC=); matmul16 needs 304000, divgcd 396000

    reg clk = 1'b0;
    reg reset = 1'b0;            // active low, asynchronous (as in the lab design)

    wire        exception;
    wire [31:0] pc_out, inst_fetch_pc;
    wire [31:0] inst_mem_address, inst_mem_read_data;
    wire [31:0] dmem_rdata, dmem_waddr, dmem_raddr, dmem_wdata;
    wire [3:0]  dmem_wstrb;
    wire        dmem_we, dmem_re, dmem_rvc;
    wire [1:0]  dmem_roff;

    pipe #(.RESET(32'h0)) dut (
        .clk(clk), .reset(reset), .stall(1'b0), .exception(exception), .pc_out(pc_out),
        .inst_mem_is_valid(1'b1), .inst_mem_read_data(inst_mem_read_data),
        .dmem_read_data_temp(dmem_rdata), .dmem_write_valid(1'b1), .dmem_read_valid(1'b1),
        .inst_mem_address(inst_mem_address),
        .dmem_write_ready(dmem_we), .dmem_read_ready(dmem_re),
        .dmem_write_address(dmem_waddr), .dmem_read_address(dmem_raddr), .dmem_read_offset(dmem_roff),
        .dmem_write_data(dmem_wdata), .dmem_write_byte(dmem_wstrb),
        .dmem_read_valid_checker(dmem_rvc), .inst_fetch_pc(inst_fetch_pc));

    instr_mem u_imem (.clk(clk), .pc(inst_mem_address), .instr(inst_mem_read_data));
    data_mem  u_dmem (.clk(clk), .re(dmem_re), .raddr(dmem_raddr), .rdata(dmem_rdata),
                      .we(dmem_we), .waddr(dmem_waddr), .wdata(dmem_wdata), .wstrb(dmem_wstrb));

    always #5 clk = ~clk;                                  // 100 MHz

    // ---------------------------------------------------------------- options
    reg [4095:0] fname;
    integer i, k, r, maxcyc;
    reg trace, dumpmem;
    integer exp_dec;  reg [31:0] exp_hex;  reg exp_set;  reg [31:0] exp_a0;

    // ---------------------------------------------------------------- statistics
    integer cycles, instrs, cond_br, cond_taken, jumps, bubbles, loads, stores, fin;
    reg     finishing, count_it, dup_checked;
    reg [31:0] first_pc;
    integer cyc_halt, ins_halt;
    real    ipc, cpi;
    reg [15:0] mem_addr;

    initial begin
        trace   = $test$plusargs("TRACE");
        dumpmem = $test$plusargs("DUMPMEM") || (DUMP_DMEM != 0);
        if (!$value$plusargs("MAXCYC=%d", maxcyc)) maxcyc = MAXCYC;
        exp_set = 1'b0; exp_a0 = 32'd0;
        if ($value$plusargs("EXPECT_A0=%d", exp_dec))  begin exp_set = 1'b1; exp_a0 = exp_dec; end
        if ($value$plusargs("EXPECT_A0X=%h", exp_hex)) begin exp_set = 1'b1; exp_a0 = exp_hex; end
        cycles = 0; instrs = 0; cond_br = 0; cond_taken = 0; jumps = 0; bubbles = 0; loads = 0; stores = 0;
        finishing = 1'b0; fin = 0; cyc_halt = 0; ins_halt = 0; dup_checked = 1'b0; count_it = 1'b0; first_pc = 32'd0;
    end

    // load the program and data: all words 0 first (the lab memories leave unlisted words undefined), then the files.
    // Runs at time 1, after the memories' own initial blocks (which read "imem.hex" / "dmem.hex" from the current folder).
    initial begin
        #1;
        for (k = 0; k < 1024; k = k + 1) begin u_imem.imem[k] = 32'h0; u_dmem.dmem[k] = 32'h0; end
        if (!$value$plusargs("imem=%s", fname)) fname = IMEM_FILE;
        $readmemh(fname, u_imem.imem);
        if (!$value$plusargs("dmem=%s", fname)) fname = DMEM_FILE;
        $readmemh(fname, u_dmem.dmem);
        #1;
        $display("tb_lab: IMEM_FILE = %0s   DMEM_FILE = %0s   (+imem= / +dmem= override them)", IMEM_FILE, DMEM_FILE);
        $display("tb_lab: imem[0..3] = %h %h %h %h   dmem[0..1] = %h %h", u_imem.imem[0], u_imem.imem[1],
                 u_imem.imem[2], u_imem.imem[3], u_dmem.dmem[0], u_dmem.dmem[1]);
        $display("tb_lab: (a bench/ build starts with 00003137 008000ef 00000000; the raw C function starts with fe010113)");
    end

    // ---------------------------------------------------------------- reset: low for 4 clock edges, then released
    initial begin
        repeat (4) @(posedge clk);
        #1 reset = 1'b1;
    end

    function [31:0] rv;               // register value, x0 is always 0
        input integer n;
        begin rv = (n == 0) ? 32'd0 : dut.regs[n]; end
    endfunction

    // ---------------------------------------------------------------- monitor (samples just before each clock edge)
    wire ex_real = (dut.alu | dut.lui | dut.jal | dut.jalr | dut.branch | dut.mem_write | dut.mem_to_reg) & ~dut.branch_stall;

    always @(posedge clk) if (reset) begin

        if (ex_real) begin
            // after reset this core fetches address 0 twice (memory output already holds word 0 when reset ends),
            // so the first instruction passes through EX two times: count it once, like the architecture does
            count_it = 1'b1;
            if (instrs == 0) first_pc = dut.pc;
            else if (instrs == 1 && !dup_checked) begin
                dup_checked = 1'b1;
                if (dut.pc === first_pc) count_it = 1'b0;
            end
            if (count_it) begin
                instrs = instrs + 1;
                if (dut.branch)      begin cond_br = cond_br + 1; if (dut.branch_taken) cond_taken = cond_taken + 1; end
                if (dut.jal | dut.jalr) jumps = jumps + 1;
                if (dut.mem_to_reg)  loads  = loads + 1;
                if (dut.mem_write)   stores = stores + 1;
            end
        end
        if (dut.branch_stall && instrs > 0 && !finishing) bubbles = bubbles + 1;

        if (trace && dut.wb_alu_to_reg && !dut.stall_read && !dut.wb_stall && dut.wb_dest_reg_sel != 5'd0)
            $display("%7d  x%-2d <= %08h", cycles, dut.wb_dest_reg_sel, dut.wb_mem_to_reg ? dut.wb_read_data : dut.wb_result);

        // end marker: an illegal instruction in EX that is not squashed by a taken branch / jump
        if (!finishing && instrs > 0 && dut.illegal_inst && !dut.branch_stall) begin
            finishing = 1'b1; cyc_halt = cycles; ins_halt = instrs;
        end
        if (finishing) fin = fin + 1;

        // a few cycles later (so the last write-back has reached the register file) print everything
        if (finishing && fin == 4) begin
            ipc = (cyc_halt == 0) ? 0.0 : (1.0 * ins_halt) / cyc_halt;
            cpi = (ins_halt == 0) ? 0.0 : (1.0 * cyc_halt) / ins_halt;
            $display("");
            $display("================== tb_lab : pipeline halted ==================");
            $display("program / data     : %0s / %0s", IMEM_FILE, DMEM_FILE);
            $display("cycles             : %0d", cyc_halt);
            $display("instructions       : %0d", ins_halt);
            $display("IPC / CPI          : %0.3f / %0.3f", ipc, cpi);
            $display("cond. branches     : %0d   taken: %0d   jumps (jal/jalr): %0d", cond_br, cond_taken, jumps);
            $display("bubble cycles      : %0d   (2 per taken branch or jump)", bubbles);
            $display("loads / stores     : %0d / %0d", loads, stores);
            $display("a0 (x10)           : %0d unsigned, %0d signed   (0x%08h)", rv(10), $signed(rv(10)), rv(10));
            $display("registers:");
            for (r = 0; r < 8; r = r + 1)
                $display("  x%-2d=%08h  x%-2d=%08h  x%-2d=%08h  x%-2d=%08h",
                         r, rv(r), r+8, rv(r+8), r+16, rv(r+16), r+24, rv(r+24));
            if (DECIMAL) begin
                $display("registers (signed decimal):");
                for (r = 0; r < 8; r = r + 1)
                    $display("  x%-2d=%11d  x%-2d=%11d  x%-2d=%11d  x%-2d=%11d",
                             r, $signed(rv(r)), r+8, $signed(rv(r+8)), r+16, $signed(rv(r+16)), r+24, $signed(rv(r+24)));
            end
            if (dumpmem) begin
                $display("non-zero data memory words (address = word index * 4):");
                for (i = 0; i < 1024; i = i + 1)
                    if (u_dmem.dmem[i] !== 32'h0) begin
                        mem_addr = i * 4;
                        $display("  [%04h] = %08h  = %0d", mem_addr, u_dmem.dmem[i], $signed(u_dmem.dmem[i]));
                    end
            end
            if (exp_set) begin
                if (rv(10) === exp_a0) $display("RESULT: PASS  (a0 == 0x%08h)", exp_a0);
                else $display("RESULT: FAIL  (a0 = 0x%08h, expected 0x%08h)", rv(10), exp_a0);
            end
            $display("==============================================================");
            $finish;
        end

        // ------------------------------------------------------------ timeout
        if (cycles > maxcyc) begin
            $display("");
            $display("TIMEOUT after %0d cycles, %0d instructions executed.", cycles, instrs);
            $display("The pipeline never executed an illegal instruction: the program must end on an illegal word (.word 0).");
            $display("imem[0] = %h: if that is not the program you built, the simulator read an old imem.hex (see the path note in the header).", u_imem.imem[0]);
            $finish;
        end

        cycles = cycles + 1;
    end
endmodule
