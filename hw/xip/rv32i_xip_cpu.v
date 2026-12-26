// RV32I, little endian, one outstanding aligned word transaction. No interrupts.
// The platform traps misaligned accesses and illegal instructions until reset.
module rv32i_xip_cpu #(parameter [31:0] RESET_PC = 32'h50000) (
    input wire clk, rst,
    output wire valid, fetch,
    output wire [31:0] addr, wdata,
    output wire [3:0] wstrb,
    input wire ready,
    input wire [31:0] rdata,
    output wire trap
);
    localparam RESET=0, FETCH=1, READ_B=2, DECODE=3, EXEC=4, SHIFT=5,
               MEMORY=6, WRITE=8, BRANCH=9, FAULT=10, INDEX=11, LOOKUP=12;
    reg [3:0] state;
    reg [31:0] pc, ins, a, b, result;
    reg [4:0] count;
    wire [6:0] op = ins[6:0];
    wire [2:0] fn = ins[14:12];
    wire [4:0] rd = ins[11:7];
    wire regop = op == 7'h33;
    wire store = op == 7'h23;
    wire branch = op == 7'h63;
    wire [31:0] imm_i = {{21{ins[31]}},ins[30:20]};
    wire [31:0] imm_s = {{21{ins[31]}},ins[30:25],ins[11:7]};
    wire [31:0] imm_b = {{20{ins[31]}},ins[7],ins[30:25],ins[11:8],1'b0};
    wire [31:0] imm_j = {{12{ins[31]}},ins[19:12],ins[20],ins[30:21],1'b0};
    wire [31:0] imm_u = {ins[31:12],12'b0};

    // x0..x31 and 128 immutable ROM lines share the same two EBRs.
    // Only cache addresses in the physical 20-bit flash window.
    reg [31:0] regs[0:255];
    reg [10:0] tags[0:127];
    reg [10:0] tag;
    integer i;
    initial for (i=0; i<128; i=i+1) tags[i] = 0;
    wire cacheable = pc[31:20]==0 && pc[19:9]!=0;
    wire fill = fetch && ready && cacheable;
    reg [31:0] q;
    wire [7:0] read_index = state==INDEX ? {1'b1,pc[8:2]} :
                            {3'd0,fetch ? rdata[19:15] : state==LOOKUP ? q[19:15] : ins[24:20]};
    wire [7:0] write_index = fill ? {1'b1,pc[8:2]} : {3'd0,state==RESET ? 5'd0 : rd};
    always @(posedge clk) begin
        q <= regs[read_index];
        tag <= tags[pc[8:2]];
        if (fill) tags[pc[8:2]] <= pc[19:9];
        if (fill || state == RESET || (state == WRITE && rd != 0))
            regs[write_index] <= fill ? rdata : state == RESET ? 0 : result;
    end

    wire sub = (branch && state != BRANCH) ||
               ((regop || op == 7'h13) && (fn[2:1] == 1 || (regop && fn == 0 && ins[30])));
    wire [32:0] sum = {1'b0,a} + {sub,b ^ {32{sub}}} + {32'd0,sub};
    wire lt = (a[31] ^ b[31]) ? a[31] : sum[32];
    wire cond = (fn[2] ? (fn[1] ? sum[32] : lt) : (a == b)) ^ fn[0];
    wire [31:0] npc = pc + 4;
    assign fetch = state == FETCH;
    assign valid = fetch || state == MEMORY;
    assign addr = fetch ? pc : {result[31:2],2'b00};
    assign trap = state == FAULT;
    assign wstrb = state != MEMORY || !store ? 4'd0 :
                   fn == 0 ? 4'd1 << result[1:0] :
                   fn == 1 ? (result[1] ? 4'hc : 4'h3) : 4'hf;
    assign wdata = fn == 0 ? {4{q[7:0]}} : fn == 1 ? {2{q[15:0]}} : q;
    wire [15:0] half = result[1] ? rdata[31:16] : rdata[15:0];
    wire [7:0] octet = result[0] ? half[15:8] : half[7:0];

    always @(posedge clk) begin
        if (rst) begin
            pc <= RESET_PC;
            state <= RESET;
        end else case (state)
            RESET: state <= INDEX;
            INDEX: state <= LOOKUP;
            LOOKUP: begin
                ins <= q;
                state <= cacheable && tag==pc[19:9] ? READ_B : FETCH;
            end
            FETCH: if (ready) begin
                ins <= rdata;
                state <= READ_B;
            end
            READ_B: begin
                a <= q;
                state <= DECODE;
            end
            DECODE: begin
                state <= EXEC;
                case (op)
                    7'h17,7'h37: begin a <= op[5] ? 0 : pc; b <= imm_u; end
                    7'h6f: begin a <= pc; b <= imm_j; end
                    7'h67,7'h03,7'h13: b <= imm_i;
                    7'h23: b <= imm_s;
                    7'h33,7'h63: b <= q;
                    7'h0f: if (fn == 3'b000) begin // FENCE, bus transactions are ordered
                        pc <= npc;
                        state <= INDEX;
                    end else state <= FAULT;
                    default: state <= FAULT;
                endcase
            end
            EXEC: begin
                result <= sum[31:0];
                pc <= npc;
                state <= WRITE;
                case (op)
                    7'h63: begin
                        a <= pc;
                        b <= imm_b;
                        state <= cond ? BRANCH : INDEX;
                        if (fn[2:1] == 1) state <= FAULT;
                    end
                    7'h6f,7'h67: begin
                        result <= npc;
                        pc <= {sum[31:1],1'b0};
                        if (sum[1] || (op == 7'h67 && fn != 0)) state <= FAULT;
                    end
                    7'h03,7'h23: begin
                        state <= MEMORY;
                        if ((fn[0] && sum[0]) || (fn[1] && |sum[1:0]) ||
                            (store ? fn > 2 : (fn > 5 || fn == 3))) state <= FAULT;
                    end
                    7'h13,7'h33: begin
                        case (fn)
                            1,5: begin result <= a; count <= b[4:0]; state <= SHIFT; end
                            2: result <= {31'd0,lt};
                            3: result <= {31'd0,sum[32]};
                            4: result <= a ^ b;
                            6: result <= a | b;
                            7: result <= a & b;
                            default: result <= sum[31:0];
                        endcase
                        if ((regop || fn == 1 || fn == 5) && ins[31:25] != 0 &&
                            !(ins[31:25] == 7'h20 && (fn == 5 || (regop && fn == 0))))
                            state <= FAULT;
                    end
                    default: ;
                endcase
            end
            BRANCH: begin
                pc <= sum[31:0];
                state <= sum[1] ? FAULT : INDEX;
            end
            SHIFT: if (count == 0) state <= WRITE;
                   else begin
                       count <= count - 1'b1;
                       result <= fn[2] ? {ins[30] & result[31],result[31:1]} :
                                         {result[30:0],1'b0};
                   end
            MEMORY: if (ready) begin
                state <= store ? INDEX : WRITE;
                case (fn[1:0])
                    0: result <= {{24{octet[7] & !fn[2]}},octet};
                    1: result <= {{16{half[15] & !fn[2]}},half};
                    default: result <= rdata;
                endcase
            end
            WRITE: state <= INDEX;
            default: state <= FAULT;
        endcase
    end
endmodule
