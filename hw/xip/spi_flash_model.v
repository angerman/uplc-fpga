// Simulation only. The ROM is loaded at its physical offset, not at zero.
module spi_flash_model #(
    parameter FILE = "build/crypto_xip.bin",
    parameter integer BASE = 32'h050000,
    parameter integer WAKE_WAIT_CYCLES = 128
) (
`ifndef CEK_FLASH
    input wire clk, rst,
`endif
    input wire spi_ss, spi_sck, spi_mosi,
    output reg spi_miso
);
`ifdef CEK_FLASH
    // The legacy four-pin CEK testbench already provides this timebase.
    wire clk = xip_tb.clk;
    wire rst = xip_tb.rst;
`endif
    reg [7:0] mem[0:1048575];
    integer fd, bytes;
    initial begin
        fd = $fopen(FILE,"rb");
        if (fd == 0) $fatal(1,"SPI image missing");
        bytes = $fread(mem,fd,BASE,1048576-BASE);
        if (bytes <= 0 || !$feof(fd) && bytes == 1048576-BASE)
            $fatal(1,"Invalid SPI image length");
        $fclose(fd);
    end
    reg [7:0] command = 0;
    reg asleep = 1, readable = 0;
    reg [63:0] cycle = 0, wake_at = 0;
    always @(posedge clk) cycle <= cycle + 1'b1;
    // Reject the whole transaction if CS falls before recovery completes.
    always @(negedge spi_ss)
        readable <= !rst && !asleep && cycle >= wake_at;
    reg [23:0] address;
    reg [5:0] count = 0;
    reg [2:0] bitno = 7;
    wire [5:0] header = command == 8'h0b ? 6'd40 : 6'd32;
    always @(posedge spi_sck or posedge spi_ss or posedge rst) begin
        if (rst || spi_ss) begin
            if (rst || (count == 8 && command == 8'hb9)) asleep <= 1;
            else if (count == 8 && command == 8'hab) begin
                asleep <= 0;
                wake_at <= cycle + 64'(WAKE_WAIT_CYCLES);
            end
            count <= 0;
            bitno <= 7;
        end else if (count < header) begin
            if (count < 8) command <= {command[6:0],spi_mosi};
            else if (count < 32) address <= {address[22:0],spi_mosi};
            count <= count + 1'b1;
        end else begin
            bitno <= bitno - 1'b1;
            if (bitno == 0) address <= address + 1'b1;
        end
    end
    always @(negedge spi_sck)
        spi_miso <= readable && count == header && (command == 3 || command == 11) ?
                    mem[address[19:0]][bitno] : 1'b1;
endmodule
