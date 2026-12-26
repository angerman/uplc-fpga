// tb_bigint: file-driven Verilator testbench for bigint_alu.
// Vector line: opcode dz ovf cmp  A[MAX-1:0] (LSW first, %h)  B[...]  R[...]
// For EQ/LT/LE the R limbs are ignored; cmp is checked only for those ops.
// Run: sim +VECTORS=file.txt  (MAX_LIMBS via -GMAX_LIMBS=8|16)
`timescale 1ns/1ps
module tb_bigint #(parameter integer MAX_LIMBS = 8) ();
    reg clk = 1'b0, rst = 1'b1;
    reg op_wr_en = 1'b0, op_wr_sel = 1'b0;
    reg [3:0] op_wr_idx = 4'd0;
    reg [31:0] op_wr_data = 32'd0;
    reg start = 1'b0;
    reg [3:0] opcode = 4'd0;
    wire busy, done, err_div_zero, err_overflow, cmp_result;
    reg [3:0] res_rd_idx = 4'd0;
    wire [31:0] res_rd_data;

    bigint_alu #(.MAX_LIMBS(MAX_LIMBS)) dut (
        .clk(clk), .rst(rst),
        .op_wr_en(op_wr_en), .op_wr_sel(op_wr_sel),
        .op_wr_idx(op_wr_idx), .op_wr_data(op_wr_data),
        .start(start), .opcode(opcode),
        .busy(busy), .done(done),
        .err_div_zero(err_div_zero), .err_overflow(err_overflow),
        .cmp_result(cmp_result),
        .res_rd_idx(res_rd_idx), .res_rd_data(res_rd_data));

    always #5 clk = ~clk;

    integer fd, code, ntest, nfail, tnum;
    reg eof_flag;
    integer v_op, v_dz, v_ovf, v_cmp, i, timeout;
    reg [1023:0] fname;
    reg [31:0] avec [0:15];
    reg [31:0] bvec [0:15];
    reg [31:0] rvec [0:15];
    reg [31:0] got;

    task load_op;
        input sel;
        integer k;
        begin
            for (k = 0; k < MAX_LIMBS; k = k + 1) begin
                @(negedge clk);
                op_wr_en = 1'b1; op_wr_sel = sel; op_wr_idx = k[3:0];
                op_wr_data = sel ? bvec[k] : avec[k];
            end
            @(negedge clk);
            op_wr_en = 1'b0;
        end
    endtask

    initial begin
        nfail = 0; ntest = 0; tnum = 0; eof_flag = 0;
        if (!$value$plusargs("VECTORS=%s", fname)) begin
            $display("FAIL: no +VECTORS=path");
            $fatal(1, "missing vectors");
        end
        fd = $fopen(fname, "r");
        if (fd == 0) begin $display("FAIL: cannot open %0s", fname); $fatal(1, "open"); end
        repeat (3) @(negedge clk);
        rst = 1'b0;
        while (!eof_flag) begin
            code = $fscanf(fd, "%d %d %d %d", v_op, v_dz, v_ovf, v_cmp);
            if (code != 4) begin
                if (code != 0) begin
                    if (!$feof(fd)) begin $display("FAIL: parse header code=%0d at test %0d", code, tnum); nfail = nfail + 1; end
                end
                eof_flag = 1;
            end
            if (!eof_flag) begin
            for (i = 0; i < MAX_LIMBS; i = i + 1) begin
                code = $fscanf(fd, "%h", avec[i]);
                if (code != 1) begin $display("FAIL: parse A test %0d", tnum); nfail=nfail+1; eof_flag=1; end
            end
            for (i = 0; i < MAX_LIMBS; i = i + 1) begin
                code = $fscanf(fd, "%h", bvec[i]);
                if (code != 1) begin $display("FAIL: parse B test %0d", tnum); nfail=nfail+1; eof_flag=1; end
            end
            for (i = 0; i < MAX_LIMBS; i = i + 1) begin
                code = $fscanf(fd, "%h", rvec[i]);
                if (code != 1) begin $display("FAIL: parse R test %0d", tnum); nfail=nfail+1; eof_flag=1; end
            end
            load_op(1'b0);
            load_op(1'b1);
            @(negedge clk);
            opcode = v_op[3:0]; start = 1'b1;
            @(negedge clk);
            start = 1'b0;
            timeout = 0;
            while (!done && timeout < 300000) begin
                @(negedge clk); timeout = timeout + 1;
            end
            if (!done) begin
                $display("FAIL test %0d op=%0d: timeout busy=%0d", tnum, v_op, busy);
                nfail = nfail + 1;
            end else begin
                // flags/results stable in the done cycle; sample at negedge
                if (err_div_zero !== v_dz[0] || err_overflow !== v_ovf[0]) begin
                    $display("FAIL test %0d op=%0d flags got dz=%0d ovf=%0d exp dz=%0d ovf=%0d",
                             tnum, v_op, err_div_zero, err_overflow, v_dz, v_ovf);
                    nfail = nfail + 1;
                end
                if (v_op >= 7 && v_op <= 9 && cmp_result !== v_cmp[0]) begin
                    $display("FAIL test %0d op=%0d cmp got %0d exp %0d",
                             tnum, v_op, cmp_result, v_cmp);
                    nfail = nfail + 1;
                end
                if (v_op <= 6) begin
                    for (i = 0; i < MAX_LIMBS; i = i + 1) begin
                        @(negedge clk);
                        res_rd_idx = i[3:0];
                        #1 got = res_rd_data;
                        if (got !== rvec[i]) begin
                            $display("FAIL test %0d op=%0d limb %0d got %h exp %h",
                                     tnum, v_op, i, got, rvec[i]);
                            nfail = nfail + 1;
                        end
                    end
                end
            end
            @(posedge clk); // step out of done cycle
            ntest = ntest + 1;
            tnum = tnum + 1;
            end
        end
        $fclose(fd);
        $display("RESULT limbs=%0d tests=%0d fails=%0d", MAX_LIMBS, ntest, nfail);
        if (nfail == 0 && ntest > 0) $display("PASS");
        else $display("FAIL");
        $finish;
    end
endmodule
