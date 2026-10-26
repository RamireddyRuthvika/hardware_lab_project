// memory.v  -  instruction memory (imem) and data memory (dmem)
//
// Both are 1024 x 32 and use a SYNCHRONOUS read: the address is presented in cycle t, the
// word appears on rdata in cycle t+1 (that is what lets Vivado map them to block RAM).
// The word index is addr[11:2]; the two low bits (byte within the word) and everything above
// bit 11 are ignored.
//
// STORES: dmem writes whole 32-bit words under a 4-bit WRITE STROBE (dmem_be), bit i enables
// byte i (bit 0 = wdata[7:0] ... bit 3 = wdata[31:24]). Byte and half-word stores are just
// different strobes; the LSQ shifts the data into the right lane and builds the strobe:
//
//      SW                          be = 1111   wdata = {b3,b2,b1,b0}
//      SH to byte offset 0         be = 0011   wdata[15:0]  = half
//      SH to byte offset 2         be = 1100   wdata[31:16] = half   (half already shifted up)
//      SB to byte offset 0/1/2/3   be = 0001 / 0010 / 0100 / 1000    (byte already in its lane)
//
// Loads (LB/LH/LW/LBU/LHU) read the whole word; the LSQ picks the bytes and sign/zero-extends.
 
// ============================================================================================
// imem: ROM, loaded from a hex file (one 32-bit word per line, as $readmemh expects)
// ============================================================================================
module imem #(parameter INIT_FILE = "") (
    input  wire        clk,
    input  wire [31:0] imem_addr,
    output wire [31:0] imem_rdata
);
    reg [31:0] mem [0:1023];
    reg [31:0] rdata_q;                    // the registered read data
    integer    k;
 
    initial begin
        // every word 0 first ($readmemh only fills the words the file mentions, and an
        // un-initialised word would be 'x' in simulation but 0 in a block RAM) ...
        for (k = 0; k < 1024; k = k + 1) mem[k] = 32'h0;
        // ... then the program
        if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
    end
 
    // synchronous read: word index = addr[11:2]
    always @(posedge clk) rdata_q <= mem[imem_addr[11:2]];
 
    assign imem_rdata = rdata_q;
endmodule
 
 
// ============================================================================================
// dmem: RAM, one read port (loads) and one write port (committed stores) with byte strobes
// ============================================================================================
module dmem #(parameter INIT_FILE = "") (
    input  wire        clk,
    // read port
    input  wire        dmem_re,
    input  wire [31:0] dmem_raddr,
    output wire [31:0] dmem_rdata,
    // write port
    input  wire        dmem_we,
    input  wire [31:0] dmem_waddr,
    input  wire [31:0] dmem_wdata,
    input  wire [3:0]  dmem_be             // write strobe: bit i enables byte i (bit 0 = bits [7:0])
);
    reg [31:0] mem [0:1023];
    reg [31:0] rdata_q;
    integer    k;
 
    wire [9:0] widx = dmem_waddr[11:2];
    wire [9:0] ridx = dmem_raddr[11:2];
 
    initial begin
        // a load from memory that was never written returns 0, not 'x'
        for (k = 0; k < 1024; k = k + 1) mem[k] = 32'h0;
        // optional initial contents: a hex file, one 32-bit word per line ('//' comments are allowed)
        if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
    end
 
    always @(posedge clk) begin
        // ---- write port: only the strobed bytes change (SB: one bit, SH: two, SW: four) ----
        if (dmem_we) begin
            if (dmem_be[0]) mem[widx][7:0]   <= dmem_wdata[7:0];
            if (dmem_be[1]) mem[widx][15:8]  <= dmem_wdata[15:8];
            if (dmem_be[2]) mem[widx][23:16] <= dmem_wdata[23:16];
            if (dmem_be[3]) mem[widx][31:24] <= dmem_wdata[31:24];
        end
 
        // ---- read port ----
        // Only when dmem_re = 1; otherwise rdata_q keeps its old value (block RAM with a read
        // enable). Both the write above and this read use <=, so a load of the word that is
        // being stored in the SAME cycle gets the OLD word (read-first). The LSQ is built for
        // that: a store stays in the store queue until one edge after its dmem write.
        if (dmem_re) rdata_q <= mem[ridx];
    end
 
    assign dmem_rdata = rdata_q;
endmodule

