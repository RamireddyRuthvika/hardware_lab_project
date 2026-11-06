// seven_seg.v - drives the 8-digit 7-segment display of the Nexys A7 (common anode: segments and digits are ACTIVE LOW).
// The digits are scanned one at a time (each lit for 2**(SCAN_BITS-3) clocks, whole display refreshed every 2**SCAN_BITS clocks);
// the eye sees all eight. AN[0] is the right-most digit and shows value[3:0]; AN[7] is the left-most and shows value[31:28].
module seven_seg #(
    parameter SCAN_BITS = 19                       // 19 -> about 95 refreshes per second at 50 MHz
) (
    input  wire        clk,
    input  wire        reset_n,
    input  wire [31:0] value,
    output wire [6:0]  SEG,                        // {CG,CF,CE,CD,CC,CB,CA}, 0 = segment on
    output wire [7:0]  AN,                         // 0 = digit on
    output wire        DP                          // decimal point, always off
);
    reg [SCAN_BITS-1:0] cnt;
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) cnt <= {SCAN_BITS{1'b0}};
        else          cnt <= cnt + 1'b1;
    end
    wire [2:0] sel = cnt[SCAN_BITS-1 -: 3];

    reg [3:0] nib;
    always @(*) begin
        case (sel)
            3'd0: nib = value[3:0];
            3'd1: nib = value[7:4];
            3'd2: nib = value[11:8];
            3'd3: nib = value[15:12];
            3'd4: nib = value[19:16];
            3'd5: nib = value[23:20];
            3'd6: nib = value[27:24];
            default: nib = value[31:28];
        endcase
    end

    reg [6:0] seg_h;                               // {g,f,e,d,c,b,a}, 1 = on
    always @(*) begin
        case (nib)
            4'h0: seg_h = 7'b0111111;
            4'h1: seg_h = 7'b0000110;
            4'h2: seg_h = 7'b1011011;
            4'h3: seg_h = 7'b1001111;
            4'h4: seg_h = 7'b1100110;
            4'h5: seg_h = 7'b1101101;
            4'h6: seg_h = 7'b1111101;
            4'h7: seg_h = 7'b0000111;
            4'h8: seg_h = 7'b1111111;
            4'h9: seg_h = 7'b1101111;
            4'hA: seg_h = 7'b1110111;
            4'hB: seg_h = 7'b1111100;
            4'hC: seg_h = 7'b0111001;
            4'hD: seg_h = 7'b1011110;
            4'hE: seg_h = 7'b1111001;
            default: seg_h = 7'b1110001;           // F
        endcase
    end
    assign SEG = ~seg_h;
    assign AN  = ~(8'b00000001 << sel);
    assign DP  = 1'b1;
endmodule
