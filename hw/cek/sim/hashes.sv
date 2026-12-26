// Simulation-only sha256_core / blake2b_core (PROTOCOL.md sections 7.1/7.2).
//
// These models implement the exact streaming handshake of the hardware
// cores but compute no cryptography themselves: message bytes are pushed
// to DPI-C functions in sim_cek_tb.cpp, which call Python hashlib.
// Used only in simulation; never synthesized.
//
// Handshake: `start` (1-cycle pulse) latches msg_len (and out_len_224),
// din_ready rises the next cycle, each din_valid&&din_ready cycle accepts
// one byte, and after the last byte (or immediately for msg_len==0) the
// core calls dpi_hash_finish, loads `digest`, pulses `done` for 1 cycle,
// and holds `digest` stable until the next `start`.

module sha256_core (
    input  wire         clk,
    input  wire         rst,
    input  wire         start,
    input  wire [15:0]  msg_len,
    input  wire         din_valid,
    input  wire [7:0]   din_byte,
    output wire         din_ready,
    output wire         done,
    output wire [255:0] digest
);
    import "DPI-C" function int dpi_hash_reset(input int handle, input int algo, input int out_len);
    import "DPI-C" function int dpi_hash_push(input int handle, input int byte_val);
    import "DPI-C" function int dpi_hash_finish(input int handle);
    import "DPI-C" function int dpi_hash_digest_byte(input int handle, input int idx);
    import "DPI-C" function int dpi_hash_digest_len(input int handle);

    localparam int HANDLE = 1;
    localparam int ALGO_SHA256 = 1;
    localparam int OUT_LEN = 32;

    localparam [1:0] S_IDLE = 2'd0, S_COLLECT = 2'd1, S_DONE = 2'd2;

    reg [1:0]   state;
    reg         din_ready_r;
    reg         done_r;
    reg [255:0] digest_r;
    reg [15:0]  len_r;
    reg [15:0]  cnt_r;

    assign din_ready = din_ready_r;
    assign done      = done_r;
    assign digest    = digest_r;

    task automatic load_digest(input integer n);
        integer i;
        integer tmp;
        begin
            digest_r = 256'b0;
            for (i = 0; i < n; i = i + 1) begin
                tmp = dpi_hash_digest_byte(HANDLE, i);
                digest_r[255 - i*8 -: 8] = tmp[7:0];
            end
        end
    endtask

    integer rc;
    always @(posedge clk) begin
        if (rst) begin
            state       <= S_IDLE;
            din_ready_r <= 1'b0;
            done_r      <= 1'b0;
            digest_r     = 256'b0;
            len_r       <= 16'b0;
            cnt_r       <= 16'b0;
        end else begin
            case (state)
                S_IDLE: begin
                    done_r      <= 1'b0;
                    din_ready_r <= 1'b0;
                    if (start) begin
                        rc = dpi_hash_reset(HANDLE, ALGO_SHA256, OUT_LEN);
                        cnt_r <= 16'b0;
                        if (msg_len == 16'b0) begin
                            rc = dpi_hash_finish(HANDLE);
                            load_digest(OUT_LEN);
                            done_r <= 1'b1;
                            state  <= S_DONE;
                        end else begin
                            len_r       <= msg_len;
                            din_ready_r <= 1'b1;
                            state       <= S_COLLECT;
                        end
                    end
                end
                S_COLLECT: begin
                    din_ready_r <= 1'b1;
                    if (din_valid) begin
                        rc = dpi_hash_push(HANDLE, int'(din_byte));
                        cnt_r <= cnt_r + 16'd1;
                        if (cnt_r == len_r - 16'd1) begin
                            rc = dpi_hash_finish(HANDLE);
                            load_digest(OUT_LEN);
                            din_ready_r <= 1'b0;
                            done_r      <= 1'b1;
                            state       <= S_DONE;
                        end
                    end
                end
                S_DONE: begin
                    done_r <= 1'b0;
                    state  <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule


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
    import "DPI-C" function int dpi_hash_reset(input int handle, input int algo, input int out_len);
    import "DPI-C" function int dpi_hash_push(input int handle, input int byte_val);
    import "DPI-C" function int dpi_hash_finish(input int handle);
    import "DPI-C" function int dpi_hash_digest_byte(input int handle, input int idx);
    import "DPI-C" function int dpi_hash_digest_len(input int handle);

    localparam int HANDLE = 2;
    localparam int ALGO_BLAKE2B = 2;

    localparam [1:0] S_IDLE = 2'd0, S_COLLECT = 2'd1, S_DONE = 2'd2;

    reg [1:0]   state;
    reg         din_ready_r;
    reg         done_r;
    reg [255:0] digest_r;
    reg [15:0]  len_r;
    reg [15:0]  cnt_r;
    integer     out_len_r;

    assign din_ready = din_ready_r;
    assign done      = done_r;
    assign digest    = digest_r;

    task automatic load_digest(input integer n);
        integer i;
        integer tmp;
        begin
            digest_r = 256'b0;
            for (i = 0; i < n; i = i + 1) begin
                tmp = dpi_hash_digest_byte(HANDLE, i);
                digest_r[255 - i*8 -: 8] = tmp[7:0];
            end
        end
    endtask

    integer rc;
    integer cur_out;
    always @(posedge clk) begin
        if (rst) begin
            state       <= S_IDLE;
            din_ready_r <= 1'b0;
            done_r      <= 1'b0;
            digest_r     = 256'b0;
            len_r       <= 16'b0;
            cnt_r       <= 16'b0;
            out_len_r   <= 32;
            cur_out     = 32;
        end else begin
            case (state)
                S_IDLE: begin
                    done_r      <= 1'b0;
                    din_ready_r <= 1'b0;
                    if (start) begin
                        cur_out = out_len_224 ? 28 : 32;
                        out_len_r <= cur_out;
                        rc = dpi_hash_reset(HANDLE, ALGO_BLAKE2B, cur_out);
                        cnt_r <= 16'b0;
                        if (msg_len == 16'b0) begin
                            rc = dpi_hash_finish(HANDLE);
                            load_digest(cur_out);
                            done_r <= 1'b1;
                            state  <= S_DONE;
                        end else begin
                            len_r       <= msg_len;
                            din_ready_r <= 1'b1;
                            state       <= S_COLLECT;
                        end
                    end
                end
                S_COLLECT: begin
                    din_ready_r <= 1'b1;
                    if (din_valid) begin
                        rc = dpi_hash_push(HANDLE, int'(din_byte));
                        cnt_r <= cnt_r + 16'd1;
                        if (cnt_r == len_r - 16'd1) begin
                            rc = dpi_hash_finish(HANDLE);
                            load_digest(out_len_r);
                            din_ready_r <= 1'b0;
                            done_r      <= 1'b1;
                            state       <= S_DONE;
                        end
                    end
                end
                S_DONE: begin
                    done_r <= 1'b0;
                    state  <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
