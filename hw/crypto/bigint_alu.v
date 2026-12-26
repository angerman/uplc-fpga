// Signed 32-bit limb ALU. All arithmetic is reduced modulo 2^(32*N),
// with a separate flag for signed overflow. Operand banks are read-only
// during an operation, so an engine can issue multiple ops on one pair.
module bigint_alu #(
    parameter integer MAX_LIMBS = 8
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        op_wr_en,
    input  wire        op_wr_sel,
    input  wire [3:0]  op_wr_idx,
    input  wire [31:0] op_wr_data,
    input  wire        start,
    input  wire [3:0]  opcode,
    output wire        busy,
    output reg         done,
    output reg         err_div_zero,
    output reg         err_overflow,
    output reg         cmp_result,
    input  wire [3:0]  res_rd_idx,
    output wire [31:0] res_rd_data
);
    localparam [3:0] ADD=0, SUB=1, MUL=2, DIV=3, MOD=4, QUOT=5, REM=6,
                     EQ=7, LT=8, LE=9;
    localparam [3:0] LAST = MAX_LIMBS[3:0]-1'b1;
    localparam [8:0] LAST_BIT = {LAST,5'b11111};

    // Logical memory banks. X starts at abs(A). During long division,
    // its unconsumed numerator bits are followed by quotient bits.
    localparam [2:0] A=0, B=1, X=2, Y=3, ACC=4;
    localparam [2:0] BASIC=0, ABS_A=1, ABS_B=2, CLEAR=3,
                     ITER=4, RESTORE=5, ADVANCE=6, APPLY_SIGN=7;
    localparam [1:0] IDLE=0, READ_LEFT=1, READ_RIGHT=2, WRITE=3;
    reg [1:0] step;
    reg [2:0] phase;
    reg [3:0] limb;
    reg [8:0] bit_index;
    reg [3:0] op;
    reg sign_a, sign_b;
    reg carry, shift_in, next_bit, nonzero, remainder_nonzero;
    wire mul = op == MUL;
    wire quotient = op == DIV || op == QUOT;
    wire opposite = sign_a ^ sign_b;
    wire negative = (quotient || mul) ? opposite : sign_a;
    wire floor_adjust = opposite && remainder_nonzero;
    assign busy = step != IDLE;

    // One synchronous RAM read per clock, followed by one write on the
    // third clock of a limb. The separate result port reads asynchronously.
    (* ram_style = "block" *) reg [31:0] data [0:127];
    reg [31:0] q, left;
    reg [31:0] result [0:MAX_LIMBS-1];
    localparam integer IDX_WIDTH = MAX_LIMBS > 1 ? $clog2(MAX_LIMBS) : 1;
    assign res_rd_data = result[res_rd_idx[IDX_WIDTH-1:0]];
    reg [2:0] src, dst;
    reg use_right, invert_left, invert_right, shift;
    always @* begin
        src = ACC;
        dst = ACC;
        use_right = 0;
        invert_left = 0;
        invert_right = 0;
        shift = 0;
        case (phase)
            BASIC: begin
                src = A;
                use_right = 1;
                invert_right = op != ADD;
            end
            ABS_A: begin src = A; dst = X; invert_left = sign_a; end
            ABS_B: begin src = B; dst = Y; invert_left = sign_b; end
            ITER: begin
                shift = 1;
                use_right = !mul || next_bit;
                invert_right = !mul;
            end
            RESTORE: use_right = 1;
            ADVANCE: begin src = X; dst = X; shift = 1; end
            APPLY_SIGN: begin
                src = quotient ? X : ACC;
                invert_left = negative;
                use_right = op == MOD && floor_adjust;
            end
            default: ;
        endcase
    end
    wire [2:0] right_bank = (phase == BASIC || phase == APPLY_SIGN) ? B : Y;
    wire [2:0] bank = step == READ_LEFT ? src : right_bank;
    wire [31:0] x = phase == CLEAR ? 0 :
                    shift ? {left[30:0],shift_in} : left ^ {32{invert_left}};
    wire [31:0] y = (q & {32{use_right}}) ^ {32{invert_right}};
    wire [32:0] sum = {1'b0,x} + {1'b0,y} + {32'd0,carry};
    wire any_bit = nonzero || (|sum[31:0]);
    wire [6:0] wr_addr = busy ? {dst,limb} : {2'd0,op_wr_sel,op_wr_idx};
    always @(posedge clk) begin
        q <= data[{bank,limb}];
        if (step == READ_RIGHT) left <= q;
        if ((busy && step == WRITE) || (!busy && op_wr_en))
            data[wr_addr] <= busy ? sum[31:0] : op_wr_data;
        if (step == WRITE && (phase == BASIC || phase == APPLY_SIGN || phase == CLEAR))
            result[limb[IDX_WIDTH-1:0]] <= sum[31:0];
        if (!busy && op_wr_en && op_wr_idx == LAST) begin
            if (op_wr_sel) sign_b <= op_wr_data[31];
            else sign_a <= op_wr_data[31];
        end
    end

    wire less = opposite ? sign_a : !sum[32];
    always @(posedge clk) begin
        done <= 0;
        if (rst) begin
            step <= IDLE;
            err_div_zero <= 0;
            err_overflow <= 0;
            cmp_result <= 0;
        end else case (step)
            IDLE: if (start) begin
                op <= opcode;
                limb <= 0;
                bit_index <= 0;
                nonzero <= 0;
                remainder_nonzero <= 0;
                err_div_zero <= 0;
                err_overflow <= 0;
                cmp_result <= 0;
                if (opcode == ADD || opcode == SUB || opcode >= EQ) begin
                    phase <= BASIC;
                    carry <= opcode != ADD;
                end else begin
                    phase <= ABS_A;
                    carry <= sign_a;
                end
                step <= READ_LEFT;
            end
            READ_LEFT: step <= READ_RIGHT;
            READ_RIGHT: step <= WRITE;
            WRITE: begin
                step <= READ_LEFT;
                shift_in <= left[31];
                if (limb != LAST) begin
                    limb <= limb + 1'b1;
                    carry <= sum[32];
                    nonzero <= any_bit;
                end else begin
                    limb <= 0;
                    carry <= 0;
                    nonzero <= 0;
                    case (phase)
                        BASIC: begin
                            case (op)
                                ADD: err_overflow <= !opposite && (sum[31] != sign_a);
                                SUB: err_overflow <= opposite && (sum[31] != sign_a);
                                EQ: cmp_result <= !any_bit;
                                LT: cmp_result <= less;
                                LE: cmp_result <= less || !any_bit;
                                default: ;
                            endcase
                            step <= IDLE;
                            done <= 1;
                        end
                        ABS_A: begin
                            next_bit <= sum[31];
                            phase <= ABS_B;
                            carry <= sign_b;
                        end
                        ABS_B: begin
                            err_div_zero <= !mul && !any_bit;
                            phase <= CLEAR;
                        end
                        CLEAR: begin
                            if (err_div_zero) begin
                                step <= IDLE;
                                done <= 1;
                            end else begin
                                phase <= ITER;
                                shift_in <= !mul && next_bit;
                                carry <= !mul;
                            end
                        end
                        // Product prefix P' = 2P + bit*Y. For division,
                        // trial remainder R' = 2R + bit - Y. Undo a borrow
                        // before shifting a zero into the quotient.
                        ITER: begin
                            if (mul && (left[31] || sum[32])) err_overflow <= 1;
                            remainder_nonzero <= any_bit;
                            shift_in <= !mul && sum[32];
                            phase <= (!mul && !sum[32]) ? RESTORE : ADVANCE;
                        end
                        RESTORE: begin
                            remainder_nonzero <= any_bit;
                            phase <= ADVANCE;
                            shift_in <= 0;
                        end
                        ADVANCE: begin
                            next_bit <= sum[31];
                            bit_index <= bit_index + 1'b1;
                            if (bit_index != LAST_BIT) begin
                                phase <= ITER;
                                shift_in <= !mul && sum[31];
                                carry <= !mul;
                            end else begin
                                // Floor division uses -(Q+1) = ~Q when
                                // signs differ and the remainder is nonzero.
                                // Floor mod adds signed B to the truncating
                                // remainder in the very same pass.
                                phase <= APPLY_SIGN;
                                carry <= negative && !(op == DIV && floor_adjust);
                            end
                        end
                        APPLY_SIGN: begin
                            if ((mul || quotient) && any_bit && (sum[31] != negative))
                                err_overflow <= 1;
                            step <= IDLE;
                            done <= 1;
                        end
                        default: ;
                    endcase
                end
            end
            default: step <= IDLE;
        endcase
    end
endmodule
