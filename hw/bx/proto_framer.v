// SPDX-License-Identifier: Apache-2.0
// UPLC wire protocol v1. Keep receiving during STREAM replay so a checked
// RESET can interrupt an engine that has stopped accepting bytes.
module proto_framer #(
    parameter [63:0] DESIGN_ID = {"RTL-BX",16'b0},
    parameter [63:0] BUILD_TAG = "        ",
    parameter [7:0] CLK_MHZ = 16,
    parameter [15:0] BRAM_KB = 0,
    parameter [15:0] LUT_EST = 0,
    parameter [15:0] MAX_PROG_BYTES = 0,
    parameter [31:0] CAPS = 0,
    parameter integer FRAME_TIMEOUT_CYCLES = 1600000
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        rx_valid,
    input  wire [7:0]  rx_data,
    output wire        rx_ready,
    output wire        tx_valid,
    output wire [7:0]  tx_data,
    input  wire        tx_ready,
    input wire [63:0] cycles,
    output wire        eng_reset,
    output wire        load_wr_en,
    output wire [15:0] load_wr_addr,
    output wire [7:0]  load_wr_data,
    input  wire        load_overflow,
    output wire        arg_wr_en,
    output wire [9:0]  arg_wr_addr,
    output wire [7:0]  arg_wr_data,
    output wire        exec_start,
    output wire [9:0]  exec_arg_len,
    input  wire        exec_busy,
    input  wire        exec_done,
    input  wire [7:0]  res_status,
    input  wire [7:0]  res_val_type,
    input  wire [63:0] res_val_i64,
    input  wire [15:0] res_val_len,
    input  wire [31:0] res_steps,
    input  wire [15:0] res_peak_heap,
    input  wire [15:0] res_peak_stack,
    output wire [8:0]  res_rd_addr,
    input  wire [7:0]  res_rd_data,
    output wire        stream_wr_en,
    output wire [7:0]  stream_wr_data,
    output wire [7:0]  stream_flags,
    output wire [7:0]  stream_builtin_id,
    output wire        stream_last,
    input  wire        stream_ready
);
    localparam PING=8'h01, INFO=8'h02, RESET=8'h03, LOAD=8'h04, EXEC=8'h05, STREAM=8'h06;
    localparam OK=8'h80, PONG=8'h81, IDENT=8'h82, RESULT=8'h85, ERROR=8'hff;
    localparam [7:0] BAD_CRC=1, BAD_CMD=2, BAD_LEN=3, BUSY=4, OVERFLOW=5, UNSUPPORTED=6;

    function [15:0] ccitt;
        input [15:0] crc;
        input [7:0] data;
        integer i;
        begin
            ccitt = crc;
            for (i=7; i>=0; i=i-1)
                ccitt = {ccitt[14:0],1'b0} ^ ((ccitt[15]^data[i]) ? 16'h1021 : 16'h0000);
        end
    endfunction

    localparam MAGIC=0, SECOND=1, TYPE=2, LOW=3, HIGH=4, PAYLOAD=5,
               CRC_L=6, CRC_H=7, DISPATCH=8, REPLAY=9, START=10,
               LOADED=11, HOLD=12, SOFT_RESET=13;
    reg [3:0] state;
    reg [7:0] cmd, crc_lo;
    reg [15:0] rx_crc;
    reg [9:0] length, pos;
    reg [16:0] discard;
    reg [15:0] base, address;
    reg [7:0] flags, builtin;
    reg overflowed, was_busy, running, pending, was_streaming;
    reg [7:0] reply;
    reg [8:0] reply_len;
    reg [31:0] reply_word;
    wire sent, sending, take_ack;
    localparam HAS_STREAM = CAPS[8] || CAPS[10];
    reg replaying, ack_pending, stream_open, stream_closed;
    reg [15:0] stream_seq;
    reg [7:0] stream_id, replay_flags;
    reg [9:0] stream_pos, stream_length;
    wire occupied = running || exec_busy;
    wire accept = rx_ready && rx_valid;
    wire crc_ok = {rx_data,crc_lo} == rx_crc;
    wire reset_frame = accept && state == CRC_H && crc_ok && cmd == RESET && length == 0;
    wire dispatch = state == DISPATCH && !sending && !ack_pending &&
                    !pending && !(running && exec_done);
    assign rx_ready = !rst && state <= CRC_H;
    assign eng_reset = state == SOFT_RESET;
    assign exec_start = state == START;
    assign exec_arg_len = length;
    assign arg_wr_en = state == REPLAY && cmd == EXEC;
    assign arg_wr_addr = pos;
    assign load_wr_en = state == REPLAY && cmd == LOAD;
    assign load_wr_addr = address;
    wire [9:0] stream_next = stream_pos + 1'b1;
    wire chunk_end = stream_next == stream_length;
    assign stream_wr_en = replaying && !exec_done && !reset_frame && !rst;
    wire stream_take = stream_wr_en && stream_ready;
    assign stream_flags = replay_flags;
    assign stream_builtin_id = stream_id;

    // Single 512x8 EBR. Prime the first read in DISPATCH. During replay,
    // request the following address on the same edge as each engine write.
    reg [7:0] rx_buf [0:511];
    reg [7:0] q;
    reg [8:0] out_pos;
    wire [9:0] next_pos = pos + 1'b1;
    wire [9:0] first = cmd == LOAD ? 10'd2 : cmd == STREAM ? 10'd4 : 10'd0;
    wire [8:0] rd_addr = replaying ? (stream_take ? stream_next[8:0] : stream_pos[8:0]) :
                         state == REPLAY ? next_pos[8:0] :
                         state == DISPATCH ? first[8:0] : out_pos;
    always @(posedge clk) begin
        if (accept && state == PAYLOAD && !was_streaming) rx_buf[pos[8:0]] <= rx_data;
        q <= rx_buf[rd_addr];
    end
    assign load_wr_data = q;
    assign arg_wr_data = q;
    assign stream_wr_data = q;

    task respond;
        input [7:0] kind;
        input [8:0] size;
        input [31:0] word;
        begin
            reply <= kind;
            reply_len <= size;
            reply_word <= word;
            state <= HOLD;
        end
    endtask
    task reject;
        input [7:0] code;
        begin
            respond(ERROR, 1, {24'd0,code});
        end
    endtask

    wire [9:0] chunk = length - first;
    wire [16:0] load_end = {1'b0,base} + {7'b0,chunk};
    wire valid_seq = flags[7:2] == 0 && !stream_closed &&
                     (stream_open ? (!flags[0] && base == stream_seq + 1'b1 && builtin == stream_id)
                                  : (flags[0] && base == 0));
    // A frame started during replay has no RAM copy. A frame for a
    // completed execution must not start a fresh stream after its RESULT.
    wire stream_busy = was_streaming || exec_done || (was_busy && !occupied);
    wire [7:0] stream_error = !HAS_STREAM ? UNSUPPORTED :
                              length < 4 ? BAD_LEN :
                              stream_busy ? BUSY :
                              !valid_seq ? BAD_CMD : 8'd0;
    wire start_chunk = dispatch && cmd == STREAM && stream_error == 0;
    wire empty_final = start_chunk && chunk == 0 && flags[1];
    assign stream_last = (stream_wr_en && replay_flags[1] && chunk_end) || empty_final;

    // A chunk owns the RAM until its last handshake. Keep its metadata
    // separate from the parser and queue its ACK ahead of a pending RESULT.
    always @(posedge clk) begin
        if (rst || eng_reset || exec_start || exec_done || reset_frame) begin
            replaying <= 0;
            stream_open <= 0;
            stream_closed <= 0;
        end else if (start_chunk) begin
            stream_open <= !flags[1];
            stream_closed <= flags[1] && occupied;
            stream_seq <= base;
            stream_id <= builtin;
            replay_flags <= flags;
            stream_pos <= first;
            stream_length <= length;
            replaying <= chunk != 0;
        end else if (stream_take) begin
            stream_pos <= stream_next;
            if (chunk_end) replaying <= 0;
        end

        if (rst || take_ack) ack_pending <= 0;
        else if ((start_chunk && chunk == 0) || (stream_take && chunk_end))
            ack_pending <= 1;
    end

    // Count idle gaps only within a frame, never time spent waiting for
    // the engine or for a host byte that we are backpressuring.
    localparam integer TIME_BITS = FRAME_TIMEOUT_CYCLES > 1 ? $clog2(FRAME_TIMEOUT_CYCLES) : 1;
    localparam integer TIME_LIMIT = FRAME_TIMEOUT_CYCLES - 1;
    reg [TIME_BITS-1:0] idle;
    wire timing_rx = !rx_valid && ((state > MAGIC && state <= CRC_H) || discard != 0);
    wire expired = timing_rx && idle == TIME_LIMIT[TIME_BITS-1:0];
    always @(posedge clk)
        if (rst || !timing_rx || expired) idle <= 0;
        else idle <= idle + 1'b1;

    wire take_result;
    always @(posedge clk) begin
        if (rst) begin
            state <= MAGIC;
            discard <= 0;
            running <= 0;
            pending <= 0;
        end else begin
            if (exec_done && running) begin
                running <= 0;
                pending <= 1;
            end
            if (take_result) pending <= 0;

            if (expired) begin
                discard <= 0;
                // A stalled length error must still finish transmitting.
                if (state != HOLD) state <= MAGIC;
            end else if (accept) begin
                if (discard != 0) discard <= discard - 1'b1;
                else begin
                    if (state >= TYPE && state <= PAYLOAD)
                        rx_crc <= ccitt(rx_crc,rx_data);
                    case (state)
                        MAGIC, SECOND: begin
                            if (rx_data == 8'h55) begin
                                state <= SECOND;
                                was_busy <= occupied;
                                was_streaming <= replaying;
                            end else if (state == SECOND && rx_data == 8'h50) begin
                                rx_crc <= 16'hffff;
                                state <= TYPE;
                            end else state <= MAGIC;
                        end
                        TYPE: begin cmd <= rx_data; state <= LOW; end
                        LOW: begin length[7:0] <= rx_data; state <= HIGH; end
                        HIGH: begin
                            length[9:8] <= rx_data[1:0];
                            pos <= 0;
                            if ({rx_data,length[7:0]} > 16'd512) begin
                                // Reply immediately, then drain the whole invalid frame.
                                // Never interpret embedded magic as another command.
                                discard <= {1'b0,rx_data,length[7:0]} + 17'd2;
                                reject(BAD_LEN);
                            end else state <= {rx_data,length[7:0]} == 0 ? CRC_L : PAYLOAD;
                        end
                        PAYLOAD: begin
                            case (pos)
                                0: base[7:0] <= rx_data;
                                1: base[15:8] <= rx_data;
                                2: flags <= rx_data;
                                3: builtin <= rx_data;
                                default: ;
                            endcase
                            pos <= next_pos;
                            if (next_pos == length) state <= CRC_L;
                        end
                        CRC_L: begin crc_lo <= rx_data; state <= CRC_H; end
                        CRC_H: if (!crc_ok) reject(BAD_CRC);
                               else state <= DISPATCH;
                        default: ;
                    endcase
                end
            end

            case (state)
                // A completed result owns the engine outputs through its last
                // CRC byte. Never let a new command invalidate them meanwhile.
                DISPATCH: if (dispatch) begin
                    pos <= first;
                    address <= base;
                    overflowed <= 0;
                    if (cmd == RESET) begin
                        if (length != 0) reject(BAD_LEN);
                        else state <= SOFT_RESET;
                    end else if (cmd == STREAM) begin
                        if (stream_error != 0) reject(stream_error);
                        else state <= MAGIC;
                    end else if (was_streaming || was_busy || occupied) reject(BUSY);
                    else case (cmd)
                        PING: if (length > 64) reject(BAD_LEN);
                              else respond(PONG,length[8:0],0);
                        INFO: if (length != 0) reject(BAD_LEN);
                              else respond(IDENT,32,0);
                        LOAD: if (!CAPS[0]) reject(UNSUPPORTED);
                              else if (length < 2) reject(BAD_LEN);
                              else if (load_end[16] ||
                                       (MAX_PROG_BYTES != 0 && load_end[15:0] > MAX_PROG_BYTES))
                                  reject(OVERFLOW);
                              else state <= chunk == 0 ? LOADED : REPLAY;
                        EXEC: state <= length == 0 ? START : REPLAY;
                        default: reject(BAD_CMD);
                    endcase
                end
                SOFT_RESET: begin
                    running <= 0;
                    pending <= 0;
                    respond(OK,0,0);
                end
                REPLAY: begin
                    pos <= next_pos;
                    if (cmd == LOAD) begin
                        address <= address + 1'b1;
                        if (load_overflow) overflowed <= 1;
                    end
                    if (next_pos == length) begin
                        if (cmd == EXEC) state <= START;
                        else state <= LOADED;
                    end
                end
                LOADED: if (overflowed || load_overflow) reject(OVERFLOW);
                        else begin
                            respond(OK,4,{6'b0,chunk,address});
                        end
                START: begin
                    running <= 1;
                    state <= MAGIC;
                end
                HOLD: if (sent) state <= MAGIC;
                default: ;
            endcase
        end
    end

    // String parameters use normal Verilog literal order. Numeric fields
    // and result bytes are serialized least significant byte first.
    localparam [127:0] numeric_info = {32'b0,CAPS,MAX_PROG_BYTES,LUT_EST,BRAM_KB,CLK_MHZ,8'd1};
    localparam [127:0] names = {DESIGN_ID,BUILD_TAG};
    wire [15:0] value_len = (res_val_type == 4 || res_val_type == 7) ? res_val_len : 0;
    wire [223:0] header = {res_peak_stack,res_peak_heap,res_steps,cycles,
                           res_val_i64,value_len,res_val_type,res_status};
    assign res_rd_addr = out_pos - 9'd28;

    localparam IDLE=0, M0=1, M1=2, CODE=3, LEN_L=4, LEN_H=5,
               FETCH=6, BODY=7, SUM_L=8, SUM_H=9;
    reg [3:0] tx_state;
    reg [7:0] kind;
    reg [8:0] size;
    reg [15:0] tx_crc;
    reg [7:0] data;
    reg tx_ack;
    wire [31:0] word = tx_ack ? {6'b0,stream_length - 10'd4,stream_seq} : reply_word;
    assign tx_data = data;
    assign sending = tx_state != IDLE;
    assign tx_valid = sending && tx_state != FETCH;
    assign sent = tx_state == SUM_H && tx_ready && kind != RESULT && !tx_ack;
    assign take_ack = !sending && ack_pending;
    assign take_result = !sending && !ack_pending && state != HOLD && pending;
    always @* begin
        case (tx_state)
            M0: data = 8'h55;
            M1: data = 8'h50;
            CODE: data = kind;
            LEN_L: data = size[7:0];
            LEN_H: data = {7'b0,size[8]};
            BODY: case (kind)
                PONG: data = q;
                IDENT: data = out_pos[4] ? numeric_info[{out_pos[3:0],3'b0} +: 8] :
                                           names[{~out_pos[3:0],3'b0} +: 8];
                RESULT: data = out_pos < 28 ? header[{out_pos[4:0],3'b0} +: 8] : res_rd_data;
                default: data = word[{out_pos[1:0],3'b0} +: 8];
            endcase
            SUM_L: data = tx_crc[7:0];
            default: data = tx_crc[15:8];
        endcase
    end
    always @(posedge clk) begin
        if (rst) tx_state <= IDLE;
        else if (!sending) begin
            if (state == HOLD || pending || ack_pending) begin
                tx_ack <= take_ack;
                kind <= take_ack ? OK : take_result ? RESULT : reply;
                size <= take_ack ? 9'd4 : take_result ? 9'd28 + value_len[8:0] : reply_len;
                tx_crc <= 16'hffff;
                out_pos <= 0;
                tx_state <= M0;
            end
        end else if (tx_state == FETCH) tx_state <= BODY;
        else if (tx_ready) begin
            if (tx_state >= CODE && tx_state <= BODY) tx_crc <= ccitt(tx_crc,data);
            case (tx_state)
                LEN_H: tx_state <= size == 0 ? SUM_L : FETCH;
                BODY: begin
                    out_pos <= out_pos + 1'b1;
                    tx_state <= out_pos + 1'b1 == size ? SUM_L : FETCH;
                end
                SUM_H: tx_state <= IDLE;
                default: tx_state <= tx_state + 1'b1;
            endcase
        end
    end
endmodule
