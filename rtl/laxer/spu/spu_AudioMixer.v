/* ----------------------------------------------------------------------------------------------------------------------

PS-FPGA Licenses (DUAL License GPLv2 and commercial license)

This PS-FPGA source code is copyright (C) 2019 Romain PIQUOIS and licensed under the GNU General Public License v2.0, 
 and a commercial licensing option.
If you wish to use the source code from PS-FPGA, email laxer3a [at] hotmail [dot] com for commercial licensing.

See LICENSE file.
---------------------------------------------------------------------------------------------------------------------- */

module spu_AudioMixer(
	input					i_clk,
	input					i_rst,
	input                   i_debugReverbOff,
	
	input	signed	[20:0]	i_sumLeft,
	input	signed	[20:0]	i_sumRight,
	input	signed	[20:0]	i_sumReverb,
	input					i_ctrlSendOut,
	
	input					i_side22Khz,
	
	// Register from outside
	input					i_reg_SPUNotMuted,
	input					i_reg_CDAudioEnabled,
	input					i_reg_CDAudioReverbEnabled,
	input	signed	[15:0]	i_reg_CDVolumeL,
	input	signed	[15:0]	i_reg_CDVolumeR,
	input	signed  [15:0]	i_reg_mainVolLeft,
	input	signed  [15:0]	i_reg_mainVolRight,
	input   signed  [15:0]  i_reg_reverbVolLeft,
	input   signed  [15:0]  i_reg_reverbVolRight,
	input					i_reg_ReverbEnable,

	input   signed [15:0]	i_accReverb,
	output signed   [15:0]  o_lineIn,
	
	// From CD Rom Drive Audio
	input					i_CDRomInL_valid,
	input			[15:0]	i_CDRomInL,
	input					i_CDRomInR_valid,
	input			[15:0]	i_CDRomInR,
	
	output			[15:0]	o_storedCDRomInL,
	output			[15:0]	o_storedCDRomInR,

	// To DAC, final samples.
	output signed	[15:0]	o_AOUTL,
	output signed	[15:0]	o_AOUTR,
	output					o_VALIDOUT
);

// Because we scan per channel.
reg  signed [15:0] reg_CDRomInL,reg_CDRomInR;
// Select correct volume based on 22 Khz switch bit.
wire signed [15:0] volume			= i_side22Khz ? i_reg_reverbVolRight : i_reg_reverbVolLeft;
wire signed [31:0] valueReverb      = i_accReverb * volume; 
wire signed [15:0] valueReverbFinal = (valueReverb == 32'sd1073741824) ? 16'sh7fff : valueReverb[30:15];
reg  signed [15:0] regValueReverbLeft,regValueReverbRight;

always @(posedge i_clk) begin
	if (i_rst) begin
		reg_CDRomInL 		<= 16'd0; 
		reg_CDRomInR		<= 16'd0; 
		regValueReverbLeft	<= 16'd0;
		regValueReverbRight	<= 16'd0;
	end else begin
		if (i_CDRomInL_valid) begin
			reg_CDRomInL <= i_CDRomInL; 
		end
		if (i_CDRomInR_valid) begin
			reg_CDRomInR <= i_CDRomInR;
		end

		if (i_ctrlSendOut) begin
			if (i_side22Khz) begin
				// Right Side
				regValueReverbRight <= valueReverbFinal;
			end else begin
				// Left Side
				regValueReverbLeft  <= valueReverbFinal;
			end
		end
	end
end

wire signed [31:0] tmpCDRomL = reg_CDRomInL * i_reg_CDVolumeL;
wire signed [31:0] tmpCDRomR = reg_CDRomInR * i_reg_CDVolumeR;
wire signed [15:0] CD_addL   = (tmpCDRomL == 32'sd1073741824) ? 16'sh7fff : tmpCDRomL[30:15];
wire signed [15:0] CD_addR   = (tmpCDRomR == 32'sd1073741824) ? 16'sh7fff : tmpCDRomR[30:15];

wire signed [15:0] CdSideL	= i_reg_CDAudioEnabled	? CD_addL : 16'd0;
wire signed [15:0] CdSideR	= i_reg_CDAudioEnabled	? CD_addR : 16'd0;
// wire signed [15:0] ExtSide = reg_ExtEnabled		? (extInput * extLRVolume) : 16'd0; // Volume R + L

// --------------------------------------------------------------------------------------
//		Reverb Input (1536 / 768 / 16)
// --------------------------------------------------------------------------------------
// Get CD Data post-volume for REVERB : Enabled ? If so, which side ?
wire signed [15:0] cdReverbInput = i_reg_CDAudioReverbEnabled ? (i_side22Khz ? CdSideR : CdSideL) : 16'sd0;
// Sum CD Reverb and Voice Reverb.
wire signed [20:0] reverbFull	 = (i_reg_SPUNotMuted ? i_sumReverb : 21'sd0) + {{5{cdReverbInput[15]}},cdReverbInput};
// [Assign clamped value to Reverb INPUT]
clampSRange #(.INW(21),.OUTW(16)) Reverb_Clamp(.valueIn(reverbFull),.valueOut(o_lineIn));

// --------------------------------------------------------------------------------------
//		Mix
// --------------------------------------------------------------------------------------
wire signed [15:0] wetL = i_debugReverbOff ? 16'sd0 :
    ((i_ctrlSendOut && !i_side22Khz) ? valueReverbFinal : regValueReverbLeft);
wire signed [15:0] wetR = i_debugReverbOff ? 16'sd0 :
    ((i_ctrlSendOut && i_side22Khz) ? valueReverbFinal : regValueReverbRight);
wire signed [20:0] mixL = (i_reg_SPUNotMuted ? i_sumLeft : 21'sd0) +
    {{5{CdSideL[15]}},CdSideL} + {{5{wetL[15]}},wetL};
wire signed [20:0] mixR = (i_reg_SPUNotMuted ? i_sumRight : 21'sd0) +
    {{5{CdSideR[15]}},CdSideR} + {{5{wetR[15]}},wetR};
wire signed [15:0] clippedL, clippedR;
clampSRange #(.INW(21),.OUTW(16)) MixClampL(.valueIn(mixL),.valueOut(clippedL));
clampSRange #(.INW(21),.OUTW(16)) MixClampR(.valueIn(mixR),.valueOut(clippedR));
wire signed [31:0] productL = clippedL * i_reg_mainVolLeft;
wire signed [31:0] productR = clippedR * i_reg_mainVolRight;
wire signed [15:0] outL = (productL == 32'sd1073741824) ? 16'sh7fff : productL[30:15];
wire signed [15:0] outR = (productR == 32'sd1073741824) ? 16'sh7fff : productR[30:15];

assign o_AOUTL		= outL;
assign o_AOUTR		= outR;
assign o_VALIDOUT	= i_ctrlSendOut;
assign o_storedCDRomInL	= reg_CDRomInL;
assign o_storedCDRomInR	= reg_CDRomInR;

endmodule
