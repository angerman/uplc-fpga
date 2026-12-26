// P&R fixture only. Serial stimulus and observation keep every interface
// live without requiring hundreds of IO pads. Not a USB implementation.
module timing_top #(parameter CPU_ONLY=0) (
    input wire CLK, USB_P, USB_N, SPI_IO1,
    output wire LED, USB_PU, SPI_SS, SPI_SCK, SPI_IO0
);
    reg [31:0] in;
    reg [31:0] out;
    reg reset;
    always @(posedge CLK) begin
        in <= {in[30:0],USB_P};
        reset <= USB_N && in[31];
    end
    assign LED = out[31];
    generate if (CPU_ONLY) begin: cpu_test
        wire [31:0] addr, wdata, data;
        wire [3:0] mask;
        wire valid, fetch, ready, trap;
        rv32i_xip_cpu cpu(CLK,reset,valid,fetch,addr,wdata,mask,
                          fetch ? ready : USB_N,fetch ? data : in,trap);
        spi_flash_xip flash(CLK,reset,fetch,addr[23:0],data,ready,SPI_SS,SPI_SCK,SPI_IO0,SPI_IO1);
        assign USB_PU = trap ^ valid ^ (^mask);
        always @(posedge CLK)
            out <= USB_N ? (USB_P ? addr : wdata) : {out[30:0],1'b0};
    end else begin: coproc_test
        wire [7:0] mb, status;
        wire [9:0] len;
        wire busy, done, value, stream_ready;
        crypto_xip_coproc dut(CLK,reset,in[29],in[9:0],in[17:10],mb,
            in[28],in[27:20],in[19:10],busy,done,status,value,len,
            SPI_SS,SPI_SCK,SPI_IO0,SPI_IO1,in[30],in[7:0],in[8],stream_ready);
        assign USB_PU = busy;
        always @(posedge CLK)
            out <= USB_N ? {3'b0,mb,status,value,len,done,stream_ready} : {out[30:0],1'b0};
    end endgenerate
endmodule
