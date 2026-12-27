// SPDX-License-Identifier: Apache-2.0
// Endpoint zero. Only a successful status handshake commits address or
// configuration. No strings, alternate settings, remote wakeup or UART.
module usb_serial_ctrl_ep (
    input wire clk, rst,
    input wire setup, out_done, ack,
    input wire [63:0] request,
    input wire [6:0] count,
    input wire [5:0] addr,
    output reg [7:0] data,
    output wire [6:0] length,
    output reg toggle,
    output wire in_stall, out_stall,
    output reg [6:0] address,
    output reg configured,
    output wire configure,
    output reg clear_out_halt,
    output reg clear_in_halt
);
    localparam STALL=0, READ=1, LINE_OUT=2, STATUS=3, ADDRESS=4, CONFIG=5,
               LINE_STATUS=6, CLEAR_HALT=7;
    localparam DESC=0, ZERO=1, LINE=2, CURRENT=3;
    reg [2:0] stage;
    reg [1:0] source;
    reg [6:0] offset, left, value;
    reg ep_is_02, ep_is_82;
    reg [55:0] coding;
    reg [7:0] descriptor;
    wire [15:0] wanted = request[63:48];
    wire [15:0] wvalue = request[31:16];
    wire [15:0] windex = request[47:32];
    wire [6:0] index = offset + {1'b0,addr};
    assign length = left[6] ? 7'd64 : left;
    assign in_stall = stage == STALL || stage == LINE_OUT;
    assign out_stall = !((stage == READ && count == 0) ||
                         ((stage == LINE_OUT || stage == LINE_STATUS) && count == 7));
    assign configure = ack && stage == CONFIG;

    task read_bytes;
        input [1:0] kind;
        input [6:0] start, size;
        begin
            source <= kind;
            offset <= start;
            left <= wanted < {9'b0,size} ? wanted[6:0] : size;
            stage <= READ;
        end
    endtask
    always @(posedge clk) begin
        clear_out_halt <= 0;
        clear_in_halt <= 0;
        if (rst) begin
            stage <= STALL;
            configured <= 0;
            address <= 0;
            ep_is_02 <= 0;
            ep_is_82 <= 0;
            coding <= 56'h0800000001c200; // 115200, 8N1
        end else if (setup) begin
            toggle <= 1;
            left <= 0;
            value <= wvalue[6:0];
            ep_is_02 <= windex == 16'h0002;
            ep_is_82 <= windex == 16'h0082;
            stage <= STALL;
            // {bRequest,bmRequestType}
            case (request[15:0])
                16'h0680: case (wvalue)
                    16'h0100: read_bytes(DESC,80,18);
                    16'h0200: read_bytes(DESC,0,75);
                    default: stage <= STALL;
                endcase
                16'h0080,16'h0081,16'h0082: read_bytes(ZERO,0,2);
                16'h0102: if (wvalue == 0 && wanted == 0 &&
                              (windex == 16'h0000 || windex == 16'h0081 ||
                               windex == 16'h0002 || windex == 16'h0082))
                              stage <= CLEAR_HALT;
                16'h0500: if (wvalue < 128 && wanted == 0) stage <= ADDRESS;
                16'h0900: if (wvalue < 2 && wanted == 0) stage <= CONFIG;
                16'h0880: read_bytes(CURRENT,0,1);
                16'h0a81: read_bytes(ZERO,0,1);
                16'h0b01: if (wvalue == 0) stage <= STATUS;
                16'h2021: if (wanted == 7) stage <= LINE_OUT;
                16'h21a1: read_bytes(LINE,0,7);
                16'h2221: if (wanted == 0) stage <= STATUS; // DTR/RTS ignored
                default: stage <= STALL;
            endcase
        end else if (out_done && stage == LINE_OUT) begin
            stage <= LINE_STATUS;
            coding <= request[55:0];
        end else if (ack) begin
            if (stage == READ) begin
                left <= left - length;
                offset <= offset + length;
                toggle <= !toggle;
            end else begin
                if (stage == ADDRESS) address <= value;
                if (stage == CONFIG) configured <= value[0];
                if (stage == CLEAR_HALT) begin
                    clear_out_halt <= ep_is_02;
                    clear_in_halt <= ep_is_82;
                end
                stage <= STALL;
            end
        end
    end
    always @* begin
        case (source)
            DESC: data = descriptor;
            LINE: data = coding[{addr[2:0],3'b0} +: 8];
            CURRENT: data = {7'b0,configured};
            default: data = 0;
        endcase
    end

    always @(posedge clk) begin
        case (index)
            // Configuration
            7'd0: descriptor <= 8'h09;
            7'd1: descriptor <= 8'h02;
            7'd2: descriptor <= 8'h4b;
            7'd3: descriptor <= 8'h00;
            7'd4: descriptor <= 8'h02;
            7'd5: descriptor <= 8'h01;
            7'd6: descriptor <= 8'h00;
            7'd7: descriptor <= 8'h80;
            7'd8: descriptor <= 8'h32;
            // IAD
            7'd9: descriptor <= 8'h08;
            7'd10: descriptor <= 8'h0b;
            7'd11: descriptor <= 8'h00;
            7'd12: descriptor <= 8'h02;
            7'd13: descriptor <= 8'h02;
            7'd14: descriptor <= 8'h02;
            7'd15: descriptor <= 8'h01;
            7'd16: descriptor <= 8'h00;
            // Communication interface
            7'd17: descriptor <= 8'h09;
            7'd18: descriptor <= 8'h04;
            7'd19: descriptor <= 8'h00;
            7'd20: descriptor <= 8'h00;
            7'd21: descriptor <= 8'h01;
            7'd22: descriptor <= 8'h02;
            7'd23: descriptor <= 8'h02;
            7'd24: descriptor <= 8'h01;
            7'd25: descriptor <= 8'h00;
            // CDC 1.10
            7'd26: descriptor <= 8'h05;
            7'd27: descriptor <= 8'h24;
            7'd28: descriptor <= 8'h00;
            7'd29: descriptor <= 8'h10;
            7'd30: descriptor <= 8'h01;
            // Call management
            7'd31: descriptor <= 8'h05;
            7'd32: descriptor <= 8'h24;
            7'd33: descriptor <= 8'h01;
            7'd34: descriptor <= 8'h00;
            7'd35: descriptor <= 8'h01;
            // ACM
            7'd36: descriptor <= 8'h04;
            7'd37: descriptor <= 8'h24;
            7'd38: descriptor <= 8'h02;
            7'd39: descriptor <= 8'h02;
            // Union
            7'd40: descriptor <= 8'h05;
            7'd41: descriptor <= 8'h24;
            7'd42: descriptor <= 8'h06;
            7'd43: descriptor <= 8'h00;
            7'd44: descriptor <= 8'h01;
            // EP1 interrupt IN
            7'd45: descriptor <= 8'h07;
            7'd46: descriptor <= 8'h05;
            7'd47: descriptor <= 8'h81;
            7'd48: descriptor <= 8'h03;
            7'd49: descriptor <= 8'h10;
            7'd50: descriptor <= 8'h00;
            7'd51: descriptor <= 8'h10;
            // Data interface
            7'd52: descriptor <= 8'h09;
            7'd53: descriptor <= 8'h04;
            7'd54: descriptor <= 8'h01;
            7'd55: descriptor <= 8'h00;
            7'd56: descriptor <= 8'h02;
            7'd57: descriptor <= 8'h0a;
            7'd58: descriptor <= 8'h00;
            7'd59: descriptor <= 8'h00;
            7'd60: descriptor <= 8'h00;
            // EP2 bulk OUT
            7'd61: descriptor <= 8'h07;
            7'd62: descriptor <= 8'h05;
            7'd63: descriptor <= 8'h02;
            7'd64: descriptor <= 8'h02;
            7'd65: descriptor <= 8'h40;
            7'd66: descriptor <= 8'h00;
            7'd67: descriptor <= 8'h00;
            // EP2 bulk IN
            7'd68: descriptor <= 8'h07;
            7'd69: descriptor <= 8'h05;
            7'd70: descriptor <= 8'h82;
            7'd71: descriptor <= 8'h02;
            7'd72: descriptor <= 8'h40;
            7'd73: descriptor <= 8'h00;
            7'd74: descriptor <= 8'h00;
            // Device, development VID:PID 1209:2101
            7'd80: descriptor <= 8'h12;
            7'd81: descriptor <= 8'h01;
            7'd82: descriptor <= 8'h00;
            7'd83: descriptor <= 8'h02;
            7'd84: descriptor <= 8'hef;
            7'd85: descriptor <= 8'h02;
            7'd86: descriptor <= 8'h01;
            7'd87: descriptor <= 8'h40;
            7'd88: descriptor <= 8'h09;
            7'd89: descriptor <= 8'h12;
            7'd90: descriptor <= 8'h01;
            7'd91: descriptor <= 8'h21;
            7'd92: descriptor <= 8'h00;
            7'd93: descriptor <= 8'h01;
            7'd94: descriptor <= 8'h00;
            7'd95: descriptor <= 8'h00;
            7'd96: descriptor <= 8'h00;
            7'd97: descriptor <= 8'h01;
            default: descriptor <= 0;
        endcase
    end
endmodule
