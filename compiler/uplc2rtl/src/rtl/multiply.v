// Shift-add unsigned magnitudes until the remaining multiplier is zero.
// A lost high bit matters only if another nonzero partial product follows.
module @NAME@_multiply(
    input wire clk, reset, run,
    input wire [63:0] a,b,
    output reg done,
    output wire [7:0] error,
    output wire [63:0] answer
);
    reg [63:0] x,y,acc;
    reg active, overflow;
    wire [64:0] sum = {1'b0,acc} + (y[0] ? {1'b0,x} : 65'd0);
    wire negative = a[63] ^ b[63];
    assign answer = negative ? -acc : acc;
    assign error = {7'd0,overflow || (acc[63] && (!negative || |acc[62:0]))};
    always @(posedge clk) begin
        if (reset || done) begin
            active <= 0;
            done <= 0;
        end else if (active) begin
            x <= x << 1;
            y <= y >> 1;
            acc <= sum[63:0];
            overflow <= overflow || sum[64] || (x[63] && y > 1);
            done <= y <= 1;
        end else if (run) begin
            x <= a[63] ? -a : a;
            y <= b[63] ? -b : b;
            acc <= 0;
            overflow <= 0;
            active <= 1;
        end
    end
endmodule
