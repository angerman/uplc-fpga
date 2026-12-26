// Mode 0, MSB first. Hold request/address until ready. Immutable ROM, no
// coherence traffic. Every miss sends a fresh command and 24-bit address.
module spi_flash_xip #(
    parameter integer WAKE_WAIT_CYCLES = 128 // 8 us at 16 MHz
) (
    input wire clk, rst, request,
    input wire [23:0] address,
    output wire [31:0] data,
    output reg ready,
    output reg spi_ss, spi_sck,
    output wire spi_mosi,
    input wire spi_miso
);
    reg [31:0] shift;
    reg [5:0] bitno;
    reg waking;
    localparam WAIT_BITS = $clog2(WAKE_WAIT_CYCLES + 1);
    reg [WAIT_BITS-1:0] recovery;
    assign spi_mosi = shift[31];
    assign data = {shift[7:0],shift[15:8],shift[23:16],shift[31:24]};
    always @(posedge clk) begin
        ready <= 0;
        if (rst) begin
            spi_ss <= 1;
            spi_sck <= 0;
            waking <= 1;
            recovery <= 0;
        end else if (spi_ss) begin
            if (waking) begin
                // Send just the release opcode using the normal shifter.
                spi_ss <= 0;
                bitno <= 56;
                shift <= {8'hab,24'd0};
            end else if (recovery != 0) begin
                recovery <= recovery - 1'b1;
            end else if (request && !ready) begin
                spi_ss <= 0;
                bitno <= 0;
                shift <= {8'h03,address};
            end
        end else begin
            spi_sck <= !spi_sck;
            if (spi_sck) begin
                shift <= {shift[30:0],spi_miso};
                bitno <= bitno + 1'b1;
                if (&bitno) begin
                    spi_ss <= 1;
                    if (waking) begin
                        waking <= 0;
                        recovery <= WAKE_WAIT_CYCLES[WAIT_BITS-1:0];
                    end else ready <= 1;
                end
            end
        end
    end
endmodule
