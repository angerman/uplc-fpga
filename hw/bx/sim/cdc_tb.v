// SPDX-License-Identifier: Apache-2.0
// Round trip across two mailboxes at unrelated phases. Drop an in-flight
// byte on reset, then check ordering, stability and backpressure.
`timescale 1ns/1ps
module cdc_tb;
    reg usb = 0, core = 0, rst = 1;
    always #5 usb = !usb;
    initial begin
        #3;
        forever #15 core = !core;
    end
    reg [15:0] random_bits = 16'hdead;
    integer sent = 0, received = 0;
    wire tx_ready, mid_valid, mid_ready, rx_valid;
    wire [7:0] mid_data, rx_data;
    wire rx_ready = random_bits[0] && random_bits[1];
    wire tx_valid = sent < 2048;
    cdc_byte_sync to_core (
        .src_clk(usb), .src_rst(rst), .src_valid(tx_valid),
        .src_ready(tx_ready), .src_data(sent[7:0]),
        .dst_clk(core), .dst_rst(rst), .dst_valid(mid_valid),
        .dst_ready(mid_ready), .dst_data(mid_data)
    );
    cdc_byte_sync to_usb (
        .src_clk(core), .src_rst(rst), .src_valid(mid_valid),
        .src_ready(mid_ready), .src_data(mid_data),
        .dst_clk(usb), .dst_rst(rst), .dst_valid(rx_valid),
        .dst_ready(rx_ready), .dst_data(rx_data)
    );
    reg stalled;
    always @(posedge usb) begin
        random_bits <= {random_bits[14:0],random_bits[15]^random_bits[13]^
                                          random_bits[12]^random_bits[10]};
        if (rst) begin
            received <= 0;
            sent <= 0;
            stalled <= 0;
        end else begin
            if (tx_ready && tx_valid) sent <= sent + 1;
            if (stalled && !rx_valid) $fatal(1,"lost valid");
            if (rx_valid && (rx_data !== received[7:0] || received >= sent))
                $fatal(1,"wrong byte at %d",received);
            if (rx_valid && rx_ready) received <= received + 1;
            stalled <= rx_valid && !rx_ready;
            if (received == 2048) begin
                $display("PASS CDC dual-clock round trip (2048 bytes)");
                $finish;
            end
        end
    end
    initial begin
        #100 rst = 0;
        #89 rst = 1;
        #111 rst = 0;
        #1000000 $fatal(1,"timeout");
    end
endmodule
