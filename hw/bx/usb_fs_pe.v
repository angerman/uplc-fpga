// SPDX-License-Identifier: Apache-2.0
// One transaction at a time. A token arms exactly the next packet.
// Packet bytes include the two CRC octets until EOP proves their position.
module usb_fs_pe (
    input wire clk, rst,
    output wire rx_valid,
    output wire [7:0] rx_data,
    input wire rx_ready,
    input wire tx_valid,
    input wire [7:0] tx_data,
    output wire tx_ready,
    output wire usb_configured,
    input wire sync, valid, done, good, token_crc_ok, data_crc_ok,
    input wire [7:0] byte_in,
    output wire start,
    output reg [3:0] pid_out,
    output reg [6:0] length,
    input wire [5:0] addr,
    output wire [7:0] byte_out
);
    localparam OUT=4'h1, IN=4'h9, SETUP=4'hd, DATA0=4'h3, DATA1=4'hb,
               ACK=4'h2, NAK=4'ha, STALL=4'he;
    reg [3:0] pid;
    reg have_pid, pid_ok;
    reg [6:0] received;
    reg [63:0] request;
    wire [6:0] count = received - 7'd2;
    wire [3:0] ep = request[10:7];
    wire [6:0] address;
    // RX publishes CRC residues for complete octets only. Qualify them
    // with the PID and byte count of this packet at the SE0-to-J edge.
    wire packet = done && good && have_pid && pid_ok;
    wire token = packet && received == 2 && token_crc_ok && request[6:0] == address;
    wire in_token = token && pid == IN;
    wire payload = packet && data_crc_ok && received >= 2 && received <= 66 &&
                   (pid == DATA0 || pid == DATA1);
    wire host_ack = packet && pid == ACK && received == 0;
    always @(posedge clk) begin
        if (rst || sync || done) begin
            have_pid <= 0;
            pid_ok <= 0;
            received <= 0;
        end else if (valid) begin
            if (!have_pid) begin
                pid <= byte_in[3:0];
                pid_ok <= byte_in[7:4] == ~byte_in[3:0];
                have_pid <= 1;
            end else begin
                if (received < 8) request[{received[2:0],3'b0} +: 8] <= byte_in;
                if (received < 67) received <= received + 1'b1;
            end
        end
    end

    localparam NONE=0, SET=1, CTRL_OUT=2, BULK_OUT=3, CTRL_IN=4, BULK_IN=5, IRQ_IN=6;
    reg [2:0] transaction;
    wire setup = transaction == SET && payload && pid == DATA0 && count == 8;
    wire ctrl_out = transaction == CTRL_OUT && payload && pid == DATA1;
    wire ctrl_stall, out_stall, ctrl_toggle, configure, clear_out_halt, clear_in_halt;
    wire [6:0] ctrl_len, bulk_len;
    wire [7:0] ctrl_data, bulk_data;
    usb_serial_ctrl_ep ctrl (
        .clk(clk), .rst(rst), .request(request), .count(count),
        .setup(setup), .out_done(ctrl_out && !out_stall),
        .ack(host_ack && transaction == CTRL_IN),
        .addr(addr), .data(ctrl_data), .length(ctrl_len), .toggle(ctrl_toggle),
        .in_stall(ctrl_stall), .out_stall(out_stall), .address(address),
        .configured(usb_configured), .configure(configure),
        .clear_out_halt(clear_out_halt), .clear_in_halt(clear_in_halt)
    );

    wire room, out_toggle, in_toggle, available;
    reg accepting;
    wire duplicate = pid[3] != out_toggle;
    wire bulk_out = transaction == BULK_OUT && payload;
    wire bulk_poll = in_token && ep == 2 && usb_configured;
    wire write = transaction == BULK_OUT && accepting && valid && have_pid &&
                 received < 64;
    usb_uart_bridge_ep bulk (
        .clk(clk), .rst(rst || !usb_configured || configure),
        .wr(write), .wr_addr(received[5:0]), .wr_data(byte_in),
        .commit(bulk_out && accepting && !duplicate), .count(count),
        .room(room), .out_toggle(out_toggle),
        .poll(bulk_poll), .ack(host_ack && transaction == BULK_IN), .done_rx(done),
        .clear_out_halt(clear_out_halt), .clear_in_halt(clear_in_halt),
        .in_toggle(in_toggle), .available(available), .length(bulk_len),
        .addr(addr), .data(bulk_data),
        .rx_valid(rx_valid), .rx_data(rx_data), .rx_ready(rx_ready),
        .tx_valid(tx_valid), .tx_data(tx_data), .tx_ready(tx_ready)
    );

    // EP1 reports DCD and DSR once per configuration (SERIAL_STATE).
    reg notify;
    localparam [79:0] SERIAL_STATE = 80'h000300020000000020a1;
    assign byte_out = transaction == BULK_IN ? bulk_data :
                      transaction == IRQ_IN ? SERIAL_STATE[{addr[3:0],3'b0} +: 8] : ctrl_data;
    reg [3:0] delay;
    assign start = delay == 1;
    task respond;
        input [3:0] reply;
        input [6:0] size;
        input [2:0] follow;
        begin
            pid_out <= reply;
            length <= size;
            transaction <= follow;
            // RX pad synchronizer + EOP detection + turnaround > 2 bit times.
            delay <= 9;
        end
    endtask
    always @(posedge clk) begin
        if (rst) begin
            transaction <= NONE;
            delay <= 0;
            notify <= 0;
        end else begin
            if (configure) notify <= 1;
            if (delay != 0) delay <= delay - 1'b1;
            if (done) begin
                transaction <= NONE;
                if (token && pid == SETUP && ep == 0) transaction <= SET;
                else if (token && pid == OUT) begin
                    if (ep == 0) transaction <= CTRL_OUT;
                    else if (ep == 2 && usb_configured) begin
                        transaction <= BULK_OUT;
                        accepting <= room;
                    end
                end else if (in_token) begin
                    if (ep == 0 && !ctrl_stall)
                        respond(ctrl_toggle ? DATA1 : DATA0,ctrl_len,CTRL_IN);
                    else if (bulk_poll && available)
                        respond(in_toggle ? DATA1 : DATA0,bulk_len,BULK_IN);
                    else if (ep == 1 && usb_configured && notify)
                        respond(DATA0,10,IRQ_IN);
                    else if ((ep == 1 || ep == 2) && usb_configured)
                        respond(NAK,0,NONE);
                    else respond(STALL,0,NONE);
                end else if (setup) respond(ACK,0,NONE);
                else if (ctrl_out) respond(out_stall ? STALL : ACK,0,NONE);
                else if (bulk_out) respond(duplicate || accepting ? ACK : NAK,0,NONE);
                else if (host_ack && transaction == IRQ_IN) notify <= 0;
            end
        end
    end
endmodule
