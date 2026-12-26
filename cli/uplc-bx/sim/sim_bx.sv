// SPDX-License-Identifier: Apache-2.0
// Replace only the USB byte interface. Keep the board's framer and cycle counter.
module sim_bx (
    input wire clk, rst, rx_valid, tx_ready,
    input wire [7:0] rx_data,
    output wire rx_ready, tx_valid, active,
    output wire [7:0] tx_data
);
    wire LED, eng_reset, load_wr_en, load_overflow, arg_wr_en;
    wire exec_start, exec_busy, exec_done, stream_wr_en, stream_last;
    wire [15:0] load_wr_addr, res_val_len, res_peak_heap, res_peak_stack;
    wire [9:0] arg_wr_addr, exec_arg_len;
    wire [8:0] res_rd_addr;
    wire [7:0] load_wr_data, arg_wr_data, res_rd_data, res_status, res_val_type;
    wire [7:0] stream_wr_data, stream_flags, stream_builtin_id;
    wire [31:0] res_steps;
    wire [63:0] res_val_i64;
    assign active = exec_busy || exec_start || exec_done || stream_wr_en;

`ifdef CEK
    wire stream_ready = 1'b1;
    bx_shell_core #(.DESIGN_ID({"CEK-BX",16'b0}), .BUILD_TAG("UPLC110 "),
        .CAPS(32'hff), .BRAM_KB(13), .MAX_PROG_BYTES(4624)) shell (.*);
    uplc_cek_engine engine (.spi_ss(), .spi_sck(), .spi_mosi(), .spi_miso(1'b1), .*);
`elsif PQ_XIP
    wire stream_ready, spi_ss, spi_sck, spi_mosi, spi_miso;
    bx_shell_core #(.DESIGN_ID({"XIP-BX",16'b0}), .BUILD_TAG("PQ-XIP  "),
        .CAPS(32'h0000_071a), .BRAM_KB(8), .MAX_PROG_BYTES(0)) shell (.*);
    pq_xip_engine engine (
        .stream_valid(stream_wr_en), .stream_byte(stream_wr_data),
        .stream_last(stream_last), .stream_ready(stream_ready), .*
    );
    spi_flash_model #(.FILE("hw/xip/build/crypto_xip.bin")) flash (
        .clk(clk), .rst(rst),
        .spi_ss(spi_ss), .spi_sck(spi_sck), .spi_mosi(spi_mosi), .spi_miso(spi_miso)
    );
`else
    wire stream_ready = 1'b1;
    bx_shell_core #(.BUILD_TAG(`TAG), .CAPS(`CAPS)) shell (.*);
    `ENGINE engine (.*);
`endif
endmodule
