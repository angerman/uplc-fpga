// SPDX-License-Identifier: Apache-2.0
module uplc_cek_engine #(parameter ENABLE_SHA256 = 1, parameter ENABLE_BLAKE2B = 1, parameter ENABLE_XIP = 0) (
    input  wire        clk,             // Core clock (clk_core from bx_shell)
    input  wire        rst,             // Synchronous active-high reset

    // Soft reset pulse (from CMD_RESET)
    input  wire        eng_reset,

    // CMD_LOAD streaming write port (bytes already CRC16-verified by proto_framer)
    input  wire        load_wr_en,
    input  wire [15:0] load_wr_addr,
    input  wire [7:0]  load_wr_data,
    output wire        load_overflow,   // Combinational or latched flag if addr out of range

    // CMD_EXEC argument streaming port (replayed from CRC16-verified RX buffer right before exec_start)
    input  wire        arg_wr_en,
    input  wire [9:0]  arg_wr_addr,     // 0 .. exec_arg_len-1
    input  wire [7:0]  arg_wr_data,

    // Execution control
    input  wire        exec_start,      // 1-cycle pulse immediately after arg streaming finishes
    input  wire [9:0]  exec_arg_len,    // Total bytes streamed via arg_wr_en (0..512)
    output wire        exec_busy,       // High while executing (including cycle of exec_done or until exec_done)
    output wire        exec_done,       // 1-cycle pulse when result is ready

    // Result outputs (held stable from exec_done until next exec_start or eng_reset)
    output wire [7:0]  res_status,
    output wire [7:0]  res_val_type,
    output wire [63:0] res_val_i64,
    output wire [15:0] res_val_len,     // 0..256 when res_val_type == 0x04
    output wire [31:0] res_steps,
    output wire [15:0] res_peak_heap,
    output wire [15:0] res_peak_stack,

    // ByteString result read port (used by bx_shell when res_val_type == 0x04 && res_val_len > 0)
    // Synchronous 1-cycle read latency: res_rd_data is valid on the clock cycle after res_rd_addr is driven.
    input  wire [8:0]  res_rd_addr,
    output wire [7:0]  res_rd_data,
    output wire spi_ss, spi_sck, spi_mosi,
    input wire spi_miso
);
// Fixed control store. Neither load port can write control states or the
// micro-return stack. One synchronous read per bank, including the register
// file (source in decode, destination in operand fetch).
localparam FETCH=0, DECODE=1, OPERAND=2, COMMIT=3;
reg [1:0] phase;
reg [11:0] pc;
reg [15:0] rom [0:2047];
initial $readmemh("hw/cek/cek.hex", rom);
reg [15:0] held, literal;
wire [15:0] ir = phase == DECODE ? literal : held;
reg [15:0] regs [0:31];
reg [15:0] operand, src;
reg running, done, equal, below, carry;
wire [5:0] op = ir[15:10];
wire [4:0] dst = ir[4:0], sel = ir[9:5];
wire commit = running && phase == COMMIT;
wire start = exec_start && !running;
wire reset = rst || eng_reset;
wire [11:0] next_pc = pc + 1'b1;
assign exec_busy = running;
assign exec_done = done;

reg [15:0] returns [0:255];
reg [15:0] stacked;
reg [7:0] depth;
wire is_call = ir[15:12] == 11;
wire pushes = is_call || op == 23;
wire pops = op == 24 || op == 25;
wire stack_full = pushes && (&depth);
wire [7:0] stack_addr = op == 29 || op == 30 ? src[7:0] :
                        pops ? depth - 1'b1 : depth;
always @(posedge clk) begin
    if (commit && (pushes || op == 30))
        returns[stack_addr] <= is_call ? {4'b0,next_pc} :
                                {operand[15] | (op == 23 && sel[0]),operand[14:0]};
    stacked <= returns[op == 29 ? operand[7:0] : stack_addr];
end

// Byte addressing throughout. The pair of lanes allows both aligned 16-bit
// cell accesses and unaligned bytes from a wire image.
reg [7:0] even [0:3583], odd [0:3583];
reg [7:0] low_byte, high_byte;
reg parity;
reg [12:0] loaded;
reg [9:0] arg_len;
reg bad_load;
assign load_overflow = load_wr_en && load_wr_addr >= 4624;
wire [15:0] addr_src = phase == OPERAND ? operand : src;
wire [12:0] address = addr_src[12:0] + ((op == 21 || op == 22) ? 13'd0 :
                         {10'b0,ir[11:10] - 2'd1,1'b0});
wire [12:0] external_addr = arg_wr_en ? {4'b1010,arg_wr_addr[8:0]} : load_wr_addr[12:0];
wire [12:0] rd_addr = running ? address : {4'b1011,res_rd_addr};
wire [12:0] wr_addr = running ? address : external_addr;
wire mem_write = running ? commit && ((op >= 17 && op <= 20) || op == 22) :
                 (arg_wr_en && !arg_wr_addr[9]) || (load_wr_en && !load_overflow);
wire [7:0] wr_byte = running ? operand[7:0] : arg_wr_en ? arg_wr_data : load_wr_data;
wire both = running && op != 22;
always @(posedge clk) begin
    if (mem_write && (both || !wr_addr[0])) even[wr_addr[12:1]] <= wr_byte;
    if (mem_write && (both || wr_addr[0])) odd[wr_addr[12:1]] <= both ? operand[15:8] : wr_byte;
    low_byte <= even[rd_addr[12:1]];
    high_byte <= odd[rd_addr[12:1]];
    parity <= rd_addr[0];
    if (load_wr_en && !running) begin
        if (load_wr_addr == 0) bad_load <= 0;
        else if (load_overflow || load_wr_addr > {3'b0,loaded}) bad_load <= 1;
        if (load_wr_addr == 0 || load_wr_addr >= {3'b0,loaded})
            loaded <= load_wr_addr[12:0] + 1'b1;
    end
    if (start) arg_len <= exec_arg_len;
    if (reset) begin
        loaded <= 0;
        bad_load <= 0;
    end
end
assign res_rd_data = parity ? high_byte : low_byte;

// Telemetry counts CEK transitions, allocated objects and live kont frames.
// Microcalls, limb iterations and collector passes are invisible to steps.
reg [31:0] steps;
reg [15:0] heap, peak_heap, stack_count, peak_stack;
reg [7:0] status, value_type;
reg [63:0] value;
reg [15:0] value_len;
assign res_status = status;
assign res_val_type = value_type;
assign res_val_i64 = value;
assign res_val_len = value_len;
assign res_steps = steps;
assign res_peak_heap = peak_heap;
assign res_peak_stack = peak_stack;
wire emit = commit && op == 27;
always @(posedge clk) begin
    done <= 0;
    if (emit) begin
        case (sel)
            0: begin status <= operand[7:0]; done <= 1; end
            1: value_type <= operand[7:0];
            2: value_len <= operand;
            3: value <= {operand,value[63:16]};
            4: steps <= steps + 1'b1;
            5: begin
                heap <= heap + 1'b1;
                if (heap == peak_heap) peak_heap <= heap + 1'b1;
            end
            6: heap <= operand;
            7: begin
                stack_count <= stack_count + 1'b1;
                if (stack_count == peak_stack) peak_stack <= stack_count + 1'b1;
            end
            8: stack_count <= stack_count - 1'b1;
            9: value[15:0] <= operand;
            default: ;
        endcase
    end
    if (commit && stack_full) begin status <= 4; done <= 1; end
`ifdef VERILATOR
    if (emit && sel == 0 && operand == 0 && depth != 0)
        $fatal(1, "successful CEK execution leaked %0d micro-stack words", depth);
`endif
    if (start || reset) begin
        done <= 0;
        steps <= 0;
        status <= 0;
        value_type <= 0;
        value_len <= 0;
        value <= 0;
        heap <= 0;
        peak_heap <= 0;
        stack_count <= 0;
        peak_stack <= 0;
    end
end
// The digest bus is valid at done. Capture it there, then drain MSB first.
reg [7:0] builtin_id;
reg [9:0] mb_addr;
wire sha_ready, blake_ready, sha_done, blake_done;
wire [255:0] sha_digest, blake_digest;
wire hash_start = emit && sel == 11;
wire feeding = emit && sel == 12;
wire use_sha = builtin_id == 18;
wire [7:0] mb_read, xip_status;
wire [9:0] xip_length;
wire xip_done, xip_bool;
generate
    if (ENABLE_SHA256 != 0) begin : sha
        sha256_core core(.clk(clk),.rst(reset),.start(hash_start && use_sha),
            .msg_len(operand),.din_valid(feeding && use_sha),.din_byte(operand[7:0]),
            .din_ready(sha_ready),.done(sha_done),.digest(sha_digest));
    end else begin : no_sha
        assign sha_ready=0;
        assign sha_done=0;
        assign sha_digest=0;
    end
    if (ENABLE_BLAKE2B != 0) begin : blake
        blake2b_core core(.clk(clk),.rst(reset),.start(hash_start && !use_sha),
            .out_len_224(builtin_id == 72),.msg_len(operand),
            .din_valid(feeding && !use_sha),.din_byte(operand[7:0]),
            .din_ready(blake_ready),.done(blake_done),.digest(blake_digest));
    end else begin : no_blake
        assign blake_ready=0;
        assign blake_done=0;
        assign blake_digest=0;
    end
    if (ENABLE_XIP != 0) begin : xip
        wire busy;
        crypto_xip_coproc core(.clk(clk),.rst(reset),.mb_wr_en(emit && sel == 15 && !busy),
            .mb_addr(mb_addr),.mb_wdata(operand[7:0]),.mb_rdata(mb_read),
            .req_valid(emit && sel == 16 && !busy),.req_builtin_id(builtin_id),
            .req_arg_len(mb_addr),.busy(busy),.resp_done(xip_done),
            .resp_status(xip_status),.resp_bool(xip_bool),.resp_out_len(xip_length),
            .spi_ss(spi_ss),.spi_sck(spi_sck),.spi_mosi(spi_mosi),.spi_miso(spi_miso));
    end else begin : no_xip
        assign {spi_ss,spi_sck,spi_mosi} = 3'b100;
        assign {mb_read,xip_status,xip_length,xip_done,xip_bool} = 0;
    end
endgenerate
reg [255:0] digest;
reg complete;
reg [7:0] response;
reg [9:0] response_len;
reg verified;
always @(posedge clk) begin
    if (emit && sel == 10) builtin_id <= operand[7:0];
    if (emit && sel == 13) digest <= {digest[247:0],8'b0};
    if (emit && sel == 14) mb_addr <= operand[9:0];
    if (emit && sel == 15) mb_addr <= mb_addr + 1'b1;
    if (sha_done || blake_done) digest <= sha_done ? sha_digest : blake_digest;
    if (xip_done) begin
        response <= xip_status;
        response_len <= xip_length;
        verified <= xip_bool;
    end
    if (sha_done || blake_done || xip_done) complete <= 1;
    if (reset || start || hash_start || (emit && sel == 16)) complete <= 0;
end

reg [15:0] port;
always @* begin
    case (sel)
        0: port = bad_load ? 16'b0 : {3'b0,loaded};
        1: port = {6'b0,arg_len};
        2: port = {8'b0,depth};
        3: port = {15'b0,ENABLE_SHA256 != 0};
        4: port = {15'b0,ENABLE_BLAKE2B != 0};
        5: port = {15'b0,ENABLE_XIP != 0};
        6: port = {15'b0,use_sha ? sha_ready : blake_ready};
        7: port = {15'b0,complete};
        8: port = {8'b0,digest[255:248]};
        9: port = {6'b0,mb_addr};
        10: port = {8'b0,mb_read};
        11: port = {8'b0,response};
        12: port = {6'b0,response_len};
        13: port = {15'b0,verified};
        // Start and guard addresses of the three 66-byte limb buffers.
        // assemble.py emits these constant reads for scratch literals.
        16: port = 5632;
        17: port = 5696;
        18: port = 5698;
        19: port = 5762;
        20: port = 5764;
        21: port = 5828;
        default: port = 0;
    endcase
end

// One shared carry chain. The low and high halves of a 32-bit limb use
// consecutive operations. Pointer increments preserve inter-limb carry.
wire subtract = op == 2 || op == 3 || op == 5 || op == 12;
wire [15:0] rhs = op == 11 ? {{11{sel[4]}},sel} : op == 12 ? {11'b0,sel} : src;
wire [16:0] sum = {1'b0,operand} + {1'b0,rhs ^ {16{subtract}}}
                 + {16'b0,(op == 4 || op == 5) ? carry : subtract};
reg [15:0] result;
always @* begin
    case (op)
        0: result = src;
        1,2,4,5,11: result = sum[15:0];
        6: result = operand & src;
        7: result = operand | src;
        8: result = operand ^ src;
        9: result = operand << sel[3:0];
        10: result = operand >> sel[3:0];
        13,14,15,16: result = {high_byte,low_byte};
        21: result = {8'b0,res_rd_data};
        24: result = {1'b0,stacked[14:0]};
        29: result = stacked;
        26: result = port;
        31: result = literal;
        default: result = {8'b0,ir[12:5]};
    endcase
end
wire write_reg = (op <= 16 && op != 3 && op != 12) || op == 21 ||
                 op == 24 || op == 26 || op == 29 || op == 31 || ir[15:13] == 4;
reg branch;
always @* begin
    case (ir[15:12])
        10,11: branch = 1;
        12: branch = equal;
        13: branch = !equal;
        14: branch = below;
        15: branch = !below;
        default: branch = 0;
    endcase
end
always @(posedge clk) begin
    literal <= rom[phase == OPERAND ? next_pc[10:0] : pc[10:0]];
    if (phase == DECODE) held <= literal;
    operand <= regs[phase == DECODE ? sel : dst];
    if (phase == OPERAND) src <= operand;
    if (commit && write_reg) regs[dst] <= result;
    if (running) phase <= phase + 1'b1;
    if (commit) begin
        if (op == 3 || op == 12) begin
            equal <= operand == rhs;
            below <= operand < rhs;
        end
        if (op == 1 || op == 2 || op == 4 || op == 5) carry <= sum[16];
        if (pushes) depth <= depth + 1'b1;
        if (pops) depth <= depth - 1'b1;
        if (branch) pc <= ir[11:0];
        else if (op == 25) pc <= stacked[11:0];
        else if (op == 28) pc <= next_pc + operand[11:0];
        else if (op == 31) pc <= next_pc + 1'b1;
        else pc <= next_pc;
        if ((emit && sel == 0) || stack_full) running <= 0;
    end
    if (reset || start) begin
        running <= !reset;
        pc <= 0;
        phase <= FETCH;
        depth <= 0;
    end
end
endmodule
