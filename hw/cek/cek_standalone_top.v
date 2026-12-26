// SPDX-License-Identifier: Apache-2.0
// Serial test fixture for P&R. All independent engine inputs are driven
// and all result bits are observable on a package with very few pins.
module cek_standalone_top(input wire CLK, serial_in, output wire serial_out);
    reg [65:0] stimulus;
    wire [170:0] response;
    always @(posedge CLK) stimulus <= {stimulus[64:0],serial_in};
    assign serial_out = ^response;
    uplc_cek_engine #(.ENABLE_SHA256(0), .ENABLE_BLAKE2B(0)) engine (
        .clk(CLK), .rst(stimulus[0]), .eng_reset(stimulus[1]),
        .load_wr_en(stimulus[2]), .load_wr_addr(stimulus[18:3]),
        .load_wr_data(stimulus[26:19]), .load_overflow(response[0]),
        .arg_wr_en(stimulus[27]), .arg_wr_addr(stimulus[37:28]),
        .arg_wr_data(stimulus[45:38]), .exec_start(stimulus[46]),
        .exec_arg_len(stimulus[56:47]), .exec_busy(response[1]),
        .exec_done(response[2]), .res_status(response[10:3]),
        .res_val_type(response[18:11]), .res_val_i64(response[82:19]),
        .res_val_len(response[98:83]), .res_steps(response[130:99]),
        .res_peak_heap(response[146:131]), .res_peak_stack(response[162:147]),
        .res_rd_addr(stimulus[65:57]), .res_rd_data(response[170:163]),
        .spi_ss(), .spi_sck(), .spi_mosi(), .spi_miso(1'b1)
    );
endmodule
