// Unkeyed sequential BLAKE2b (RFC 7693). The 64-bit accumulator executes a
// half G in seven clocks. A single synchronous memory stores v, m, h and IV.
module blake2b_core (
    input wire clk,
    input wire rst,
    input wire start,
    input wire out_len_224,
    input wire [15:0] msg_len,
    input wire din_valid,
    input wire [7:0] din_byte,
    output wire din_ready,
    output reg done,
    output reg [255:0] digest
);
    localparam IDLE=0, SEED=1, LOAD=2, INIT=3, MIX=4, FIN=5;
    reg [2:0] state;
    reg short_hash;
    reg [15:0] total, length;
    reg [6:0] pos;
    reg [55:0] partial;
    reg [3:0] word_idx;
    reg [2:0] step;
    reg [3:0] round_num;
    reg [3:0] half_g;
    reg [63:0] acc;

    // The least significant nibble of each row is sigma[r][0].
    reg [63:0] sigma;
    always @* case (round_num)
         0,10: sigma=64'hfedcba9876543210;
         1,11: sigma=64'h357b20c16df984ae;
         2:    sigma=64'h491763eadf250c8b;
         3:    sigma=64'h8f04a562ebcd1397;
         4:    sigma=64'hd386cb1efa427509;
         5:    sigma=64'h91ef57d438b0a6c2;
         6:    sigma=64'hb8293670a4def15c;
         7:    sigma=64'ha2684f05931ce7bd;
         8:    sigma=64'h5a417d2c803b9ef6;
         default: sigma=64'h0dc3e9bf5167482a;
    endcase

    reg [63:0] mem[0:47];
    initial begin
        mem[40] = 64'h6a09e667f3bcc908;
        mem[41] = 64'hbb67ae8584caa73b;
        mem[42] = 64'h3c6ef372fe94f82b;
        mem[43] = 64'ha54ff53a5f1d36f1;
        mem[44] = 64'h510e527fade682d1;
        mem[45] = 64'h9b05688c2b3e6c1f;
        mem[46] = 64'h1f83d9abfb41bd6b;
        mem[47] = 64'h5be0cd19137e2179;
    end

    wire [1:0] col = half_g[2:1];
    wire [1:0] diag = {1'b0,half_g[3]};
    wire [5:0] va = {4'd0,col};
    wire [5:0] vb = {4'd1,col+diag};
    wire [5:0] vc = {4'd2,col+{half_g[3],1'b0}};
    wire [5:0] vd = {4'd3,col-diag};
    wire [5:0] m = {2'd1,sigma[{half_g,2'b00}+:4]};
    wire [5:0] hv = {3'd4,word_idx[2:0]};
    wire [5:0] iv = {3'd5,word_idx[2:0]};
    wire [5:0] v = {2'd0,word_idx};

    reg [5:0] addr, dest;
    reg [63:0] data, q;
    reg we;
    wire [63:0] sum = q + acc;
    wire [63:0] x = q ^ acc;
    wire [63:0] rot_d = half_g[0] ? {x[15:0],x[63:16]} : {x[31:0],x[63:32]};
    wire [63:0] rot_b = half_g[0] ? {x[62:0],x[63]} : {x[23:0],x[63:24]};
    wire last = total==length;
    assign din_ready = state==LOAD && !last;
    wire accept = state==LOAD && (din_valid || last);
    wire [7:0] octet = last ? 8'd0 : din_byte;

    // Every read supplies q on the following clock. Schedule writes to a
    // different location so the memory never depends on collision behavior.
    always @* begin
        addr = 0;
        dest = 0;
        data = q;
        we = 0;
        case (state)
            SEED: begin
                addr = iv;
                dest = hv;
                we = step[0];
                if (word_idx==0)
                    data = q ^ (short_hash ? 64'h0101001c : 64'h01010020);
            end
            LOAD: begin
                dest = {2'd1,pos[6:3]};
                data = {octet,partial};
                we = accept && pos[2:0]==7;
            end
            INIT: begin
                addr = word_idx[3] ? iv : hv;
                dest = v;
                we = step[0];
                if (word_idx==12) data = q ^ {48'b0,total};
                if (word_idx==14 && last) data = ~q;
            end
            MIX: case (step)
                0: addr = m;
                1: addr = vb;
                2: begin addr = va; data = sum; end
                3: begin addr = vd; dest = va; data = sum; we = 1; end
                4: begin addr = vc; dest = vd; data = rot_d; we = 1; end
                5: begin addr = vb; dest = vc; data = sum; we = 1; end
                6: begin dest = vb; data = rot_b; we = 1; end
                default: addr = 0;
            endcase
            FIN: case (step)
                0: addr = v;
                1: addr = {3'd1,word_idx[2:0]};
                2: begin addr = hv; data = x; end
                default: begin dest = hv; data = x; we = 1; end
            endcase
            default: addr = 0;
        endcase
    end
    always @(posedge clk) begin
        q <= mem[addr];
        if (we) mem[dest] <= data;
        acc <= data;
    end

    integer i;
    always @(posedge clk) begin
        done <= 0;
        if (rst) begin
            state <= IDLE;
        end else if (start) begin
            state <= SEED;
            word_idx <= 0;
            step <= 0;
            pos <= 0;
            short_hash <= out_len_224;
            length <= msg_len;
            total <= 0;
        end else case (state)
            SEED, INIT: begin
                step <= step ^ 3'd1;
                if (step[0]) begin
                    word_idx <= word_idx+1'b1;
                    if (state==SEED && word_idx==7) begin
                        state <= LOAD;
                        word_idx <= 0;
                    end
                    if (word_idx==15) begin
                        state <= MIX;
                        round_num <= 0;
                        half_g <= 0;
                    end
                end
            end
            LOAD: if (accept) begin
                partial <= {octet,partial[55:8]};
                if (din_ready) total <= total+1'b1;
                pos <= pos+1'b1;
                if (pos==127) state <= INIT;
            end
            MIX: begin
                step <= step+1'b1;
                if (step==6) begin
                    step <= 0;
                    half_g <= half_g+1'b1;
                    if (half_g==15) begin
                        round_num <= round_num+1'b1;
                        if (round_num==11) state <= FIN;
                    end
                end
            end
            FIN: begin
                step <= step+1'b1;
                if (step==3) begin
                    step <= 0;
                    if (!word_idx[2]) begin
                        digest[255:64] <= digest[191:0];
                        for (i=0; i<8; i=i+1)
                            digest[63-i*8-:8] <= data[i*8+:8];
                    end
                    word_idx <= word_idx+1'b1;
                    if (word_idx==7) begin
                        word_idx <= 0;
                        state <= last ? IDLE : LOAD;
                        done <= last;
                    end
                end
            end
            default: state <= IDLE;
        endcase
    end
endmodule
