/* ----------------------------------------------------------------------------------------------------------------------

PS-FPGA Licenses (DUAL License GPLv2 and commercial license)

This PS-FPGA source code is copyright (C) 2019 Romain PIQUOIS and licensed under the GNU General Public License v2.0, 
 and a commercial licensing option.
If you wish to use the source code from PS-FPGA, email laxer3a [at] hotmail [dot] com for commercial licensing.

See LICENSE file.
---------------------------------------------------------------------------------------------------------------------- */

// Envelope step and accumulator increment (PSX-SPX envelope generator).
// A voice retains the low 15 bits of its accumulator between sample ticks.
module ADSRCycleCountModule (
    input [4:0] i_EnvShift,
    input signed [3:0] i_EnvStep,
    input signed [15:0] i_adsrLevel,
    input i_shift2ExpIncr,
    input i_step2ExpDecr,
    input i_rateFrozen,
    output reg [15:0] o_CounterIncrement,
    output reg signed [15:0] o_AdsrStep
);
    wire [3:0] stepShift = (i_EnvShift < 5'd11) ? (4'd11 - i_EnvShift[3:0]) : 4'd0;
    wire [4:0] countShift = (i_EnvShift > 5'd11) ? (i_EnvShift - 5'd11) : 5'd0;
    wire signed [15:0] baseStep = $signed({{12{i_EnvStep[3]}},i_EnvStep}) <<< stepShift;
    wire signed [31:0] scaledStep = baseStep * i_adsrLevel;
    wire [15:0] baseIncrement = 16'h8000 >> countShift;
    always @* begin
        o_CounterIncrement = baseIncrement;
        o_AdsrStep = baseStep;
        if (i_step2ExpDecr) begin
            o_AdsrStep = scaledStep >>> 15;
        end else if (i_shift2ExpIncr) begin
            if (i_EnvShift < 5'd10)
                o_AdsrStep = baseStep >>> 2;
            else if (i_EnvShift == 5'd10) begin
                o_AdsrStep = baseStep >>> 1;
                o_CounterIncrement = baseIncrement >> 1;
            end else
                o_CounterIncrement = baseIncrement >> 2;
        end
        // The all-ones rate freezes the envelope. Other rates retain at least
        // one accumulator increment, including shifts above 26.
        if (i_rateFrozen)
            o_CounterIncrement = 16'd0;
        else if (o_CounterIncrement == 16'd0)
            o_CounterIncrement = 16'd1;
    end
endmodule
