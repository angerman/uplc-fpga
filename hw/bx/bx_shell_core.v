// SPDX-License-Identifier: Apache-2.0
// Synchronous simulation and engine boundary. One transfer per valid && ready.
module bx_shell_core #(
    parameter [63:0] DESIGN_ID = {"RTL-BX",16'b0},
    parameter [63:0] BUILD_TAG = "        ",
    parameter [7:0] CLK_MHZ = 16,
    parameter [15:0] BRAM_KB = 0,
    parameter [15:0] LUT_EST = 0,
    parameter [15:0] MAX_PROG_BYTES = 0,
    parameter [31:0] CAPS = 0,
    parameter integer LED_TICK_CYCLES = CLK_MHZ * 31250,
    parameter integer FRAME_TIMEOUT_CYCLES = 1600000
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        rx_valid,
    input  wire [7:0]  rx_data,
    output wire        rx_ready,
    output wire        tx_valid,
    output wire [7:0]  tx_data,
    input  wire        tx_ready,
    output wire        LED,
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
    // Count start itself, exclude the completion edge. No dependency on
    // whether the engine keeps busy asserted during its done pulse.
    reg counting;
    reg [63:0] cycles;
    always @(posedge clk) begin
        if (rst || eng_reset) begin
            counting <= 0;
            cycles <= 0;
        end else if (exec_start) begin
            counting <= 1;
            cycles <= 1;
        end else if (exec_done)
            counting <= 0;
        else if (counting)
            cycles <= cycles + 1'b1;
    end

    led_status #(.TICK_CYCLES(LED_TICK_CYCLES)) indicator (
        .clk(clk), .rst(rst || eng_reset), .exec_busy(exec_busy),
        .exec_done(exec_done), .res_status(res_status), .LED(LED)
    );

    proto_framer #(
        .DESIGN_ID(DESIGN_ID), .BUILD_TAG(BUILD_TAG), .CLK_MHZ(CLK_MHZ),
        .BRAM_KB(BRAM_KB), .LUT_EST(LUT_EST), .MAX_PROG_BYTES(MAX_PROG_BYTES),
        .CAPS(CAPS), .FRAME_TIMEOUT_CYCLES(FRAME_TIMEOUT_CYCLES)
    ) framer (
        .cycles(cycles),
        .clk(clk),
        .rst(rst),
        .rx_valid(rx_valid),
        .rx_data(rx_data),
        .rx_ready(rx_ready),
        .tx_valid(tx_valid),
        .tx_data(tx_data),
        .tx_ready(tx_ready),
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
