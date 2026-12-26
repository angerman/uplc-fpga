// Mailbox ownership changes only at request and completion. A read has
// a dedicated address cycle so synchronous and combinational RAM both work.
reg [2:0] xip_phase;

reg [7:0] xip_status;
reg xip_bool;
reg [9:0] xip_length;
wire [7:0] xip_read, xip_response;
wire xip_busy, xip_response_done, xip_response_bool;
wire [9:0] xip_response_len;
assign xip_done = xip_phase == 6;
assign xip_error = xip_status;
crypto_xip_coproc #(.FLASH_BASE_ADDR(24'h050000)) coprocessor (
    .clk(clk), .rst(reset),
    .mb_wr_en(xip_phase == 1), .mb_addr(xip_addr),
    .mb_wdata(xip_write), .mb_rdata(xip_read),
    .req_valid(xip_phase == 2), .req_builtin_id(xip_id), .req_arg_len(xip_count),
    .busy(xip_busy), .resp_done(xip_response_done), .resp_status(xip_response),
    .resp_bool(xip_response_bool), .resp_out_len(xip_response_len),
    .spi_ss(SPI_SS), .spi_sck(SPI_SCK), .spi_mosi(SPI_IO0), .spi_miso(SPI_IO1)
);
always @(posedge clk) begin
    if (reset || xip_done) xip_phase <= 0;
    else case (xip_phase)
    0: if (xip_run && !xip_busy) begin
        xip_addr <= 0;
        xip_phase <= xip_count == 0 ? 2 : 1;
        xip_answer <= 0;
    end
    1: begin
        xip_addr <= xip_addr + 1'b1;
        if (xip_addr + 1'b1 == xip_count) xip_phase <= 2;
    end
    2: xip_phase <= 3;
    3: if (xip_response_done) begin
        xip_bool <= xip_response_bool;
        xip_length <= xip_response_len;
        xip_addr <= 0;
        xip_status <= xip_response;
        if (xip_response != 0 || xip_expected == 0) xip_phase <= 6;
        else if (xip_response_len == 0 || xip_response_len > xip_expected ||
                 (xip_expected != 256 && xip_response_len != xip_expected)) begin
            xip_status <= 1;
            xip_phase <= 6;
        end else xip_phase <= 4;
    end
    4: xip_phase <= 5;
    5: begin
        xip_answer <= (xip_answer << 8) | {{(XIP_BITS-8){1'b0}},xip_read};
        xip_addr <= xip_addr + 1'b1;
        xip_phase <= xip_addr + 1'b1 == xip_length ? 6 : 4;
    end
    default: xip_phase <= 0;
    endcase
end
