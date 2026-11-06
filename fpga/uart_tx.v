// uart_tx.v - UART transmitter, 8N1 (1 start bit, 8 data bits LSB first, 1 stop bit).
// valid & ready in the same cycle = the byte is accepted. ready is low while a byte is being sent.
// Baud rate = CLK_HZ / DIV with DIV = CLK_HZ / BAUD (integer): 100 MHz / 868 = 115207 baud (0.007 % off).
module uart_tx #(
    parameter CLK_HZ = 100_000_000,
    parameter BAUD   = 115200
) (
    input  wire       clk,
    input  wire       reset_n,
    input  wire [7:0] data,
    input  wire       valid,
    output wire       ready,
    output reg        tx
);
    localparam integer DIV = CLK_HZ / BAUD;       // clock cycles per bit

    reg [15:0] cnt;                               // cycles left in the current bit
    reg [3:0]  bit_i;                             // 0 start, 1..8 data, 9 stop
    reg [9:0]  sh;                                // {stop, data[7:0], start}
    reg        busy;
    assign ready = ~busy;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            tx    <= 1'b1;
            busy  <= 1'b0;
            cnt   <= 16'd0;
            bit_i <= 4'd0;
            sh    <= 10'h3FF;
        end else if (!busy) begin
            if (valid) begin
                sh    <= {1'b1, data, 1'b0};
                busy  <= 1'b1;
                bit_i <= 4'd0;
                cnt   <= DIV - 1;
                tx    <= 1'b0;                    // start bit
            end
        end else if (cnt != 16'd0) begin
            cnt <= cnt - 16'd1;
        end else begin
            cnt <= DIV - 1;
            if (bit_i == 4'd9) begin
                busy <= 1'b0;                     // stop bit has lasted one full bit time; the line is already high
            end else begin
                bit_i <= bit_i + 4'd1;
                tx    <= sh[bit_i + 4'd1];
            end
        end
    end
endmodule
