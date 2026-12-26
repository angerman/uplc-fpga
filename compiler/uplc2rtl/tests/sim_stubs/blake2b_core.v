// Test-only behavioral fixture. Not for synthesis.
// Known answers precomputed with Python hashlib.blake2b(digest_size=32/28).
module blake2b_core (
    input  wire         clk,
    input  wire         rst,
    input  wire         start,
    input  wire         out_len_224,
    input  wire [15:0]  msg_len,
    input  wire         din_valid,
    input  wire [7:0]   din_byte,
    output wire         din_ready,
    output wire         done,
    output wire [255:0] digest
);
    localparam [1:0] S_IDLE    = 2'd0;
    localparam [1:0] S_CAPTURE = 2'd1;
    localparam [1:0] S_COMPUTE = 2'd2;
    localparam [1:0] S_FINISH  = 2'd3;

    reg [1:0]   state;
    reg [15:0]  len_r;
    reg [15:0]  cnt_r;
    reg [1:0]   bp_cnt_r;
    reg [1:0]   compute_cnt_r;
    reg [7:0]   b0_r;
    reg [7:0]   b1_r;
    reg [7:0]   b2_r;
    reg         out_len_224_r;
    reg [255:0] digest_r;
    reg         done_r;

    // Backpressure: ready only 1 of every 3 cycles while capturing.
    assign din_ready = (state == S_CAPTURE) && (bp_cnt_r == 2'd0) && (cnt_r < len_r);
    assign done      = done_r;
    assign digest    = digest_r;

    always @(posedge clk) begin
        if (rst) begin
            state         <= S_IDLE;
            len_r         <= 16'd0;
            cnt_r         <= 16'd0;
            bp_cnt_r      <= 2'd0;
            compute_cnt_r <= 2'd0;
            b0_r          <= 8'd0;
            b1_r          <= 8'd0;
            b2_r          <= 8'd0;
            out_len_224_r <= 1'b0;
            digest_r      <= 256'd0;
            done_r        <= 1'b0;
        end else begin
            done_r <= 1'b0;
            case (state)
                S_IDLE: begin
                    if (start) begin
                        len_r         <= msg_len;
                        cnt_r         <= 16'd0;
                        bp_cnt_r      <= 2'd0;
                        compute_cnt_r <= 2'd0;
                        b0_r          <= 8'd0;
                        b1_r          <= 8'd0;
                        b2_r          <= 8'd0;
                        out_len_224_r <= out_len_224;
                        state         <= (msg_len == 16'd0) ? S_COMPUTE : S_CAPTURE;
                    end
                end
                S_CAPTURE: begin
                    bp_cnt_r <= (bp_cnt_r == 2'd2) ? 2'd0 : (bp_cnt_r + 2'd1);
                    if (din_valid && din_ready) begin
                        if (cnt_r == 16'd0)      b0_r <= din_byte;
                        else if (cnt_r == 16'd1) b1_r <= din_byte;
                        else if (cnt_r == 16'd2) b2_r <= din_byte;
                        cnt_r <= cnt_r + 16'd1;
                        if ((cnt_r + 16'd1) >= len_r) begin
                            state         <= S_COMPUTE;
                            compute_cnt_r <= 2'd0;
                        end
                    end
                end
                S_COMPUTE: begin
                    if (compute_cnt_r < 2'd2) begin
                        compute_cnt_r <= compute_cnt_r + 2'd1;
                    end else begin
                        if ((len_r == 16'd3) && (b0_r == 8'h61) && (b1_r == 8'h62) && (b2_r == 8'h63) && !out_len_224_r)
                            digest_r <= 256'hbddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319;
                        else if ((len_r == 16'd3) && (b0_r == 8'h61) && (b1_r == 8'h62) && (b2_r == 8'h64) && !out_len_224_r)
                            digest_r <= 256'hd63a93ea9b4bd91fe0b20e6d87a26042d2fe45eec5e4934ec6915a1bdb0c9afa;
                        else if ((len_r == 16'd3) && (b0_r == 8'h61) && (b1_r == 8'h62) && (b2_r == 8'h63) && out_len_224_r)
                            digest_r <= {224'h9bd237b02a29e43bdd6738afa5b53ff0eee178d6210b618e4511aec8, 32'h00000000};
                        else if ((len_r == 16'd3) && (b0_r == 8'h61) && (b1_r == 8'h62) && (b2_r == 8'h64) && out_len_224_r)
                            digest_r <= {224'hc0d93043712f17ad8186f9f04989f7d096d976f9e943eb76ca736281, 32'h00000000};
                        else begin
                            $display("ERROR: blake2b_core test fixture: unknown input len=%0d out_len_224=%0d bytes=%02x %02x %02x, expected abc or abd", len_r, out_len_224_r, b0_r, b1_r, b2_r);
                            $fatal(1, "blake2b_core test fixture: unknown input");
                        end
                        done_r <= 1'b1;
                        state  <= S_FINISH;
                    end
                end
                S_FINISH: begin
                    state <= S_IDLE;
                end
                default: begin
                    state <= S_IDLE;
                end
            endcase
        end
    end
endmodule
