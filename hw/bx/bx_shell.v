// SPDX-License-Identifier: Apache-2.0
// TinyFPGA BX board boundary. clk_core and rst feed the attached engine.
// Only the two mailboxes and reset synchronizers cross clock domains.
module bx_shell #(
    parameter CORE_CLK_48MHZ = 0,
    parameter [63:0] DESIGN_ID = {"RTL-BX",16'b0},
    parameter [63:0] BUILD_TAG = "        ",
    parameter [7:0] CLK_MHZ = CORE_CLK_48MHZ ? 48 : 16,
    parameter [15:0] BRAM_KB = 0,
    parameter [15:0] LUT_EST = 0,
    parameter [15:0] MAX_PROG_BYTES = 0,
    parameter [31:0] CAPS = 0,
    parameter integer FRAME_TIMEOUT_CYCLES = 1600000
) (
    input wire CLK,
    inout wire USB_P, USB_N,
    output wire USB_PU, LED,
    output wire clk_core, rst,
    output wire        eng_reset,
    output wire        load_wr_en,
    output wire [15:0] load_wr_addr,
    output wire [7:0]  load_wr_data,
    input  wire        load_overflow,
    output wire        arg_wr_en,
    output wire [9:0]  arg_wr_addr,
    output wire [7:0]  arg_wr_data,
    output wire        exec_start,
    output wire [9:0]  exec_arg_len,
    input  wire        exec_busy,
    input  wire        exec_done,
    input  wire [7:0]  res_status,
    input  wire [7:0]  res_val_type,
    input  wire [63:0] res_val_i64,
    input  wire [15:0] res_val_len,
    input  wire [31:0] res_steps,
    input  wire [15:0] res_peak_heap,
    input  wire [15:0] res_peak_stack,
    output wire [8:0]  res_rd_addr,
    input  wire [7:0]  res_rd_data,
    output wire        stream_wr_en,
    output wire [7:0]  stream_wr_data,
    output wire [7:0]  stream_flags,
    output wire [7:0]  stream_builtin_id,
    output wire        stream_last,
    input  wire        stream_ready
);
    wire clk_usb, locked;
    pll_48mhz pll (.clk_in_16mhz(CLK), .clk_out_48mhz(clk_usb), .locked(locked));
    generate
        if (CORE_CLK_48MHZ) begin : fast
            assign clk_core = clk_usb;
        end else begin : normal
`ifdef VERILATOR
            assign clk_core = CLK;
`else
            SB_GB core_gb (.USER_SIGNAL_TO_GLOBAL_BUFFER(CLK),
                           .GLOBAL_BUFFER_OUTPUT(clk_core));
`endif
        end
    endgenerate

    (* async_reg = "true" *) reg [1:0] lock_sync = 0;
    always @(posedge clk_usb or negedge locked)
        if (!locked) lock_sync <= 0;
        else lock_sync <= {lock_sync[0],1'b1};
    assign USB_PU = lock_sync[1];

    wire dp, dn, drive_p, drive_n, oe;
`ifdef VERILATOR
    assign USB_P = oe ? drive_p : 1'bz;
    assign USB_N = oe ? drive_n : 1'bz;
    assign dp = USB_P;
    assign dn = USB_N;
`else
    SB_IO #(.PIN_TYPE(6'b101000)) pad_p (
        .PACKAGE_PIN(USB_P), .INPUT_CLK(clk_usb), .OUTPUT_ENABLE(oe),
        .D_OUT_0(drive_p), .D_IN_0(dp)
    );
    SB_IO #(.PIN_TYPE(6'b101000)) pad_n (
        .PACKAGE_PIN(USB_N), .INPUT_CLK(clk_usb), .OUTPUT_ENABLE(oe),
        .D_OUT_0(drive_n), .D_IN_0(dn)
    );
`endif

    wire configured, bus_reset;
    wire usb_valid, usb_ready, send_valid, send_ready;
    wire [7:0] usb_byte, send_byte;
    usb_cdc_core usb (
        .clk(clk_usb), .rst(!lock_sync[1]), .bus_reset(bus_reset),
        .dp_in(dp), .dn_in(dn), .dp_out(drive_p), .dn_out(drive_n), .oe(oe),
        .rx_valid(usb_valid), .rx_data(usb_byte), .rx_ready(usb_ready),
        .tx_valid(send_valid), .tx_data(send_byte), .tx_ready(send_ready),
        .usb_configured(configured)
    );

    // Configuration is a USB-domain register. Hold the engine in reset
    // through enumeration, including USB bus resets and deconfiguration.
    (* async_reg = "true" *) reg [1:0] link_sync = 0;
    reg link_up = 0;
    always @(posedge clk_usb or negedge locked)
        if (!locked) link_up <= 0;
        else link_up <= configured;
    always @(posedge clk_core or negedge link_up)
        if (!link_up) link_sync <= 0;
        else link_sync <= {link_sync[0],1'b1};
    assign rst = !link_sync[1];
    wire usb_rst = !configured || bus_reset || !lock_sync[1];
    wire rx_valid, rx_ready, tx_valid, tx_ready;
    wire [7:0] rx_data, tx_data;
    cdc_byte_sync downstream (
        .src_clk(clk_usb), .src_rst(usb_rst), .src_valid(usb_valid),
        .src_ready(usb_ready), .src_data(usb_byte),
        .dst_clk(clk_core), .dst_rst(rst), .dst_valid(rx_valid),
        .dst_ready(rx_ready), .dst_data(rx_data)
    );
    cdc_byte_sync upstream (
        .src_clk(clk_core), .src_rst(rst), .src_valid(tx_valid),
        .src_ready(tx_ready), .src_data(tx_data),
        .dst_clk(clk_usb), .dst_rst(usb_rst), .dst_valid(send_valid),
        .dst_ready(send_ready), .dst_data(send_byte)
    );
    bx_shell_core #(
        .DESIGN_ID(DESIGN_ID), .BUILD_TAG(BUILD_TAG), .CLK_MHZ(CLK_MHZ),
        .BRAM_KB(BRAM_KB), .LUT_EST(LUT_EST), .MAX_PROG_BYTES(MAX_PROG_BYTES),
        .CAPS(CAPS), .FRAME_TIMEOUT_CYCLES(FRAME_TIMEOUT_CYCLES)
    ) core (
        .clk(clk_core), .rst(rst), .LED(LED),
        .rx_valid(rx_valid), .rx_data(rx_data), .rx_ready(rx_ready),
        .tx_valid(tx_valid), .tx_data(tx_data), .tx_ready(tx_ready),
        .eng_reset(eng_reset),
        .load_wr_en(load_wr_en),
        .load_wr_addr(load_wr_addr),
        .load_wr_data(load_wr_data),
        .load_overflow(load_overflow),
        .arg_wr_en(arg_wr_en),
        .arg_wr_addr(arg_wr_addr),
        .arg_wr_data(arg_wr_data),
        .exec_start(exec_start),
        .exec_arg_len(exec_arg_len),
        .exec_busy(exec_busy),
        .exec_done(exec_done),
        .res_status(res_status),
        .res_val_type(res_val_type),
        .res_val_i64(res_val_i64),
        .res_val_len(res_val_len),
        .res_steps(res_steps),
        .res_peak_heap(res_peak_heap),
        .res_peak_stack(res_peak_stack),
        .res_rd_addr(res_rd_addr),
        .res_rd_data(res_rd_data),
        .stream_wr_en(stream_wr_en),
        .stream_wr_data(stream_wr_data),
        .stream_flags(stream_flags),
        .stream_builtin_id(stream_builtin_id),
        .stream_last(stream_last),
        .stream_ready(stream_ready)
    );
endmodule
