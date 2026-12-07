/* ----------------------------------------------------------------------------------------------------------------------

PS-FPGA Licenses (DUAL License GPLv2 and commercial license)

This PS-FPGA source code is copyright 2019 Romain PIQUOIS and licensed under the GNU General Public License v2.0, 
 and a commercial licensing option.
If you wish to use the source code from PS-FPGA, email laxer3a [at] hotmail [dot] com for commercial licensing.

See LICENSE file.
---------------------------------------------------------------------------------------------------------------------- */

// signed divider
module divider_xil
#(  parameter Width = 32,
    parameter [Width-1:0] Regs  = 0 )
(
    input               clk,
    input  [Width-1:0]  numerator,    // dividend
    input  [Width-1:0]  denominator,  // divisor
    output [Width-1:0]  quotient
);

    localparam L = Width;

    reg [Width-1:0] p_m[L:0]; // dividend
    reg [Width-1:0] p_n[L:0]; // diviser
    reg [Width-1:0] p_q[L:0]; // quotient
    reg [Width-1:0] p_r[L:0]; // remainder


    localparam [L-1:0] reg_stage = Regs; // calc one day

    always @* begin
        p_m[L] = numerator[Width-1]   ? 0 - numerator   : numerator;
        p_n[L] = denominator[Width-1] ? 0 - denominator : denominator;
        p_q[L] = 0;
        p_r[L] = 0;
    end

    wire invert_in_w = (numerator[Width-1] != denominator[Width-1]);

    reg [4:0] invert_q;

    always @ (posedge clk)
        invert_q <= {invert_in_w, invert_q[4:1]};

    wire invert_out_w = invert_q[0];

    generate
        genvar i;
        for (i=L-1; i >= 0; i=i-1) begin : gen_div
            wire [Width-1:0] sum  = (p_r[i+1] << 1) + p_m[i+1][Width-1];
            wire [Width  :0] diff = sum - p_n[i+1];

            wire [Width-1:0] n_m =  p_m[i+1] << 1;
            wire [Width-1:0] n_n =  p_n[i+1];
            wire [Width-1:0] n_q = (p_q[i+1] << 1) + !diff[Width];
            wire [Width-1:0] n_r = diff[Width] ? sum : diff[Width-1:0];

            if (reg_stage[i]) begin : gen_ff
                always @ ( posedge clk) begin
                    p_m[i] <= n_m;
                    p_n[i] <= n_n;
                    p_q[i] <= n_q;
                    p_r[i] <= n_r;
                end
            end else begin : gen_comb
                always @* begin
                    p_m[i] = n_m;
                    p_n[i] = n_n;
                    p_q[i] = n_q;
                    p_r[i] = n_r;
                end
            end
        end
    endgenerate

    assign quotient = invert_out_w ? (-p_q[0]) : p_q[0];


endmodule

module divider_gpu_pipe #(
    parameter OUTSIZE = 21
)(
    input clk,
    input signed [31:0] numerator,
    input signed [21:0] denominator,
    output reg signed [OUTSIZE-1:0] quotient
);
    reg [31:0] num [0:16];
    reg [21:0] den [0:16];
    reg [20:0] remn [0:16];
    reg [OUTSIZE-1:0] quo [0:16];
    reg negative [0:16];

    always @(posedge clk) begin
        num[0] <= numerator[31] ? -numerator : numerator;
        den[0] <= denominator[21] ? -denominator : denominator;
        remn[0] <= 21'd0;
        quo[0] <= {OUTSIZE{1'b0}};
        negative[0] <= numerator[31] ^ denominator[21];
    end

    genvar j;
    generate for (j=0; j<16; j=j+1) begin : gpu_div_stage
        wire [21:0] trial0 = {remn[j], num[j][31]};
        wire [22:0] diff0 = {1'b0,trial0} - {1'b0,den[j]};
        wire take0 = !diff0[22];
        wire [20:0] rem0 = take0 ? diff0[20:0] : trial0[20:0];
        wire [21:0] trial1 = {rem0, num[j][30]};
        wire [22:0] diff1 = {1'b0,trial1} - {1'b0,den[j]};
        wire take1 = !diff1[22];
        wire [20:0] rem1 = take1 ? diff1[20:0] : trial1[20:0];
        always @(posedge clk) begin
            num[j+1] <= num[j] << 2;
            den[j+1] <= den[j];
            remn[j+1] <= rem1;
            quo[j+1] <= (quo[j] << 2) | {{(OUTSIZE-2){1'b0}},take0,take1};
            negative[j+1] <= negative[j];
        end
    end endgenerate

    always @(posedge clk)
        quotient <= negative[16] ? -quo[16] : quo[16];
endmodule
