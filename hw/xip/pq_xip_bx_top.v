// SPDX-License-Identifier: Apache-2.0
// Phase 2 TinyFPGA BX board top for hw/bx/pins_xip.pcf:
// USB-CDC ACM shell + RV32I SPI-Flash XIP crypto & QuantumDingo PQ coprocessor
// executing firmware from onboard 1 MB SPI Flash at 0x50000+, accelerated by
// shared folded hardware SHA-256 and Keccak-f[1600] (SHAKE128/256/SHA3/Keccak).
module pq_xip_bx_top (
    input  wire CLK,
    output wire LED,
    inout  wire USB_P,
    inout  wire USB_N,
    output wire USB_PU,
    output wire SPI_SS,
    output wire SPI_SCK,
    output wire SPI_IO0,
    input  wire SPI_IO1
);
    wire clk_core, rst, eng_reset, exec_start, exec_busy, exec_done;
    wire load_wr_en, load_overflow, arg_wr_en;
    wire [15:0] load_wr_addr, res_val_len, res_peak_heap, res_peak_stack;
    wire [9:0]  arg_wr_addr, exec_arg_len;
    wire [8:0]  res_rd_addr;
    wire [7:0]  load_wr_data, arg_wr_data, res_rd_data, res_status, res_val_type;
    wire [31:0] res_steps;
    wire [63:0] res_val_i64;
    wire        stream_wr_en, stream_last, stream_ready;
    wire [7:0]  stream_wr_data, stream_flags, stream_builtin_id;

    // CAP_ARGS (bit1) | CAP_BYTESTRING (bit3) | CAP_SHA2_256 (bit4) |
    // CAP_CRYPTO_XIP (bit8) | CAP_KECCAK (bit9) | CAP_QUANTUM_DINGO_PQ (bit10)
    localparam [31:0] XIP_CAPS = 32'h0000_071A;

    bx_shell #(
        .DESIGN_ID({"XIP-BX", 16'b0}),
        .BUILD_TAG("PQ-XIP  "),
        .CLK_MHZ(16),
        .BRAM_KB(8),
        .MAX_PROG_BYTES(0),
        .CAPS(XIP_CAPS)
    ) shell (
        .CLK(CLK), .LED(LED), .USB_P(USB_P), .USB_N(USB_N), .USB_PU(USB_PU),
        .clk_core(clk_core), .rst(rst), .eng_reset(eng_reset),
        .load_wr_en(load_wr_en), .load_wr_addr(load_wr_addr),
        .load_wr_data(load_wr_data), .load_overflow(load_overflow),
        .arg_wr_en(arg_wr_en), .arg_wr_addr(arg_wr_addr), .arg_wr_data(arg_wr_data),
        .exec_start(exec_start), .exec_arg_len(exec_arg_len),
        .exec_busy(exec_busy), .exec_done(exec_done),
        .res_status(res_status), .res_val_type(res_val_type),
        .res_val_i64(res_val_i64), .res_val_len(res_val_len),
        .res_steps(res_steps), .res_peak_heap(res_peak_heap),
        .res_peak_stack(res_peak_stack),
        .res_rd_addr(res_rd_addr), .res_rd_data(res_rd_data),
        .stream_wr_en(stream_wr_en), .stream_wr_data(stream_wr_data),
        .stream_last(stream_last), .stream_ready(stream_ready),
        .stream_flags(stream_flags), .stream_builtin_id(stream_builtin_id)
    );

    pq_xip_engine engine (
        .clk(clk_core), .rst(rst), .eng_reset(eng_reset),
        .load_wr_en(load_wr_en), .load_wr_addr(load_wr_addr),
        .load_wr_data(load_wr_data), .load_overflow(load_overflow),
        .arg_wr_en(arg_wr_en), .arg_wr_addr(arg_wr_addr), .arg_wr_data(arg_wr_data),
        .exec_start(exec_start), .exec_arg_len(exec_arg_len),
        .exec_busy(exec_busy), .exec_done(exec_done),
        .res_status(res_status), .res_val_type(res_val_type),
        .res_val_i64(res_val_i64), .res_val_len(res_val_len),
        .res_steps(res_steps), .res_peak_heap(res_peak_heap),
        .res_peak_stack(res_peak_stack),
        .res_rd_addr(res_rd_addr), .res_rd_data(res_rd_data),
        .spi_ss(SPI_SS), .spi_sck(SPI_SCK), .spi_mosi(SPI_IO0), .spi_miso(SPI_IO1),
        .stream_valid(stream_wr_en), .stream_byte(stream_wr_data),
        .stream_last(stream_last), .stream_ready(stream_ready)
    );
endmodule
