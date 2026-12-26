// SHA-256, FIPS 180-4. One compression round per clock. The same shift
// registers that hold a..h during compression load the chaining value and
// perform the feed-forward in reverse word order, eight clocks per block.
module sha256_core (
    input wire clk,
    input wire rst,
    input wire start,
    input wire [15:0] msg_len,
    input wire din_valid,
    input wire [7:0] din_byte,
    output wire din_ready,
    output reg done,
    output reg [255:0] digest
);
    localparam IDLE=0, LOAD=1, ROUND=2, ADD=3;
    reg [1:0] state;
    reg [5:0] idx;
    reg [15:0] consumed, length;
    reg padded, last;
    reg [23:0] partial;
    (* mem2reg *) reg [31:0] w[0:15];
    reg [31:0] a,b,c,d,e,f,g,h;

    // K is prefetched two clocks ahead. Store K[n] at (n-2) mod 64,
    // so the same counter can directly drive both round and ROM address.
    localparam [255:0] IV = {32'h6a09e667,32'hbb67ae85,32'h3c6ef372,32'ha54ff53a,
                             32'h510e527f,32'h9b05688c,32'h1f83d9ab,32'h5be0cd19};
    (* ram_style = "block" *) reg [31:0] table_k[0:63];
    reg [31:0] k;
    initial begin
        table_k[62]=32'h428a2f98; table_k[63]=32'h71374491; table_k[ 0]=32'hb5c0fbcf; table_k[ 1]=32'he9b5dba5;
        table_k[ 2]=32'h3956c25b; table_k[ 3]=32'h59f111f1; table_k[ 4]=32'h923f82a4; table_k[ 5]=32'hab1c5ed5;
        table_k[ 6]=32'hd807aa98; table_k[ 7]=32'h12835b01; table_k[ 8]=32'h243185be; table_k[ 9]=32'h550c7dc3;
        table_k[10]=32'h72be5d74; table_k[11]=32'h80deb1fe; table_k[12]=32'h9bdc06a7; table_k[13]=32'hc19bf174;
        table_k[14]=32'he49b69c1; table_k[15]=32'hefbe4786; table_k[16]=32'h0fc19dc6; table_k[17]=32'h240ca1cc;
        table_k[18]=32'h2de92c6f; table_k[19]=32'h4a7484aa; table_k[20]=32'h5cb0a9dc; table_k[21]=32'h76f988da;
        table_k[22]=32'h983e5152; table_k[23]=32'ha831c66d; table_k[24]=32'hb00327c8; table_k[25]=32'hbf597fc7;
        table_k[26]=32'hc6e00bf3; table_k[27]=32'hd5a79147; table_k[28]=32'h06ca6351; table_k[29]=32'h14292967;
        table_k[30]=32'h27b70a85; table_k[31]=32'h2e1b2138; table_k[32]=32'h4d2c6dfc; table_k[33]=32'h53380d13;
        table_k[34]=32'h650a7354; table_k[35]=32'h766a0abb; table_k[36]=32'h81c2c92e; table_k[37]=32'h92722c85;
        table_k[38]=32'ha2bfe8a1; table_k[39]=32'ha81a664b; table_k[40]=32'hc24b8b70; table_k[41]=32'hc76c51a3;
        table_k[42]=32'hd192e819; table_k[43]=32'hd6990624; table_k[44]=32'hf40e3585; table_k[45]=32'h106aa070;
        table_k[46]=32'h19a4c116; table_k[47]=32'h1e376c08; table_k[48]=32'h2748774c; table_k[49]=32'h34b0bcb5;
        table_k[50]=32'h391c0cb3; table_k[51]=32'h4ed8aa4a; table_k[52]=32'h5b9cca4f; table_k[53]=32'h682e6ff3;
        table_k[54]=32'h748f82ee; table_k[55]=32'h78a5636f; table_k[56]=32'h84c87814; table_k[57]=32'h8cc70208;
        table_k[58]=32'h90befffa; table_k[59]=32'ha4506ceb; table_k[60]=32'hbef9a3f7; table_k[61]=32'hc67178f2;
    end
    wire [5:0] next_idx = idx + 1'b1;

    wire [31:0] s0 = {w[1][6:0],w[1][31:7]} ^ {w[1][17:0],w[1][31:18]} ^ (w[1]>>3);
    wire [31:0] s1 = {w[14][16:0],w[14][31:17]} ^ {w[14][18:0],w[14][31:19]} ^ (w[14]>>10);
    wire [31:0] w0, w1, sched;
    sha256_add wa(w[0], s0, w0);
    sha256_add wb(w[9], s1, w1);
    sha256_add wc(w0, w1, sched);
    wire [31:0] big0 = {a[1:0],a[31:2]} ^ {a[12:0],a[31:13]} ^ {a[21:0],a[31:22]};
    wire [31:0] big1 = state==ROUND ? {e[5:0],e[31:6]} ^ {e[10:0],e[31:11]} ^ {e[24:0],e[31:25]} : 0;
    wire [31:0] choose = state==ROUND ? (e & f) ^ (~e & g) : 0;
    wire [31:0] maj = (a & b) ^ (a & c) ^ (b & c);
    reg [31:0] t1b;
    wire [31:0] gk, hkw, t1c, t1, t2, chain, new_a, new_e;
    sha256_add ta(g, k, gk);
    sha256_add tb(gk, w[1], hkw);
    sha256_add tc(big1, choose, t1c);
    sha256_add td(t1b, t1c, t1);
    sha256_add te(big0, maj, t2);
    sha256_add tf(digest[31:0], h, chain);
    sha256_add tg(t1, t2, new_a);
    sha256_add th(d, t1, new_e);

    assign din_ready = state==LOAD && consumed!=length;
    wire accept = state==LOAD && (!din_ready || din_valid);
    // Leave the final feed-forward shift for the last byte of LOAD,
    // when g holds the next h and w[1] holds W[0]. This primes H+K+W
    // one clock early without an extra mux in the round datapath.
    wire prime = accept && idx==63;
    always @(posedge clk)
        if (state==ROUND || accept) k <= table_k[idx];
    reg [7:0] octet;
    always @* begin
        octet = din_ready ? din_byte : (padded ? 8'h00 : 8'h80);
        if (last) case (idx)
            61: octet = {5'b0,length[15:13]};
            62: octet = length[12:5];
            63: octet = {length[4:0],3'b0};
            default: octet = 0;
        endcase
    end

    integer i;
    always @(posedge clk) begin
        if (accept)
            partial <= {partial[15:0],octet};
        if ((accept && idx[1:0]==3) || state==ROUND) begin
            for (i=0; i<15; i=i+1) w[i] <= w[i+1];
            w[15] <= state==ROUND ? sched : {partial,octet};
        end
        // Outside ROUND both choose and big1 are zero, and so is t1b.
        // Thus d+t1 shifts d into e unchanged during feed-forward.
        if (start || (state==ROUND && idx==63)) t1b <= 0;
        else if (state==ROUND || prime) t1b <= hkw;
        if (start) digest <= {IV[223:0],IV[255:224]};
        else if (state==ADD || prime)
            digest <= {chain,digest[255:32]};
        if (start) {a,b,c,d,e,f,g,h} <= {IV[223:0],32'b0};
        else if (state==ADD || prime || state==ROUND) begin
            a <= state==ROUND ? new_a : chain;
            b <= a; c <= b; d <= c;
            e <= new_e;
            f <= e; g <= f; h <= g;
        end
        done <= 0;
        if (rst) begin
            state <= IDLE;
        end else if (start) begin
            state <= LOAD;
            idx <= 0;
            consumed <= 0;
            length <= msg_len;
            padded <= 0;
            last <= 0;
        end else case (state)
            ADD: begin
                idx <= next_idx;
                // Only the final block completes all eight shifts here.
                if (idx=={5'd3,last}) begin
                    idx <= 0;
                    state <= last ? IDLE : LOAD;
                    done <= last;
                end
            end
            LOAD: if (accept) begin
                if (din_ready) consumed <= consumed+1'b1;
                else begin
                    padded <= 1;
                    if (idx<=55) last <= 1;
                end
                idx <= next_idx;
                if (idx==63) state <= ROUND;
            end
            ROUND: begin
                idx <= next_idx;
                if (idx==63) state <= ADD;
            end
            default: state <= IDLE;
        endcase
    end
endmodule

// Preserve each two-input carry chain through synth_ice40. Letting Yosys
// merge adjacent adds into a carry-save tree costs extra LUTs on iCE40.
/* verilator lint_off DECLFILENAME */
module sha256_add(input wire [31:0] x,y, output wire [31:0] sum);
`ifdef SYNTHESIS
    wire [31:0] carry;
    assign carry[0] = 1'b0;
    genvar i;
    generate for (i=0; i<32; i=i+1) begin : bit_add
        if (i<31) begin : carry_out
            SB_CARRY c(.I0(x[i]), .I1(y[i]), .CI(carry[i]), .CO(carry[i+1]));
        end
        SB_LUT4 #(.LUT_INIT(16'h6996)) s(
            .I0(1'b0), .I1(x[i]), .I2(y[i]), .I3(carry[i]), .O(sum[i]));
    end endgenerate
`else
    assign sum = x + y;
`endif
endmodule
/* verilator lint_on DECLFILENAME */
