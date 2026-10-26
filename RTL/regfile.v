
// regfile.v  -  architectural register file: 32 x 32, x0 hard-wired to 0
//
//   2 combinational read ports  (used by ID when it reads operands)
//   1 synchronous write port    (driven by commit: the ONLY place registers change)
//
// No write-to-read bypass here on purpose: the instruction being committed is still
// sitting in the ROB during that cycle, so ID gets its value from the ROB peek port.
// A read of the register being written this cycle therefore returns the OLD value.
module regfile (
    input  wire        clk,
    input  wire [4:0]  rs1_idx,
    input  wire [4:0]  rs2_idx,
    output wire [31:0] rf_rdata1,
    output wire [31:0] rf_rdata2,
    input  wire        rf_we,
    input  wire [4:0]  rf_waddr,
    input  wire [31:0] rf_wdata
);
 
    // ---- written for you ----
    reg [31:0] regs [0:31];
 
    // Power-up value 0 for every register. There is no reset port on this module, so
    // this keeps simulation free of X values; Vivado turns it into the FPGA's
    // initial register contents.
    integer i;
    initial begin
        for (i = 0; i < 32; i = i + 1)
            regs[i] = 32'd0;
    end
 
    // ------------------------------------------------------------------
    // TODO 1 (easy): the two read ports (combinational, i.e. `assign`)
    //   Return regs[idx]. But register x0 must always read 0 -- even if something
    //   was somehow written into regs[0]. Decide how you guarantee that.
    // ------------------------------------------------------------------
    assign rf_rdata1 = (rs1_idx == 5'd0) ? 32'd0 : regs[rs1_idx];
    assign rf_rdata2 = (rs2_idx == 5'd0) ? 32'd0 : regs[rs2_idx];
 
    // ------------------------------------------------------------------
    // TODO 2 (easy): the write port (clocked)
    //   On the rising edge of clk, if rf_we is 1, regs[rf_waddr] gets rf_wdata.
    //   Writes to x0 must be ignored. Use non-blocking assignment (<=).
    // ------------------------------------------------------------------
    always @(posedge clk)
        if (rf_we && rf_waddr != 5'd0) regs[rf_waddr] <= rf_wdata;
 
endmodule

