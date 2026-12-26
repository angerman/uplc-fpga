// Simulation-only exerciser for the section 5 engine and SPI ROM model.
`timescale 1ns/1ps
module shell_test;
    reg clk=0, rst=1, soft_reset=0, wr=0, start=0;
    reg [9:0] addr=0, len=0;
    reg [7:0] data=0;
    reg [8:0] read_addr=0;
    wire [7:0] value, status, kind;
    wire [15:0] count;
    wire [63:0] result;
    wire busy, done, cs, sck, mosi, miso;
    always #5 clk = !clk;
    pq_xip_engine engine (
        .clk(clk),.rst(rst),.eng_reset(soft_reset),
        .load_wr_en(1'b0),.load_wr_addr(16'd0),.load_wr_data(8'd0),.load_overflow(),
        .arg_wr_en(wr),.arg_wr_addr(addr),.arg_wr_data(data),
        .exec_start(start),.exec_arg_len(len),.exec_busy(busy),.exec_done(done),
        .res_status(status),.res_val_type(kind),.res_val_len(count),.res_val_i64(result),
        .res_steps(),.res_peak_heap(),.res_peak_stack(),
        .res_rd_addr(read_addr),.res_rd_data(value),
        .spi_ss(cs),.spi_sck(sck),.spi_mosi(mosi),.spi_miso(miso),
        .stream_valid(1'b0),.stream_last(1'b0),.stream_byte(8'd0),.stream_ready()
    );
    spi_flash_model flash(cs,sck,mosi,miso);
    reg [135:0] frame;
    reg [255:0] digest;
    integer i;
    task execute;
        input [7:0] id;
        begin
            frame = {8'd0,8'd2,8'd1,id,56'd0,8'd4,16'h0300,24'h616263};
            for (i=0;i<17;i=i+1) begin
                wr=1; addr=i[9:0]; data=frame[135:128]; frame=frame<<8;
                @(negedge clk);
            end
            wr=0; len=17; start=1;
            @(negedge clk);
            start=0;
            while (!done) begin
                if (!busy) $fatal(1,"lost busy");
                @(negedge clk);
            end
            @(negedge clk);
            if (done || busy) $fatal(1,"completion pulse");
        end
    endtask

    reg sel=1, ck=0, si=0;
    wire so;
    spi_flash_model model(sel,ck,si,so);
    reg [39:0] cmd;
    reg [31:0] first;
    initial begin
        repeat (2) @(negedge clk);
        // Read the first instruction with the fast-read dummy byte.
        cmd = 40'h0b05000000;
        sel=0;
        for (i=0;i<40;i=i+1) begin
            si=cmd[39]; cmd=cmd<<1;
            #2 ck=1; #2 ck=0;
        end
        for (i=0;i<32;i=i+1) begin
            #2 first={first[30:0],so}; ck=1; #2 ck=0;
        end
        sel=1;
        if (first !== {model.mem['h50000],model.mem['h50001],model.mem['h50002],model.mem['h50003]})
            $fatal(1,"fast read");
        @(negedge clk); rst=0;
        start=1; @(negedge clk); start=0;
        if (!done || status!=7) $fatal(1,"empty frame");
        execute(19);
        if (status!=0 || kind!=4 || count!=32) $fatal(1,"wrong digest metadata");
        digest=256'h3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532;
        for (i=0;i<32;i=i+1) begin
            read_addr=i[8:0]; @(negedge clk);
            if (value!=digest[255:248]) $fatal(1,"wrong digest byte %d",i);
            digest=digest<<8;
        end
        execute(255);
        if (status!=6 || kind!=0 || result!=255) $fatal(1,"unsupported");
        $display("PASS shell and SPI fast read");
        $finish;
    end
endmodule
