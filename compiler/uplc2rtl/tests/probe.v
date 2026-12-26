// A CM81 cannot bond out the entire internal bus. Keep every dynamic
// input independent and observe every result bit through registered parity.
module probe(input wire clk,rst,eng_reset,arg_wr_en,exec_start,
             input wire [9:0] arg_wr_addr,exec_arg_len,
             input wire [7:0] arg_wr_data,
             output wire exec_busy,exec_done,
             output reg [3:0] observed);
 wire [7:0] status,kind;
 wire [63:0] result;
 wire [31:0] steps;
 `CORE dut(.clk(clk),.rst(rst),.eng_reset(eng_reset),
    .arg_wr_en(arg_wr_en),.arg_wr_addr(arg_wr_addr),.arg_wr_data(arg_wr_data),
    .exec_start(exec_start),.exec_arg_len(exec_arg_len),
    .exec_busy(exec_busy),.exec_done(exec_done),
    .load_wr_en(1'b0),.load_wr_addr(16'b0),.load_wr_data(8'b0),
    .res_rd_addr(9'b0),.res_status(status),.res_val_type(kind),
    .res_val_i64(result),.res_steps(steps));
 always @(posedge clk) observed <= {^status,^kind,^result,^steps};
endmodule
