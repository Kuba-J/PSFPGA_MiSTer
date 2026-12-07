/* ----------------------------------------------------------------------------------------------------------------------

PS-FPGA Licenses (DUAL License GPLv2 and commercial license)

This PS-FPGA source code is copyright  2019 Romain PIQUOIS and licensed under the GNU General Public License v2.0, 
 and a commercial licensing option.
If you wish to use the source code from PS-FPGA, email laxer3a [at] hotmail [dot] com for commercial licensing.

See LICENSE file.
---------------------------------------------------------------------------------------------------------------------- */

/*	
	Playstation MDEC YUV -> RGB Hardware conversion.
	Done by Laxer3A
	-------------------------------------------------
	Combinatioral Computation of YUV->RGB Conversion.
	-------------------------------------------------
	
	Formula :
	---------------------------------------------------
	R=(359/256 * Cr)                 + Y
	G=(-88/256 * Cb)+(-183/256 * Cr) + Y
	B=(454/256 * Cb)                 + Y
	
	* Input Values from Cr/Cb/Y are already clamped -128..+127
	* Values from RGB are also clamped [0..255] 
	  or [-128..+127] depending on i_unsigned bit.
	---------------------------------------------------
*/
module YUV2RGBCompute (
	input					i_YOnly,
	input 					i_signed,
	input [1:0] i_format,
	input i_dither15,

	input	signed 	[7:0]	i_valueY,
	input	signed 	[7:0]	i_valueCr,
	input	signed 	[7:0]	i_valueCb,
	
	output	[7:0]			o_r,
	output	[7:0]			o_g,
	output	[7:0]			o_b
);
    wire signed [16:0] cr_r = i_valueCr * 10'sd359;
    wire signed [16:0] cr_g = i_valueCr * -10'sd183;
    wire signed [16:0] cb_g = i_valueCb * -10'sd88;
    wire signed [16:0] cb_b = i_valueCb * 10'sd454;
    wire signed [16:0] chroma_g = cb_g + $signed({cr_g[16:5],5'b0});
    wire mode15 = (i_format == 2'd3) && !i_dither15;

    function [7:0] convertChannel;
        input signed [7:0] y;
        input signed [16:0] chroma;
        input round15;
        input unsignedOut;
        reg signed [16:0] wrapped;
        reg signed [17:0] result;
        reg [7:0] packedValue;
        begin
            wrapped = $signed({y[7],y,8'b0}) + chroma;
            result = $signed({wrapped[16],wrapped});
            if (round15) begin
                result = (result + 18'sd1024) >>> 11;
                if (result < -18'sd16) result = -18'sd16;
                else if (result > 18'sd15) result = 18'sd15;
                packedValue = {result[4:0],3'b0};
            end else begin
                result = (result + 18'sd128) >>> 8;
                if (result < -18'sd128) result = -18'sd128;
                else if (result > 18'sd127) result = 18'sd127;
                packedValue = result[7:0];
            end
            convertChannel = packedValue ^ (unsignedOut ? 8'h80 : 8'h00);
        end
    endfunction

    function [7:0] monochrome;
        input signed [7:0] y;
        input fourBit;
        input unsignedOut;
        reg signed [8:0] nibble;
        reg [7:0] packedValue;
        begin
            if (fourBit) begin
                nibble = ($signed({y[7],y}) + 9'sd8) >>> 4;
                if (nibble > 9'sd7) nibble = 9'sd7;
                packedValue = {nibble[3:0],4'b0};
            end else packedValue = y;
            monochrome = packedValue ^ (unsignedOut ? 8'h80 : 8'h00);
        end
    endfunction
    wire [7:0] grey = monochrome(i_valueY, i_format == 2'd0, !i_signed);
    assign o_r = i_YOnly ? grey : convertChannel(i_valueY, cr_r, mode15, !i_signed);
    assign o_g = i_YOnly ? grey : convertChannel(i_valueY, chroma_g, mode15, !i_signed);
    assign o_b = i_YOnly ? grey : convertChannel(i_valueY, cb_b, mode15, !i_signed);
endmodule
