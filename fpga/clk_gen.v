// clk_gen.v - core clock from the board's 100 MHz oscillator with an MMCM (so the core can run slower than 100 MHz).
//   f_out = 100 MHz * MULT / DIV0      (VCO = 100 MHz * MULT must stay between 600 and 1200 MHz)
//   MULT=8, DIV0=16  -> 50 MHz (default)     MULT=8, DIV0=20 -> 40 MHz     MULT=8, DIV0=24 -> 33.3 MHz
//   MULT=8, DIV0=32  -> 25 MHz               MULT=10, DIV0=10 -> 100 MHz
// "locked" goes high when the clock is stable; top_fpga keeps the core in reset until then.
// Simulation (iverilog): compile with -DSIM_NO_MMCM and the clock is passed straight through.
module clk_gen #(
    parameter MULT = 8,
    parameter DIV0 = 16
) (
    input  wire clk_in,
    output wire clk_out,
    output wire locked
);
`ifdef SIM_NO_MMCM
    assign clk_out = clk_in;
    assign locked  = 1'b1;
`else
    wire clk_fb, clk_mmcm;
    MMCME2_BASE #(
        .BANDWIDTH       ("OPTIMIZED"),
        .CLKIN1_PERIOD   (10.0),
        .DIVCLK_DIVIDE   (1),
        .CLKFBOUT_MULT_F (MULT + 0.0),
        .CLKOUT0_DIVIDE_F(DIV0 + 0.0),
        .STARTUP_WAIT    ("FALSE")
    ) u_mmcm (
        .CLKIN1   (clk_in),
        .CLKFBIN  (clk_fb),
        .CLKFBOUT (clk_fb),
        .CLKOUT0  (clk_mmcm),
        .LOCKED   (locked),
        .PWRDWN   (1'b0),
        .RST      (1'b0)
    );
    BUFG u_bufg (.I(clk_mmcm), .O(clk_out));
`endif
endmodule

// clk_gate.v - gates the core clock: gclk pulses only in the cycles where ce = 1 (BUFGCE: glitch free).
//   ce is made in the clk domain (a register), so gclk is the same clock with some edges left out:
//   slow motion and pause for the core, while the UART and the LED logic keep running on clk.
module clk_gate (
    input  wire clk,
    input  wire ce,
    output wire gclk
);
`ifdef SIM_NO_MMCM
    reg ce_l = 1'b0;                          // BUFGCE model: ce is taken in while clk is low
    always @(*) if (!clk) ce_l = ce;
    assign gclk = clk & ce_l;
`else
    BUFGCE u_bufgce (.I(clk), .CE(ce), .O(gclk));
`endif
endmodule
