// SPDX-License-Identifier: Apache-2.0
// PING loops arbitrary bytes back. EXEC returns the argument block length
// as an INT64, with one step and one cycle of latency.
module bx_loopback_top (
    input wire CLK,
    output wire LED, USB_PU,
    inout wire USB_P, USB_N
);
    wire clk_core, rst, eng_reset, exec_start;
    wire [9:0] exec_arg_len;
    reg done;
    reg [9:0] size;
    always @(posedge clk_core) begin
        done <= !rst && !eng_reset && exec_start;
        if (exec_start) size <= exec_arg_len;
    end
    bx_shell #(.BUILD_TAG("LOOPBACK"), .CAPS(32'h2)) shell (
        .CLK(CLK), .LED(LED), .USB_P(USB_P), .USB_N(USB_N), .USB_PU(USB_PU),
        .clk_core(clk_core), .rst(rst), .eng_reset(eng_reset),
        .load_wr_en(), .load_wr_addr(), .load_wr_data(), .load_overflow(1'b0),
        .arg_wr_en(), .arg_wr_addr(), .arg_wr_data(),
        .exec_start(exec_start), .exec_arg_len(exec_arg_len),
        .exec_busy(done), .exec_done(done), .res_status(8'b0),
        .res_val_type(8'd1), .res_val_i64({54'b0,size}), .res_val_len(16'b0),
        .res_steps(32'd1), .res_peak_heap(16'b0), .res_peak_stack(16'b0),
        .res_rd_addr(), .res_rd_data(8'b0), .stream_wr_en(), .stream_wr_data(),
        .stream_last(), .stream_ready(1'b1), .stream_flags(), .stream_builtin_id()
    );
endmodule
