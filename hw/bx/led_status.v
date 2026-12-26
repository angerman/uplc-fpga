// SPDX-License-Identifier: Apache-2.0
// One tick is 1/32 s. Restart the phase on each mode change.
module led_status #(
    parameter integer TICK_CYCLES = 500000
) (
    input wire clk, rst, exec_busy, exec_done,
    input wire [7:0] res_status,
    output wire LED
);
    localparam IDLE=0, RUN=1, ACCEPT=2, REJECT=3;
    reg [1:0] mode;
    reg [5:0] phase;
    reg [20:0] divider;
    wire tick = divider == TICK_CYCLES[20:0] - 1'b1;
    always @(posedge clk) begin
        if (rst || exec_done || (exec_busy && mode != RUN) ||
            (!exec_busy && mode == RUN)) begin
            divider <= 0;
            phase <= 0;
            if (rst) mode <= IDLE;
            else if (exec_done) mode <= res_status == 0 ? ACCEPT : REJECT;
            else mode <= exec_busy ? RUN : IDLE;
        end else if (tick) begin
            divider <= 0;
            phase <= phase + 1'b1;
            if ((mode == ACCEPT && phase == 47) ||
                (mode == REJECT && phase == 63)) begin
                mode <= IDLE;
                phase <= 0;
            end
        end else divider <= divider + 1'b1;
    end
    assign LED = mode == RUN ? !phase[0] :
                 mode == ACCEPT ? 1'b1 :
                 mode == REJECT ? (!phase[1] && phase[3:2] != 3) :
                 phase[4:2] == 0;
endmodule
