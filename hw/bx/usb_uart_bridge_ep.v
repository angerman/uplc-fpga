// SPDX-License-Identifier: Apache-2.0
// EP2. One packet per direction in one dual-port EBR. RX is speculative
// until OUT commit. TX is frozen from the first IN until the host ACKs.
// Alternating read slots leave >= 15 RAM reads per serialized USB byte.
module usb_uart_bridge_ep (
    input wire clk, rst,
    input wire wr,
    input wire [5:0] wr_addr,
    input wire [7:0] wr_data,
    input wire commit,
    input wire [6:0] count,
    output wire room,
    output reg out_toggle,
    input wire poll, ack, done_rx, clear_out_halt, clear_in_halt,
    output reg in_toggle,
    output wire available,
    output reg [6:0] length,
    input wire [5:0] addr,
    output reg [7:0] data,
    output reg rx_valid,
    output reg [7:0] rx_data,
    input wire rx_ready,
    input wire tx_valid,
    input wire [7:0] tx_data,
    output wire tx_ready
);
    reg [7:0] packets [0:127];
    reg [7:0] q;
    reg fresh, slot, frozen, zlp;
    reg [6:0] remaining;
    reg [5:0] ptr;
    assign room = remaining == 0;
    assign available = length != 0 || zlp;
    assign tx_ready = !rst && !wr && !done_rx && !frozen && !length[6];
    wire enqueue = tx_ready && tx_valid;
    always @(posedge clk) begin
        if (wr || enqueue)
            packets[wr ? {1'b0,wr_addr} : {1'b1,length[5:0]}] <= wr ? wr_data : tx_data;
        q <= packets[slot ? {1'b1,addr} : {1'b0,ptr}];
    end
    always @(posedge clk) begin
        if (rst) begin
            slot <= 0;
            remaining <= 0;
            rx_valid <= 0;
            out_toggle <= 0;
            in_toggle <= 0;
            length <= 0;
            frozen <= 0;
            zlp <= 0;
        end else begin
            slot <= !slot;
            fresh <= 1;
            if (!slot) data <= q;
            if (commit) begin
                remaining <= count;
                ptr <= 0;
                // Force a fresh read before exposing byte zero.
                fresh <= 0;
                out_toggle <= !out_toggle;
            end else if (rx_valid && rx_ready) begin
                rx_valid <= 0;
                ptr <= ptr + 1'b1;
                remaining <= remaining - 1'b1;
                fresh <= 0;
            end else if (slot && fresh && !room && !rx_valid) begin
                rx_valid <= 1;
                rx_data <= q;
            end
            if (clear_out_halt) out_toggle <= 0;
            if (enqueue) length <= length + 1'b1;
            if (poll && available) frozen <= 1;
            if (clear_in_halt) begin
                frozen <= 0;
                in_toggle <= 0;
                zlp <= 0;
            end else if (ack) begin
                frozen <= 0;
                length <= 0;
                in_toggle <= !in_toggle;
                // Terminate exact multiples of wMaxPacketSize unless more
                // bytes arrive before the next IN.
                zlp <= length[6];
            end
        end
    end
endmodule
