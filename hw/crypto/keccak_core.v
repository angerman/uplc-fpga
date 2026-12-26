// Keccak-f[1600] with two 200-byte banks in one 512x8 EBR. A byte at
// {bank,lane,z} contains bits 8*z..8*z+7 of lane x+5*y, LSB first.
module keccak_core (
    input wire clk, rst, init,
    input wire [1:0] mode,
    input wire absorb_valid,
    input wire [7:0] absorb_byte,
    input wire finalize, squeeze_next,
    output wire ready, squeeze_valid,
    output wire [7:0] squeeze_byte
);
    localparam CLEAR=0, IDLE=1, ABSORB=2, PAD=3, LAST=4, OUTPUT_BYTE=5,
               BEGIN_ROUND=6, PARITY_READ=7, PARITY=8, THETA_READ=9,
               THETA=10, ROT_READ=11, ROTATE=12, ROW_READ=13,
               ROW=14, CHI=15;
    reg [3:0] phase;
    reg [7:0] pos, rate_end, suffix, incoming;
    reg squeezing;
    reg [4:0] round, lane;
    reg [2:0] z, x;
    reg [7:0] a,b,c,d,e,previous;
    reg [4:0] carry;
    reg first;
    reg [10:0] mapping;
    reg [6:0] rc;
    always @* begin
        // pi destination followed by rho rotation in bits.
        case (lane)
            0: mapping = {5'd0,6'd0};
            1: mapping = {5'd10,6'd1};
            2: mapping = {5'd20,6'd62};
            3: mapping = {5'd5,6'd28};
            4: mapping = {5'd15,6'd27};
            5: mapping = {5'd16,6'd36};
            6: mapping = {5'd1,6'd44};
            7: mapping = {5'd11,6'd6};
            8: mapping = {5'd21,6'd55};
            9: mapping = {5'd6,6'd20};
            10: mapping = {5'd7,6'd3};
            11: mapping = {5'd17,6'd10};
            12: mapping = {5'd2,6'd43};
            13: mapping = {5'd12,6'd25};
            14: mapping = {5'd22,6'd39};
            15: mapping = {5'd23,6'd41};
            16: mapping = {5'd8,6'd45};
            17: mapping = {5'd18,6'd15};
            18: mapping = {5'd3,6'd21};
            19: mapping = {5'd13,6'd8};
            20: mapping = {5'd14,6'd18};
            21: mapping = {5'd24,6'd2};
            22: mapping = {5'd9,6'd61};
            23: mapping = {5'd19,6'd56};
            24: mapping = {5'd4,6'd14};
            default: mapping = 0;
        endcase
        // Only bits 2^j-1 are nonzero in the round constants.
        case (round)
            0: rc = 7'b0000001;
            1: rc = 7'b0011010;
            2: rc = 7'b1011110;
            3: rc = 7'b1110000;
            4: rc = 7'b0011111;
            5: rc = 7'b0100001;
            6: rc = 7'b1111001;
            7: rc = 7'b1010101;
            8: rc = 7'b0001110;
            9: rc = 7'b0001100;
            10: rc = 7'b0110101;
            11: rc = 7'b0100110;
            12: rc = 7'b0111111;
            13: rc = 7'b1001111;
            14: rc = 7'b1011101;
            15: rc = 7'b1010011;
            16: rc = 7'b1010010;
            17: rc = 7'b1001000;
            18: rc = 7'b0010110;
            19: rc = 7'b1100110;
            20: rc = 7'b1111001;
            21: rc = 7'b1011000;
            22: rc = 7'b0100001;
            23: rc = 7'b1110100;
            default: rc = 0;
        endcase
    end

    reg [7:0] mem[0:511];
    reg [7:0] q;
    reg [8:0] addr;
    reg [7:0] data;
    reg write;
    always @(posedge clk) begin
        q <= mem[addr];
        if (write) mem[addr] <= data;
    end

    wire [7:0] iota = z==0 ? {rc[3],3'd0,rc[2],1'b0,rc[1:0]} :
                      z==1 ? {rc[4],7'd0} : z==3 ? {rc[5],7'd0} :
                      z==7 ? {rc[6],7'd0} : 0;
    wire [15:0] rotated = {q,previous} << mapping[2:0];
    always @* begin
        addr = {1'b0,lane,z};
        write = 0;
        data = 0;
        case (phase)
            CLEAR: begin addr = {1'b0,pos}; write = 1; end
            IDLE, OUTPUT_BYTE, PAD: addr = {1'b0,pos};
            ABSORB: begin
                addr = {1'b0,pos};
                data = q ^ incoming;
                write = 1;
            end
            LAST: begin addr = {1'b0,pos}; data = q ^ 8'h80; write = 1; end
            THETA: begin write = 1; data = q ^ e ^ {b[6:0],carry[1]}; end
            ROTATE: begin
                addr = {1'b1,mapping[10:6],z+mapping[5:3]};
                write = !first;
                data = rotated[15:8];
            end
            ROW_READ, ROW: addr = {1'b1,lane,z};
            CHI: begin write = 1; data = a ^ (~b & c) ^ (lane==0 ? iota : 8'd0); end
            default: ;
        endcase
    end
    assign ready = phase == IDLE;
    assign squeeze_valid = ready && squeezing;
    assign squeeze_byte = q;

    always @(posedge clk) begin
        if (rst || init) begin
            phase <= CLEAR;
            pos <= 0;
            squeezing <= 0;
            rate_end <= mode==0 ? 167 : 135;
            suffix <= mode==3 ? 1 : mode==2 ? 6 : 31;
        end else case (phase)
            CLEAR: if (pos==199) begin pos <= 0; phase <= IDLE; end
                   else pos <= pos+1'b1;
            IDLE: begin
                round <= 0;
                if (squeezing) begin
                    if (squeeze_next) begin
                        pos <= pos==rate_end ? 0 : pos+1'b1;
                        phase <= pos==rate_end ? BEGIN_ROUND : OUTPUT_BYTE;
                    end
                end else if (finalize || absorb_valid) begin
                    squeezing <= finalize;
                    incoming <= finalize ? suffix ^ (pos==rate_end ? 8'h80 : 0) : absorb_byte;
                    phase <= ABSORB;
                end
            end
            ABSORB: if (pos==rate_end) begin pos <= 0; phase <= BEGIN_ROUND; end
                    else if (squeezing) begin pos <= rate_end; phase <= PAD; end
                    else begin pos <= pos+1'b1; phase <= IDLE; end
            PAD: phase <= LAST;
            LAST: begin pos <= 0; phase <= BEGIN_ROUND; end
            OUTPUT_BYTE: phase <= IDLE;
            BEGIN_ROUND: begin
                // Prime the rotation carries with the high byte of each column.
                lane <= 0; z <= 7; first <= 1;
                phase <= PARITY_READ;
            end
            PARITY_READ: phase <= PARITY;
            PARITY: begin
                {a,b,c,d,e} <= {b,c,d,e, (lane<5 ? q : a^q)};
                lane <= lane+1'b1;
                phase <= PARITY_READ;
                if (lane==24) begin
                    lane <= 0;
                    if (first) begin
                        carry <= {a[7]^q[7],e[7],d[7],c[7],b[7]};
                        first <= 0;
                        z <= 0;
                    end else phase <= THETA_READ;
                end
            end
            THETA_READ: phase <= THETA;
            THETA: begin
                {a,b,c,d,e} <= {b,c,d,e,a};
                carry <= {carry[0],carry[4:1]};
                lane <= lane+1'b1;
                phase <= THETA_READ;
                if (lane==24) begin
                    carry <= {a[7],e[7],d[7],c[7],b[7]};
                    lane <= 0;
                    if (z==7) begin first <= 1; phase <= ROT_READ; end
                    else begin z <= z+1'b1; phase <= PARITY_READ; end
                end
            end
            ROT_READ: phase <= ROTATE;
            ROTATE: begin
                previous <= q;
                first <= 0;
                phase <= ROT_READ;
                z <= z+1'b1;
                if (z==7 && !first) begin
                    if (lane==24) begin lane <= 0; x <= 0; phase <= ROW_READ; end
                    else begin lane <= lane+1'b1; z <= 7; first <= 1; end
                end
            end
            ROW_READ: phase <= ROW;
            ROW: begin
                {a,b,c,d,e} <= {b,c,d,e,q};
                if (x==4) begin lane <= lane-4; phase <= CHI; x <= 0; end
                else begin lane <= lane+1'b1; phase <= ROW_READ; x <= x+1'b1; end
            end
            CHI: begin
                {a,b,c,d,e} <= {b,c,d,e,a};
                lane <= lane+1'b1;
                x <= x+1'b1;
                if (x==4) begin
                    x <= 0;
                    phase <= ROW_READ;
                    if (lane==24) begin
                        lane <= 0;
                        z <= z+1'b1;
                        if (z==7) begin
                            round <= round+1'b1;
                            phase <= round==23 ? (squeezing ? OUTPUT_BYTE : IDLE) : BEGIN_ROUND;
                        end
                    end
                end
            end
            default: phase <= CLEAR;
        endcase
    end
endmodule
