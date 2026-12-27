// SPDX-License-Identifier: Apache-2.0
// 4x FS receiver. Tolerates 1-clock SE0/SE1 J<->K crossover glitches from
// differential rise/fall skew while rejecting invalid EOPs. Re-centers on
// every valid J/K transition so sampling stays 1..2 clocks into each bit.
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
    wire se0 = !p[1] && !n[1];
    wire se1 = p[1] && n[1];
    reg [6:0] low_time;
    reg low_nz, low_ge2, bus_reset_r, prev_se1;
    assign bus_reset = bus_reset_r;
    always @(posedge clk) begin
        if (rst || !se0 || driving) begin
            low_time <= 0;
            low_nz <= 0;
            low_ge2 <= 0;
            bus_reset_r <= 0;
        end else if (!bus_reset_r) begin
            low_time <= low_time + 1'b1;
            low_nz <= 1'b1;
            low_ge2 <= low_nz;
            bus_reset_r <= low_time == 7'd119;
        end
    end

    reg active, prev_j, nrzi, synced, have_pid, bad;
    reg [1:0] phase;
    reg [3:0] ones;
    reg [2:0] idx;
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
    wire tail_ok = {1'b0,idx} <= ones && !(idx == 0 && ones == 6);
    // Count consecutive SE0 samples, independent of recovered bit phase.
    // 82 ns receiver minimum rounds to four clocks at 48 MHz. Allow
    // another half bit beyond nominal, but reject prolonged SE0.
    wire width_ok = low_time >= 4 && low_time <= 10;
    wire decoded = j == nrzi;
    wire [7:0] octet = {decoded,shift[7:1]};
    wire low_is1 = low_nz && !low_ge2;
    wire crossover = (low_is1 || prev_se1) && ((prev_j && k) || (!prev_j && j));
    wire eop_end = low_ge2 || (low_is1 && !crossover);
    wire edge_clean = (j || k) && (j != prev_j) && !low_nz && !prev_se1;
    always @(posedge clk) begin
        valid <= 0;
        sync <= 0;
        done <= 0;
        prev_se1 <= se1 && !rst && !driving;
        if (rst || driving || bus_reset_r) active <= 0;
        else if (!active) begin
            if (k) begin
                active <= 1;
                nrzi <= 1;
                prev_j <= 0;
                phase <= 2'd1;
                idx <= 0;
                ones <= 0;
                synced <= 0;
                have_pid <= 0;
                bad <= 0;
                crc5 <= 5'h1f;
                crc16 <= 16'hffff;
            end
        end else if (se0) begin
            // 1-clock SE0 may be a J<->K crossover glitch; arm phase=1 so the
            // opposite state is sampled immediately next clock. Prolonged SE0
            // freezes NRZI and CRC until EOP completes.
            if (!low_nz) phase <= 2'd1;
        end else if (eop_end) begin
            active <= 0;
            done <= synced;
            good <= j && width_ok && !bad && have_pid && tail_ok;
        end else if (se1) begin
            if (prev_se1) bad <= 1;
            else phase <= 2'd1;
        end else if (prev_se1 && !crossover) begin
            bad <= 1;
        end else if (edge_clean) begin
            prev_j <= j;
            phase <= 2'd1;
        end else begin
            if (crossover) prev_j <= j;
            phase <= phase + 1'b1;
            if (phase == 2'd1) begin
                nrzi <= j;
                if (ones >= 6) begin
                    if (!decoded && ones == 6) ones <= 0;
                    else begin
                        bad <= 1;
                        if (ones == 4'd10) active <= 0;
                        else ones <= ones + 1'b1;
                    end
                end else begin
                    ones <= decoded ? ones + 1'b1 : 4'd0;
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
endmodule
