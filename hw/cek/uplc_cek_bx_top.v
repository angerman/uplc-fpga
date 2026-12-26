// SPDX-License-Identifier: Apache-2.0
// Phase 1 board top for hw/bx/pins.pcf. The two hash cores live in engine.
module uplc_cek_bx_top (
    input wire CLK,
    output wire LED, USB_PU,
    inout wire USB_P, USB_N
);
    wire clk_core, rst, eng_reset, exec_start, exec_busy, exec_done;
    wire load_wr_en, load_overflow, arg_wr_en;
    wire [15:0] load_wr_addr, res_val_len, res_peak_heap, res_peak_stack;
    wire [9:0] arg_wr_addr, exec_arg_len;
    wire [8:0] res_rd_addr;
    wire [7:0] load_wr_data, arg_wr_data, res_rd_data, res_status, res_val_type;
    wire [31:0] res_steps;
    wire [63:0] res_val_i64;

    bx_shell #(.DESIGN_ID({"CEK-BX",16'b0}), .BUILD_TAG("UPLC110 "),
        .CAPS(32'hff), .BRAM_KB(13), .MAX_PROG_BYTES(4624)) shell (
        .CLK(CLK), .LED(LED), .USB_P(USB_P), .USB_N(USB_N), .USB_PU(USB_PU),
        .clk_core(clk_core), .rst(rst), .eng_reset(eng_reset),
        .stream_wr_en(), .stream_wr_data(), .stream_flags(), .stream_builtin_id(),
        .stream_last(), .stream_ready(1'b1),
        .load_wr_en(load_wr_en), .load_wr_addr(load_wr_addr),
        .load_wr_data(load_wr_data), .load_overflow(load_overflow),
        .arg_wr_en(arg_wr_en), .arg_wr_addr(arg_wr_addr), .arg_wr_data(arg_wr_data),
        .exec_start(exec_start), .exec_arg_len(exec_arg_len),
        .exec_busy(exec_busy), .exec_done(exec_done), .res_status(res_status),
        .res_val_type(res_val_type), .res_val_i64(res_val_i64),
        .res_val_len(res_val_len), .res_steps(res_steps),
        .res_peak_heap(res_peak_heap), .res_peak_stack(res_peak_stack),
        .res_rd_addr(res_rd_addr), .res_rd_data(res_rd_data)
    );

    uplc_cek_engine engine (
        .clk(clk_core), .rst(rst), .eng_reset(eng_reset),
        .spi_ss(), .spi_sck(), .spi_mosi(), .spi_miso(1'b1),
        .load_wr_en(load_wr_en), .load_wr_addr(load_wr_addr),
        .load_wr_data(load_wr_data), .load_overflow(load_overflow),
        .arg_wr_en(arg_wr_en), .arg_wr_addr(arg_wr_addr), .arg_wr_data(arg_wr_data),
        .exec_start(exec_start), .exec_arg_len(exec_arg_len),
        .exec_busy(exec_busy), .exec_done(exec_done), .res_status(res_status),
        .res_val_type(res_val_type), .res_val_i64(res_val_i64),
        .res_val_len(res_val_len), .res_steps(res_steps),
        .res_peak_heap(res_peak_heap), .res_peak_stack(res_peak_stack),
        .res_rd_addr(res_rd_addr), .res_rd_data(res_rd_data)
    );
endmodule
