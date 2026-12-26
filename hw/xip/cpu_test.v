// A single FENCE must retire before the unsupported encoding traps.
`timescale 1ns/1ps
module cpu_test;
    reg clk=0, rst=1;
    always #5 clk = !clk;
    wire fetch, trap;
    wire [31:0] addr;
    wire [31:0] ins = addr == 32'h50000 ? 32'h0000000f : 32'h0000700f;
    rv32i_xip_cpu cpu(.clk(clk), .rst(rst), .addr(addr), .fetch(fetch),
        .ready(1'b1), .rdata(ins), .trap(trap), .valid(), .wdata(), .wstrb());
    integer fetched=0;
    initial begin
        repeat (2) @(negedge clk);
        rst=0;
        repeat (30) begin
            @(negedge clk);
            if (fetch) begin
                if (addr != 32'h50000 + 4*fetched || fetched >= 2)
                    $fatal(1,"unexpected fetch at %h after MISC-MEM",addr);
                fetched=fetched+1;
            end
        end
        if (fetched!=2 || !trap || cpu.pc!=32'h50004)
            $fatal(1,"FENCE must retire and reserved funct3 must fault");
        $display("PASS FENCE and reserved MISC-MEM");
        $finish;
    end
endmodule
