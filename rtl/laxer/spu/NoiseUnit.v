/* ----------------------------------------------------------------------------------------------------------------------

PS-FPGA Licenses (DUAL License GPLv2 and commercial license)

This PS-FPGA source code is copyright (C) 2019 Romain PIQUOIS and licensed under the GNU General Public License v2.0, 
 and a commercial licensing option.
If you wish to use the source code from PS-FPGA, email laxer3a [at] hotmail [dot] com for commercial licensing.

See LICENSE file.
---------------------------------------------------------------------------------------------------------------------- */

/***************************************************************************************************************************************
	Verilog code done by Laxer3A v1.0
 **************************************************************************************************************************************/
module NoiseUnit(
	input			clk,
	input			i_nrst,
	input 			i_ctrl44Khz,
	input	[3:0]	i_noiseShift,
	input   [3:0]	i_noiseStep,
	
	output [15:0] 	o_noiseOut
);

reg [16:0] noisePhase;
reg [15:0] noiseLevel;
wire [16:0] phase = noisePhase << i_noiseShift;
wire [2:0] eighth = phase[16:14];
wire extraClock = (eighth == 3'd1 && i_noiseStep != 4'd12) ||
                  (eighth == 3'd5 && (i_noiseStep == 4'd10 || i_noiseStep == 4'd9)) ||
                  (eighth == 3'd3 && i_noiseStep == 4'd9);
wire advance = (&i_noiseShift) || ((phase[13:0] == 14'd0) && (!eighth[0] || extraClock));
wire feedback = ~(noiseLevel[15] ^ noiseLevel[12] ^ noiseLevel[11] ^ noiseLevel[10]);
always @(posedge clk) begin
    if (!i_nrst) begin
        noisePhase <= 17'd0;
        noiseLevel <= 16'd1;
    end else if (i_ctrl44Khz) begin
        noisePhase <= noisePhase + 17'd1;
        if (advance) noiseLevel <= {noiseLevel[14:0], feedback};
    end
end
assign o_noiseOut = noiseLevel;
endmodule
