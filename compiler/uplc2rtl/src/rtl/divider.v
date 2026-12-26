// Unsigned restoring division. Keep the signs out of the recurrence.
// For unlike signs and a nonzero residue, floor subtracts one more
// from the quotient and complements the residue relative to |b|.
module @NAME@_divider(
    input wire clk, reset, run,
    input wire [3:0] op,
    input wire [63:0] a,b,
    output reg done,
    output wire [7:0] error,
    output wire [63:0] answer
);
    reg [63:0] quotient, residue, divisor;
    reg [6:0] left;
    wire different = a[63] ^ b[63];
    wire want_q = op == 3 || op == 4;
    wire floor_op = op == 3 || op == 6;
    wire adjust = floor_op && different && residue != 0;
    wire [63:0] magnitude = want_q ? quotient + {63'd0,adjust} :
                            adjust ? divisor - residue : residue;
    wire negative = want_q ? different : floor_op ? b[63] : a[63];
    assign answer = negative ? -magnitude : magnitude;
    assign error = b == 0 ? 8'd3 : want_q && !different && quotient[63] ? 8'd1 : 8'd0;

    wire [63:0] trial = {residue[62:0],quotient[63]};
    wire [64:0] difference = {1'b0,trial} - {1'b0,divisor};
    always @(posedge clk) begin
        if (reset || done) begin
            left <= 0;
            done <= 0;
        end else if (left != 0) begin
            residue <= difference[64] ? trial : difference[63:0];
            quotient <= {quotient[62:0],!difference[64]};
            left <= left - 1'b1;
            done <= left == 1;
        end else if (run) begin
            quotient <= a[63] ? -a : a;
            divisor <= b[63] ? -b : b;
            residue <= 0;
            if (b == 0) done <= 1;
            else left <= 64;
        end
    end
endmodule
