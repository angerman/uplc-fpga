// Shared mailbox at 0..1023. Streams use valid/ready with last on the final
// byte. A one-cycle last without valid signals an empty FINAL, even while
// firmware is computing. The next and subsequent stream reads return 256.
module crypto_xip_coproc #(
    parameter [23:0] FLASH_BASE_ADDR = 24'h050000
) (
    input wire clk, rst,
    input wire mb_wr_en,
    input wire [9:0] mb_addr,
    input wire [7:0] mb_wdata,
    output wire [7:0] mb_rdata,
    input wire req_valid,
    input wire [7:0] req_builtin_id,
    input wire [9:0] req_arg_len,
    output reg busy, resp_done,
    output reg [7:0] resp_status,
    output reg resp_bool,
    output reg [9:0] resp_out_len,
    output wire spi_ss, spi_sck, spi_mosi,
    input wire spi_miso,
    input wire stream_valid,
    input wire [7:0] stream_byte,
    input wire stream_last,
    output wire stream_ready
);
    wire valid, fetch, ready, trap;
    wire [31:0] address, wdata, rdata;
    wire [3:0] mask;
    wire reset_cpu = rst || !busy;
    rv32i_xip_cpu #(.RESET_PC({8'b0,FLASH_BASE_ADDR})) cpu (
        clk,reset_cpu,valid,fetch,address,wdata,mask,ready,rdata,trap
    );
    wire ram = address < 8192;
    wire rom = address >= {8'b0,FLASH_BASE_ADDR} && address < 32'h100000;
    wire mmio = address[31:6] == 26'h0400000;
    wire [3:0] port = address[5:2];
    wire wr = |mask;
    reg [7:0] id;
    reg [9:0] length;

    // Byte enable RAM with one synchronous read cycle for either bus master.
    wire [10:0] index = busy ? address[12:2] : {3'd0,mb_addr[9:2]};
    wire [3:0] we = busy ? ((valid && ram) ? mask : 4'd0) :
                    (mb_wr_en ? 4'b1 << mb_addr[1:0] : 4'd0);
    wire [31:0] din = busy ? wdata : {4{mb_wdata}};
    wire [31:0] dout;
    genvar lane;
    generate for (lane=0;lane<4;lane=lane+1) begin: bank
        reg [7:0] mem[0:2047];
        reg [7:0] q;
        always @(posedge clk) begin
            if (we[lane]) mem[index] <= din[8*lane+:8];
            q <= mem[index];
        end
        assign dout[8*lane+:8] = q;
    end endgenerate
    reg [1:0] mb_lane;
    always @(posedge clk) mb_lane <= mb_addr[1:0];
    assign mb_rdata = dout[8*mb_lane+:8];

    wire [31:0] flash_data;
    wire flash_done;
    reg pending;
    always @(posedge clk) begin
        pending <= !reset_cpu && valid && !ready;
    end
    spi_flash_xip flash(clk,reset_cpu,rom && valid,
                        address[23:0],flash_data,flash_done,spi_ss,spi_sck,spi_mosi,spi_miso);

    wire io = valid && mmio;
    wire commit = io && ready && wr;
    wire sha_ready, sha_done;
    wire [255:0] digest;
    reg sha_valid;
    reg [4:0] offset;
    sha256_core sha(clk,reset_cpu,commit && port==3,wdata[15:0],
                    io && wr && port==4,wdata[7:0],sha_ready,sha_done,digest);
    always @(posedge clk) begin
        if (reset_cpu || (commit && port==3)) begin
            sha_valid <= 0;
            offset <= 31;
        end else if (sha_done) sha_valid <= 1;
        else if (io && ready && port==5) offset <= offset - 1'b1;
    end
    wire k_ready, k_valid;
    wire [7:0] k_data;
    keccak_core sponge(clk,reset_cpu,commit && port==6,wdata[1:0],
        commit && port==7,wdata[7:0],commit && port==8,
        io && ready && port==9,k_ready,k_valid,k_data);

    // Unsigned 32 x 32 -> 64. Stall reads of either half while iterating.
    reg [31:0] multiplicand;
    reg [63:0] product;
    reg [5:0] remaining;
    wire [32:0] partial = {1'b0,product[63:32]} + (product[0] ? {1'b0,multiplicand} : 33'd0);
    always @(posedge clk) begin
        if (reset_cpu) remaining <= 0;
        else if (commit && port==10) multiplicand <= wdata;
        else if (commit && port==11) begin
            product <= {32'd0,wdata};
            remaining <= 32;
        end else if (remaining != 0) begin
            product <= {partial,product[31:1]};
            remaining <= remaining - 1'b1;
        end
    end
    reg eof;
    assign stream_ready = !reset_cpu && io && port==2 && !wr && !eof;
    reg [31:0] io_data;
    reg io_ready;
    always @* begin
        io_ready = 1;
        io_data = 0;
        case (port)
            0: io_data = {6'd0,length,8'd0,id};
            2: begin io_ready = eof || stream_valid; io_data = eof ? 256 : {24'd0,stream_byte}; end
            4: io_ready = sha_ready;
            5: begin io_ready = sha_valid; io_data[7:0] = digest[8*offset+:8]; end
            7,8: io_ready = k_ready;
            9: begin io_ready = k_valid; io_data[7:0] = k_data; end
            10,11,12,13: begin
                io_ready = remaining == 0;
                io_data = port[0] ? product[63:32] : product[31:0];
            end
            default: ;
        endcase
    end
    assign ready = ram ? (pending || wr) : rom ? flash_done : io && io_ready;
    assign rdata = ram ? dout : rom ? flash_data : io_data;
    wire fault = trap || (valid && ((fetch && !rom) || (rom && wr) || !(rom || ram || mmio)));
    always @(posedge clk) begin
        resp_done <= 0;
        if (rst) begin
            busy <= 0;
            eof <= 0;
            resp_status <= 0;
            resp_bool <= 0;
            resp_out_len <= 0;
        end else if (!busy) begin
            if (req_valid) begin
                busy <= 1;
                eof <= 0;
                id <= req_builtin_id;
                length <= req_arg_len;
            end
        end else begin
            if (stream_last && (!stream_valid || stream_ready)) eof <= 1;
            if (fault || (commit && port==1)) begin
                resp_status <= fault ? 8'd1 : wdata[7:0];
                resp_bool <= !fault && wdata[8];
                resp_out_len <= fault ? 10'd0 : wdata[25:16];
                busy <= 0;
                resp_done <= 1;
            end
        end
    end
endmodule
