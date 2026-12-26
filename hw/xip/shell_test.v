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
    reg valid=0, last=0;
    reg [7:0] octet=0;
    wire ready;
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
        .stream_valid(valid),.stream_last(last),.stream_byte(octet),.stream_ready(ready)
    );
    spi_flash_model flash(clk,rst,cs,sck,mosi,miso);
    reg [7:0] message[0:497], record[0:1562];
    integer msg_len;
    task launch(input [7:0] id);
        reg [111:0] header;
        integer i, n;
        begin
            n = id==225 ? msg_len : 3;
            header = {8'd0,8'd2,8'd1,id,56'd0,8'd4,n[7:0],n[15:8]};
            for (i=0;i<14+n;i=i+1) begin
                wr=1; addr=i[9:0];
                if (i<14) begin data=header[111:104]; header=header<<8; end
                else if (id==225) data=message[i-14];
                else data=8'h61+i[7:0]-14;
                @(negedge clk);
            end
            wr=0; len=14+n[9:0]; start=1;
            @(negedge clk);
            start=0;
            if (!busy || done) $fatal(1,"start %d",id);
        end
    endtask
    task complete;
        begin
            while (!done) begin
                if (!busy) $fatal(1,"lost busy");
                @(negedge clk);
            end
            if (busy || ready) $fatal(1,"active after completion");
            @(negedge clk);
            if (done || busy || ready) $fatal(1,"completion pulse");
        end
    endtask
    task hash(input [7:0] id, input [15:0] size, input [255:0] digest);
        integer i;
        begin
            launch(id);
            complete();
            if (status!=0 || kind!=4 || count!=size) $fatal(1,"digest metadata %d",id);
            for (i=0;i<size;i=i+1) begin
                read_addr=i[8:0]; @(negedge clk);
                if (value!==digest[255:248]) $fatal(1,"digest %d byte %d",id,i);
                digest=digest<<8;
            end
        end
    endtask

    // Drive one byte until accepted. Pause the producer at chunk boundaries
    // until the verifier is waiting, then resume with a held valid byte.
    task verify_fn(input bit tamper, input bit empty_final);
        integer i, stalls;
        begin
            launch(225);
            stalls=0;
            for (i=0;i<1563;i=i+1) begin
                if (i!=0 && i%508==0) begin
                    valid=0;
                    while (!ready && !done) @(negedge clk);
                    repeat (7) @(negedge clk);
                end
                valid=1;
                octet=record[i] ^ {7'd0,tamper && i==897+85};
                last=i==1562 && !empty_final;
                while (!ready && !done) begin
                    stalls=stalls+1;
                    @(negedge clk);
                end
                if (!busy || done) $fatal(1,"early FN completion at %d",i);
                @(negedge clk);
            end
            valid=0; last=0;
            if (empty_final) begin
                repeat (5) @(negedge clk);
                last=1; @(negedge clk); last=0;
            end
            complete();
            if (stalls==0 || status!=0 || kind!=2 || result!={63'd0,!tamper})
                $fatal(1,"FN status %d kind %d result %d",status,kind,result);
            $display("PASS FN-DSA-512 1563 bytes tampered=%b empty_final=%b stalls=%d",tamper,empty_final,stalls);
        end
    endtask
    task stream_edges;
        begin
            launch(225);
            while (!ready && !done) @(negedge clk);
            if (!ready) $fatal(1,"stream never ready, status %d",status);
            soft_reset=1; #1;
            if (ready) $fatal(1,"ready during eng_reset");
            @(negedge clk); soft_reset=0;
            if (busy || done || ready) $fatal(1,"reset did not abort stream");
            launch(225);
            last=1; @(negedge clk); last=0;
            repeat (100000) begin
                if (done) break;
                @(negedge clk);
            end
            if (!done || status!=0 || kind!=2 || result!=0) $fatal(1,"empty FINAL");
            launch(225);
            octet=0; valid=1;
            while (!ready && !done) @(negedge clk);
            if (!ready) $fatal(1,"stream never ready, status %d",status);
            @(negedge clk);
            // Invalid first byte. Producer still has data queued.
            octet=9;
            complete();
            valid=0;
            if (status!=0 || kind!=2 || result!=0) $fatal(1,"early rejection");
        end
    endtask

    reg sel=1, ck=0, si=0;
    wire so;
    spi_flash_model model(clk,rst,sel,ck,si,so);
    task command(input [7:0] op, input bit asleep);
        reg [39:0] cmd;
        reg [31:0] word_read, expected;
        integer i, bits;
        begin
            cmd={op,24'h050000,8'd0};
            bits=op==11 ? 40 : op==3 ? 32 : 8;
            sel=0;
            for (i=0;i<bits;i=i+1) begin
                si=cmd[39]; cmd=cmd<<1;
                @(negedge clk); ck=1; @(negedge clk); ck=0;
            end
            if (bits>8) begin
                for (i=0;i<32;i=i+1) begin
                    @(negedge clk); word_read={word_read[30:0],so}; ck=1;
                    @(negedge clk); ck=0;
                end
                expected=asleep ? 32'hffffffff :
                    {model.mem['h50000],model.mem['h50001],model.mem['h50002],model.mem['h50003]};
                if (word_read!==expected) $fatal(1,"SPI %h got %h expected %h",op,word_read,expected);
            end
            sel=1;
            @(negedge clk);
        end
    endtask

    // Bound simulated time too, so a stuck handshake gives a useful failure.
    initial begin
        repeat (100000000) @(posedge clk);
        $fatal(1,"shell timeout, status %d busy %b ready %b",status,busy,ready);
    end
    integer fd;
    initial begin
        fd=$fopen("build/fn.bin","rb");
        msg_len=$fread(message,fd);
        $fclose(fd);
        fd=$fopen("build/fn.stream","rb");
        if (msg_len<=0 || $fread(record,fd)!=1563) $fatal(1,"FN fixture");
        $fclose(fd);
        repeat (2) @(negedge clk);
        rst=0;
        // Missing release, short recovery, normal wake, and warm wake.
        command(3,1); command(11,1);
        command('hab,0); command(3,1);
        command('hab,0); repeat (128) @(negedge clk); command(11,0);
        command('hb9,0); command(3,1);
        command('hab,0); repeat (128) @(negedge clk); command(3,0);
        start=1; @(negedge clk); start=0;
        if (!done || status!=7) $fatal(1,"empty frame");
        stream_edges();
        hash(18,32,256'hba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad);
        hash(19,32,256'h3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532);
        hash(71,32,256'h4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45);
        hash(86,20,{160'h8eb208f7e05d987a9b044a8e98c6b087f15a0bfc,96'd0});
        launch(255); complete();
        if (status!=6 || kind!=0 || result!=255) $fatal(1,"unsupported");
        verify_fn(0,0);
        verify_fn(0,1);
        verify_fn(1,0);
        $display("PASS shell, streaming and SPI");
        $finish;
    end
endmodule
