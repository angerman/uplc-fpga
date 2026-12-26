// SPDX-License-Identifier: Apache-2.0
// Default, fixed-function shell. Check whole frames, including both CRCs.
module fixed_tb;
    reg clk = 0, rst = 1, valid = 0;
    reg [7:0] data;
    wire ready, tx_valid, load, stream;
    wire [7:0] tx_data;
    always #5 clk = !clk;
    bx_shell_core dut (
        .clk(clk), .rst(rst), .rx_valid(valid), .rx_data(data), .rx_ready(ready),
        .tx_valid(tx_valid), .tx_data(tx_data), .tx_ready(1'b1),
        .load_wr_en(load), .stream_wr_en(stream), .stream_ready(1'b1), .load_overflow(1'b0),
        .exec_busy(1'b0), .exec_done(1'b0), .res_status(8'b0),
        .res_val_type(8'b0), .res_val_i64(64'b0), .res_val_len(16'b0),
        .res_steps(32'b0), .res_peak_heap(16'b0), .res_peak_stack(16'b0),
        .res_rd_data(8'b0)
    );
    always @(posedge clk)
        if (!rst && (load !== 0 || stream !== 0)) $fatal(1,"unsupported write");
    task unsupported;
        input [95:0] frame;
        input integer bytes;
        reg [63:0] response;
        integer i;
        begin
            for (i=bytes-1; i>=0; i=i-1) begin
                @(negedge clk);
                data = frame[i*8 +: 8];
                valid = 1;
                @(posedge clk);
                while (!ready) @(posedge clk);
            end
            @(negedge clk);
            valid = 0;
            for (i=0; i<8; i=i+1) begin
                @(posedge clk);
                while (!tx_valid) @(posedge clk);
                response = {response[55:0],tx_data};
            end
            if (response !== 64'h5550ff0100069598) $fatal(1,"bad reply %h",response);
        end
    endtask
    initial begin
        #20 rst = 0;
        unsupported(80'h555004030000002a4b63,10);
        unsupported(96'h5550060500000003e07b4c4e,12);
        $display("PASS fixed shell rejects LOAD and STREAM");
        $finish;
    end
    initial #10000 $fatal(1,"timeout");
endmodule
