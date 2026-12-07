/* ----------------------------------------------------------------------------------------------------------------------

PS-FPGA Licenses (DUAL License GPLv2 and commercial license)

This PS-FPGA source code is copyright 2019 Romain PIQUOIS and licensed under the GNU General Public License v2.0, 
 and a commercial licensing option.
If you wish to use the source code from PS-FPGA, email laxer3a [at] hotmail [dot] com for commercial licensing.

See LICENSE file.
---------------------------------------------------------------------------------------------------------------------- */

module dividerWrapper#(
	parameter OUTSIZE  = 20
)
(
	input					clock,
	input signed  [31:0]	numerator,
	input signed  [21:0]	denominator,
	output signed [OUTSIZE-1:0]	outputV
);

// Use the same registered implementation in simulation and synthesis.
divider_gpu_pipe #(.OUTSIZE(OUTSIZE)) div_inst (
    .clk(clock),
    .numerator(numerator),
    .denominator(denominator),
    .quotient(outputV)
);
endmodule
