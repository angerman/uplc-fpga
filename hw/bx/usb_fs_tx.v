// SPDX-License-Identifier: Apache-2.0
// Address is presented a byte ahead of the shifter for synchronous RAM.
// Stuffing spans PID, payload and CRC, including a possible final stuff bit.
module usb_fs_tx (
    input wire clk, rst, start,
    input wire [3:0] pid,
    input wire [6:0] length,
    output reg [5:0] addr,
    input wire [7:0] data,
    output wire oe, dp, dn
);
    localparam IDLE=0, SYNC=1, PID=2, BODY=3, CRC_L=4, CRC_H=5,
               END_BITS=6, SE0=7, RELEASE=8, FINISH=9;
    reg [3:0] state;
    reg [1:0] phase;
    reg [2:0] idx, ones;
    reg [7:0] shift;
    reg [15:0] crc;
    reg plus, minus, enable;
    assign dp = plus;
    assign dn = minus;
    assign oe = enable;
    wire bit_out = state == CRC_L || state == CRC_H ? !crc[0] : shift[0];
    always @(posedge clk) begin
        if (rst) begin state <= IDLE; enable <= 0; end
        else if (state == IDLE) begin
            if (start) begin
                state <= SYNC;
                plus <= 1;
                minus <= 0;
                phase <= 3;
                shift <= 8'h80;
                idx <= 0;
                ones <= 0;
                addr <= 0;
                crc <= 16'hffff;
            end
        end else begin
            phase <= phase + 1'b1;
            if (phase == 3) begin
                enable <= state != FINISH;
                if (state == FINISH) state <= IDLE;
                else if (state == RELEASE) begin
                    plus <= 1;
                    minus <= 0;
                    state <= FINISH;
                end else if (state == SE0) state <= RELEASE;
                else if (ones == 6) begin
                    plus <= !plus;
                    minus <= !minus;
                    ones <= 0;
                end else if (state == END_BITS) begin
                    plus <= 0;
                    minus <= 0;
                    state <= SE0;
                end else begin
                    if (!bit_out) begin
                        plus <= !plus;
                        minus <= !minus;
                    end
                    ones <= bit_out ? ones + 1'b1 : 0;
                    shift <= shift >> 1;
                    idx <= idx + 1'b1;
                    if (state == BODY)
                        crc <= (crc >> 1) ^ ((crc[0]^bit_out) ? 16'ha001 : 16'b0);
                    else if (state == CRC_L || state == CRC_H) crc <= crc >> 1;
                    if (idx == 7) begin
                        case (state)
                            SYNC: begin state <= PID; shift <= {~pid,pid}; end
                            PID: if (pid[1:0] != 2'b11) state <= END_BITS;
                                 else if (length == 0) state <= CRC_L;
                                 else begin state <= BODY; shift <= data; addr <= 1; end
                            BODY: if (addr == length[5:0]) state <= CRC_L;
                                  else begin addr <= addr + 1'b1; shift <= data; end
                            CRC_L: state <= CRC_H;
                            default: state <= END_BITS;
                        endcase
                    end
                end
            end
        end
    end
endmodule
