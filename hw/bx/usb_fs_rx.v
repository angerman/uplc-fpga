// SPDX-License-Identifier: Apache-2.0
// 4x FS receiver. Re-center on every J/K transition. The CRC registers
// run over the unstuffed bits following PID, including the received CRC.
module usb_fs_rx (
    input wire clk, rst, driving, dp, dn,
    output wire bus_reset,
    output reg sync, valid, done, good,
    output reg [7:0] data,
    output reg token_crc_ok, data_crc_ok
);
    (* async_reg = "true" *) reg [1:0] p, n;
    always @(posedge clk) begin
        p <= {p[0],dp};
        n <= {n[0],dn};
    end
    wire j = p[1] && !n[1];
    wire k = n[1] && !p[1];
    wire se0 = !(p[1] || n[1]);
    reg [6:0] low_time;
    assign bus_reset = low_time == 7'd120;
    always @(posedge clk)
        if (rst || !se0 || driving) low_time <= 0;
        else if (!bus_reset) low_time <= low_time + 1'b1;

    reg active, prev, nrzi, synced, have_pid, bad;
    reg [1:0] phase;
    reg [2:0] ones, idx;
    reg [7:0] shift;
    reg [4:0] crc5;
    reg [15:0] crc16;
    // Commit the residue tests one clock after each complete octet.
    // A stretched last symbol may start another octet but cannot commit it.
    always @(posedge clk)
        if (valid) begin
            token_crc_ok <= crc5 == 5'h06;
            data_crc_ok <= crc16 == 16'hb001;
        end

    // USB 2.0 7.1.9.1: only unchanging line state (decoded ones)
    // may follow a whole byte. A real sixth one at the byte boundary
    // still requires a stuffed zero. A sixth one from dribble does not.
    wire tail_ok = idx <= ones && !(idx == 0 && ones == 6);
    // Count consecutive SE0 samples, independent of recovered bit phase.
    // 82 ns receiver minimum rounds to four clocks at 48 MHz. Allow
    // another half bit beyond nominal, but reject prolonged SE0.
    wire width_ok = low_time >= 4 && low_time <= 10;
    wire decoded = j == nrzi;
    wire [7:0] octet = {decoded,shift[7:1]};
    always @(posedge clk) begin
        valid <= 0;
        sync <= 0;
        done <= 0;
        prev <= j;
        if (rst || driving || bus_reset) active <= 0;
        else if (!active) begin
            if (k) begin
                active <= 1;
                nrzi <= 1;
                phase <= 0;
                idx <= 0;
                ones <= 0;
                synced <= 0;
                have_pid <= 0;
                bad <= 0;
                crc5 <= 5'h1f;
                crc16 <= 16'hffff;
            end
        end else if (se0) begin
            // low_time continues counting while NRZI and CRC are frozen.
        end else if (low_time != 0) begin
            active <= 0;
            done <= synced;
            good <= j && width_ok && !bad && have_pid && tail_ok;
        end else if (j != prev) phase <= 0;
        else begin
            phase <= phase + 1'b1;
            if (phase == 1) begin
                if (!j && !k) bad <= 1;
                else begin
                    nrzi <= j;
                    if (ones == 6) begin
                        ones <= 0;
                        if (decoded) bad <= 1;
                    end else begin
                        ones <= decoded ? ones + 1'b1 : 0;
                        shift <= octet;
                        idx <= idx + 1'b1;
                        if (have_pid) begin
                            crc5 <= (crc5 >> 1) ^ ((crc5[0]^decoded) ? 5'h14 : 5'b0);
                            crc16 <= (crc16 >> 1) ^ ((crc16[0]^decoded) ? 16'ha001 : 16'b0);
                        end
                        if (idx == 7) begin
                            if (!synced) begin
                                if (octet != 8'h80) active <= 0;
                                else begin synced <= 1; sync <= 1; end
                            end else begin
                                have_pid <= 1;
                                valid <= 1;
                                data <= octet;
                            end
                        end
                    end
                end
            end
        end
    end
endmodule
