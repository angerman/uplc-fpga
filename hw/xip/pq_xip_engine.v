// Section 5 shell interface plus the board's SPI pins and a decoupled input
// stream. CMD_EXEC takes (builtin ID as Int64, section 7.4 payload as bytes).
module pq_xip_engine (
    input wire clk, rst, eng_reset,
    input wire load_wr_en,
    input wire [15:0] load_wr_addr,
    input wire [7:0] load_wr_data,
    output wire load_overflow,
    input wire arg_wr_en,
    input wire [9:0] arg_wr_addr,
    input wire [7:0] arg_wr_data,
    input wire exec_start,
    input wire [9:0] exec_arg_len,
    output reg exec_busy, exec_done,
    output reg [7:0] res_status, res_val_type,
    output reg [63:0] res_val_i64,
    output reg [15:0] res_val_len,
    output reg [31:0] res_steps,
    output wire [15:0] res_peak_heap, res_peak_stack,
    input wire [8:0] res_rd_addr,
    output reg [7:0] res_rd_data,
    output wire spi_ss, spi_sck, spi_mosi,
    input wire spi_miso,
    input wire stream_valid,
    input wire [7:0] stream_byte,
    input wire stream_last,
    output wire stream_ready
);
    // Fixed firmware, advertise CAP_LOADABLE=0.
    assign load_overflow = load_wr_en;
    assign res_peak_heap = 0;
    assign res_peak_stack = 0;
    reg [7:0] id;
    reg [15:0] payload;
    reg [9:0] count;
    reg bad;
    wire reset = rst || eng_reset;
    wire write = arg_wr_en && !exec_busy;
    wire valid = !bad && exec_arg_len==count && count>=14 && count<=512 &&
                 payload=={6'd0,count}-16'd14;
    always @(posedge clk) begin
        if (reset || exec_start) count <= 0;
        else if (write) begin
            count <= count+1'b1;
            if (count==0) bad <= arg_wr_addr!=0 || arg_wr_data!=0;
            else if (arg_wr_addr!=count) bad <= 1;
            else case (count)
                1: if (arg_wr_data!=2) bad <= 1;
                2: if (arg_wr_data!=1) bad <= 1;
                3: id <= arg_wr_data;
                11: if (arg_wr_data!=4) bad <= 1;
                12: payload[7:0] <= arg_wr_data;
                13: payload[15:8] <= arg_wr_data;
                default: if (count<11 && arg_wr_data!=0) bad <= 1;
            endcase
        end
    end

    wire [7:0] data, status;
    wire [9:0] length;
    wire done, boolean, active;
    reg copying;
    reg [8:0] issued;
    wire [9:0] mb_addr = write ? arg_wr_addr-10'd14 : {1'b0,issued};
    crypto_xip_coproc coproc(clk,reset,write && arg_wr_addr>=14,mb_addr,
        arg_wr_data,data,exec_start && valid && !exec_busy,id,payload[9:0],
        active,done,status,boolean,length,spi_ss,spi_sck,spi_mosi,spi_miso,
        stream_valid,stream_byte,stream_last,stream_ready);

    // The next argument replay may overwrite the mailbox before exec_start.
    // Keep the published value in a separate one-cycle synchronous memory.
    reg [7:0] result[0:255];
    always @(posedge clk) begin
        if (copying && issued!=0) result[issued[7:0]-1'b1] <= data;
        res_rd_data <= result[res_rd_addr[7:0]];
    end
    always @(posedge clk) begin
        exec_done <= 0;
        if (reset) begin
            exec_busy <= 0;
            copying <= 0;
            issued <= 0;
            res_status <= 0;
            res_val_len <= 0;
            res_val_type <= 0;
            res_val_i64 <= 0;
            res_steps <= 0;
        end else if (!exec_busy && exec_start) begin
            exec_busy <= valid;
            exec_done <= !valid;
            res_status <= valid ? 0 : 7;
            res_val_len <= 0;
            res_val_type <= 0;
            res_val_i64 <= 0;
            res_steps <= 0;
            issued <= 0;
        end else if (exec_busy) begin
            if (active) res_steps <= res_steps+1'b1;
            if (done) begin
                if (status!=0 || length>256) begin
                    res_status <= status!=0 ? status : 8'd4;
                    if (status==6) res_val_i64 <= {56'd0,id};
                    exec_done <= 1;
                    exec_busy <= 0;
                end else if (length==0) begin
                    res_val_type <= 2;
                    res_val_i64 <= {63'd0,boolean};
                    exec_done <= 1;
                    exec_busy <= 0;
                end else begin
                    copying <= 1;
                    issued <= 1;
                    res_val_type <= 4;
                    res_val_len <= {6'd0,length};
                end
            end else if (copying) begin
                issued <= issued+1'b1;
                if ({1'b0,issued}==length) begin
                    copying <= 0;
                    exec_done <= 1;
                    exec_busy <= 0;
                end
            end
        end
    end
endmodule
