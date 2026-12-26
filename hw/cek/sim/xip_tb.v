// SPDX-License-Identifier: Apache-2.0
// Optional integration check against Track 2 firmware and its SPI flash model.
module xip_tb;
    reg clk=0, rst=1, wr=0, start=0;
    always #1 clk = !clk;
    reg [15:0] addr;
    reg [8:0] rd;
    reg [7:0] image [0:30];
    wire [7:0] data, status, kind;
    wire [15:0] len;
    wire done, ss, sck, mosi, miso;
    uplc_cek_engine #(.ENABLE_SHA256(0),.ENABLE_BLAKE2B(0),.ENABLE_XIP(1)) engine(
        .clk(clk),.rst(rst),.eng_reset(1'b0),.load_wr_en(wr),.load_wr_addr(addr),
        .load_wr_data(image[addr[4:0]]),.load_overflow(),.arg_wr_en(1'b0),
        .arg_wr_addr(10'd0),.arg_wr_data(8'd0),.exec_start(start),.exec_arg_len(10'd0),
        .exec_busy(),.exec_done(done),.res_status(status),.res_val_type(kind),
        .res_val_i64(),.res_val_len(len),.res_steps(),.res_peak_heap(),.res_peak_stack(),
        .res_rd_addr(rd),.res_rd_data(data),
        .spi_ss(ss),.spi_sck(sck),.spi_mosi(mosi),.spi_miso(miso));
    spi_flash_model #(.FILE(`CEK_FLASH)) flash(ss,sck,mosi,miso);

    task check;
        input [7:0] tag;
        input [15:0] size;
        input [255:0] expected;
        begin
            image[16] = tag;
            wr = 1;
            for (addr=0; addr<31; addr=addr+1) @(negedge clk);
            wr = 0;
            start = 1;
            @(negedge clk);
            start = 0;
            while (!done) @(negedge clk);
            if ({status,kind,len} !== {8'd0,8'd4,size})
                $fatal(1, "tag %d status %d kind %d length %d",tag,status,kind,len);
            for (rd=0; rd<size; rd=rd+1) begin
                @(negedge clk);
                if (data !== expected[255:248]) $fatal(1, "tag %d byte %d",tag,rd);
                expected = expected << 8;
            end
            $display("XIP tag %d passed", tag);
        end
    endtask

    integer i;
    initial begin
        // The flash model computes header length before receiving the
        // command byte. Initialize its shift register in four-state sims.
        flash.command = 0;
        // Apply (Builtin tag) (ConstBS "abc")
        for (i=0; i<31; i=i+1) image[i]=0;
        {image[0],image[1],image[2],image[3]}="UIMG";
        image[4]=1; image[6]=2; image[8]=3; image[14]=3;
        image[19]=8'h70; image[21]=8'h30; image[23]=8'h41;
        image[25]=8'h10; image[27]=8'h30;
        {image[28],image[29],image[30]}="abc";
        repeat (5) @(negedge clk);
        rst=0;
        check(86,20,{160'h8eb208f7e05d987a9b044a8e98c6b087f15a0bfc,96'd0});
        check(19,32,256'h3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532);
        check(71,32,256'h4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45);
        $finish;
    end
    initial #100000000 $fatal(1,"XIP timeout");
endmodule
