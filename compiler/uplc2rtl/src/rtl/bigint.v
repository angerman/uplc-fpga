// Separate operand load, launch, completion and result collection phases.
reg [2:0] big_phase;
reg [4:0] big_index;
reg [511:0] big_answer;
reg big_bool;
reg [7:0] big_status;
wire big_busy, big_complete, big_zero, big_overflow, big_cmp;
wire [31:0] big_word;
wire [8:0] big_offset = {big_index[3:0],5'd0};
assign big_done = big_phase == 4;
assign big_error = big_status;
bigint_alu #(.MAX_LIMBS(16)) wide_alu (
    .clk(clk), .rst(reset),
    .op_wr_en(big_phase == 1), .op_wr_sel(big_index[4]),
    .op_wr_idx(big_index[3:0]),
    .op_wr_data(big_index[4] ? big_b[big_offset +: 32] : big_a[big_offset +: 32]),
    .start(big_phase == 2), .opcode(big_op), .busy(big_busy),
    .done(big_complete), .err_div_zero(big_zero), .err_overflow(big_overflow),
    .cmp_result(big_cmp), .res_rd_idx(big_index[3:0]), .res_rd_data(big_word)
);
always @(posedge clk) begin
    if (reset || big_done) big_phase <= 0;
    else case (big_phase)
    0: if (big_run && !big_busy) begin
        big_index <= 0;
        big_phase <= 1;
    end
    1: begin
        big_index <= big_index + 1'b1;
        if (big_index == 31) big_phase <= 2;
    end
    2: big_phase <= 3;
    3: if (big_complete) begin
        big_status <= big_zero ? 8'd3 : big_overflow ? 8'd1 : 8'd0;
        big_bool <= big_cmp;
        big_phase <= big_zero || big_overflow || big_op >= 7 ? 4 : 5;
    end
    5: begin
        big_answer[big_offset +: 32] <= big_word;
        big_index <= big_index + 1'b1;
        if (big_index == 15) big_phase <= 4;
    end
    default: big_phase <= 0;
    endcase
end
