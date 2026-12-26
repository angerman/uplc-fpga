// SPDX-License-Identifier: Apache-2.0
// One-entry asynchronous mailbox. Both local resets cover the same link
// reset event. The source holds payload through acknowledgement. Request
// and data traverse two registers, with an extra settling edge on capture.
module cdc_byte_sync (
    input wire src_clk, src_rst,
    input wire src_valid,
    input wire [7:0] src_data,
    output wire src_ready,
    input wire dst_clk, dst_rst,
    output reg dst_valid,
    output reg [7:0] dst_data,
    input wire dst_ready
);
    reg request, ack;
    reg [7:0] payload;
    (* async_reg = "true" *) reg [1:0] ack_sync;
    (* async_reg = "true" *) reg [2:0] req_sync;
    (* async_reg = "true" *) reg [7:0] meta, settled;
    assign src_ready = !src_rst && request == ack_sync[1];
    always @(posedge src_clk) begin
        if (src_rst) begin
            request <= 0;
            ack_sync <= 0;
        end else begin
            ack_sync <= {ack_sync[0],ack};
            if (src_valid && src_ready) begin
                payload <= src_data;
                request <= !request;
            end
        end
    end
    always @(posedge dst_clk) begin
        meta <= payload;
        settled <= meta;
        if (dst_rst) begin
            req_sync <= 0;
            dst_valid <= 0;
            ack <= 0;
        end else begin
            req_sync <= {req_sync[1:0],request};
            if (dst_valid && dst_ready) begin
                dst_valid <= 0;
                ack <= req_sync[2];
            end else if (!dst_valid && req_sync[2] != ack) begin
                dst_data <= settled;
                dst_valid <= 1;
            end
        end
    end
endmodule
