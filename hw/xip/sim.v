module sim (
    input wire clk, rst, mb_wr_en, req_valid, stream_valid, stream_last,
    input wire [9:0] mb_addr, req_arg_len,
    input wire [7:0] mb_wdata, req_builtin_id, stream_byte,
    output wire [7:0] mb_rdata, resp_status,
    output wire busy, resp_done, resp_bool, stream_ready,
    output wire [9:0] resp_out_len,
    output wire [31:0] pc
);
    wire ss, sck, mosi, miso;
    crypto_xip_coproc dut(clk,rst,mb_wr_en,mb_addr,mb_wdata,mb_rdata,
        req_valid,req_builtin_id,req_arg_len,busy,resp_done,resp_status,
        resp_bool,resp_out_len,ss,sck,mosi,miso,
        stream_valid,stream_byte,stream_last,stream_ready);
    spi_flash_model flash(clk,rst,ss,sck,mosi,miso);
    assign pc = dut.cpu.pc;
endmodule
