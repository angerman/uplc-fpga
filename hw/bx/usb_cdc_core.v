// SPDX-License-Identifier: Apache-2.0
// Physical inputs and outputs are split at the pad boundary so the same
// full-speed PHY can run on a simulated bus without tristate resolution.
module usb_cdc_core (
    input wire clk, rst,
    output wire rx_valid,
    output wire [7:0] rx_data,
    input wire rx_ready,
    input wire tx_valid,
    input wire [7:0] tx_data,
    output wire tx_ready,
    output wire usb_configured,
    input wire dp_in, dn_in,
    output wire dp_out, dn_out, oe,
    output wire bus_reset
);
    wire sync, valid, done, good, token_crc_ok, data_crc_ok, start;
    wire [7:0] byte_in, byte_out;
    wire [3:0] pid;
    wire [6:0] length;
    wire [5:0] addr;

    usb_fs_rx rx (
        .clk(clk), .rst(rst), .driving(oe), .dp(dp_in), .dn(dn_in),
        .bus_reset(bus_reset), .sync(sync), .valid(valid), .done(done),
        .good(good), .token_crc_ok(token_crc_ok), .data_crc_ok(data_crc_ok),
        .data(byte_in)
    );
    usb_fs_pe pe (
        .clk(clk), .rst(rst || bus_reset),
        .sync(sync), .valid(valid), .done(done), .good(good),
        .token_crc_ok(token_crc_ok), .data_crc_ok(data_crc_ok), .byte_in(byte_in),
        .start(start), .pid_out(pid), .length(length), .addr(addr), .byte_out(byte_out),
        .usb_configured(usb_configured),
        .rx_valid(rx_valid), .rx_data(rx_data), .rx_ready(rx_ready),
        .tx_valid(tx_valid), .tx_data(tx_data), .tx_ready(tx_ready)
    );
    usb_fs_tx tx (
        .clk(clk), .rst(rst || bus_reset), .start(start), .pid(pid),
        .length(length), .addr(addr), .data(byte_out),
        .oe(oe), .dp(dp_out), .dn(dn_out)
    );
endmodule
