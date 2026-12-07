/* ----------------------------------------------------------------------------------------------------------------------

PS-FPGA Licenses (DUAL License GPLv2 and commercial license)

This PS-FPGA source code is copyright 2019 Romain PIQUOIS and licensed under the GNU General Public License v2.0, 
 and a commercial licensing option.
If you wish to use the source code from PS-FPGA, email laxer3a [at] hotmail [dot] com for commercial licensing.

See LICENSE file.
---------------------------------------------------------------------------------------------------------------------- */

`include "gpu_def.sv"

module gpu_setupunit(
	input						i_clk,

	input						i_bIsLineCommand,
	input						i_bIsRectCommand,

	// --------------------------
	// Vertex registers
	// --------------------------
	input signed [11:0] 		RegX0,
	input signed [11:0] 		RegY0,
	input signed [11:0] 		RegX1,
	input signed [11:0] 		RegY1,
	input signed [11:0] 		RegX2,
	input signed [11:0] 		RegY2,

	input         [7:0] 		RegR0,
	input         [7:0] 		RegG0,
	input         [7:0] 		RegB0,
	input         [7:0] 		RegU0,
	input         [7:0] 		RegV0,
	input         [7:0] 		RegR1,
	input         [7:0] 		RegG1,
	input         [7:0] 		RegB1,
	input         [7:0] 		RegU1,
	input         [7:0] 		RegV1,
	input         [7:0] 		RegR2,
	input         [7:0] 		RegG2,
	input         [7:0] 		RegB2,
	input         [7:0] 		RegU2,
	input         [7:0] 		RegV2,

	// --------------------------
	// GPU registers
	// --------------------------
	input         [9:0]			GPU_REG_DrawAreaX0,
	input         [9:0]			GPU_REG_DrawAreaY0,
	input         [9:0]			GPU_REG_DrawAreaX1,
	input         [9:0]			GPU_REG_DrawAreaY1,
	input						GPU_REG_TextureXFlip,
	input						GPU_REG_TextureYFlip,

	// --------------------------
	// State machine Control signal when setup
	// --------------------------
	input [4:0]					i_interpolationCounter,
    input                       i_interpIssue,
    input                       i_interpReset,
	input						i_assignRectSetup,
	
	// --------------------------
	// Runtime parameters
	// --------------------------
	input signed [11:0]			i_pixelX,
	input signed [11:0]			i_pixelY,
	
	input						i_scanDirectionR2L, // 0=L2R, 1=R2L
	input						i_dirReg,
	
	// ------------------------------------------
	// Line runtime logic control
	input						i_memorizeLineEqu,
	input						i_lineStart,
	input                       i_loadNext,
    input                       i_rasterMathActive,
    input [2:0]                 i_selNextX,
    input [2:0]                 i_selNextY,
    input                       i_interlaceStep,
    output                      o_rasterMathReady,
	// Next Pixel for line algorithm
	output signed [11:0]		o_nextLineX,
	output signed [11:0]		o_nextLineY,
	
	
	// ------------------------------------------
	// Feedback for rendering state machine (rasterization)
	output						o_isNULLDET,
	output						o_isNegXAxis,
	output						o_isValidPixelL,
	output						o_isValidPixelR,
	output						o_earlyTriangleReject,
	output						o_earlyLineReject,
	output						o_edgeDidNOTSwitchLeftRightBB,
	output						o_reachEdgeTriScan,
	
	output						o_isValidHorizontalTriBbox,
	output						o_isRightPLXmaxTri,
	output						o_isInsideBBoxTriRectL,
	output						o_isInsideBBoxTriRectR,
	output						o_isBottomInsideBBox,
	output						o_isLineInsideDrawArea,
	output						o_isLineLeftPix,
	output						o_isLineRightPix,
	output						o_isNegPreB,
	
	output						o_insideTriangle,
	output						o_outSideLeft,
	output						o_outSideRight,
	output						o_further,

	// ------------------------------------------
	// Triangle BB for scanner
	output signed [11:0]		o_minTriDAX0,
	output signed [11:0]		o_maxTriDAX1,
	output signed [11:0]		o_minTriDAY0,
	
`ifdef LAXER
	output        [7:0]			o_prefetchU,
	output        [7:0]			o_prefetchV,
`endif
	
	// ------------------------------------------
	// Output RGBUV per pixel (Left / Right pipeline)
	output	signed [7:0] 		o_pixRL,
	output	signed [7:0] 		o_pixGL,
	output	signed [7:0] 		o_pixBL,
	output	signed [7:0] 		o_pixUL,
	output	signed [7:0] 		o_pixVL,

	output	signed [7:0] 		o_pixRR,
	output	signed [7:0] 		o_pixGR,
	output	signed [7:0] 		o_pixBR,
	output	signed [7:0] 		o_pixUR,
	output	signed [7:0] 		o_pixVR
);
	parameter EQUMSB		= 22; // 11bit signed * 11 bit signed.

	// Alias
	wire signed [11:0] pixelX = i_pixelX;
	wire signed [11:0] pixelY = i_pixelY;

	// ---------------------------------------------------------------------------------------------------------------------
	//  [ Setup Stage ]
	// ---------------------------------------------------------------------------------------------------------------------

	// Range -2047..+2047 (2048 NOT VALID FOR NOW)
	// TO CHECK HW : If we use -1024 offset and -1024 vertex, do we get 0 coordinate ?
	// [SETUP] Do assign value at loading directly.
	wire signed [11:0] nRegX0	= -RegX0;
	wire signed [11:0] nRegY0	= -RegY0;
	wire signed [11:0] nRegX1	= -RegX1;
	wire signed [11:0] nRegY1	= -RegY1;
	wire signed [11:0] nRegX2	= -RegX2;
	wire signed [11:0] nRegY2	= -RegY2;

    wire signed [11:0] preA = RegX2 - RegX0;
    wire signed [11:0] preB = RegY2 - RegY0;
    wire signed [11:0] c    = RegX1 - RegX0;
    wire signed [11:0] negc = RegX0 - RegX1;
    wire signed [11:0] d    = RegY1 - RegY0;
    wire signed [11:0] negd = RegY0 - RegY1;
    wire signed [11:0] e    = RegX2 - RegX1;
    wire signed [11:0] f    = RegY1 - RegY2;

	// For all coordinate testing.
	wire signed [11:0]  extDAX0 = { 2'd0 , GPU_REG_DrawAreaX0 };
	wire signed [11:0]  extDAY0 = { 2'd0 , GPU_REG_DrawAreaY0 };
	wire signed [11:0]  extDAX1 = { 2'd0 , GPU_REG_DrawAreaX1 };
	wire signed [11:0]  extDAY1 = { 2'd0 , GPU_REG_DrawAreaY1 };

	wire signed [11:0]  LPixelX = { pixelX[11:1], 1'b0 };
	wire signed [11:0]  RPixelX = { pixelX[11:1], 1'b1 };

	// TODO optimize code for clarity (remove assign)
	wire				isRightPLXmaxTri;
	wire 				isLineRightPix;
	wire				isLineLeftPix;
	wire				isLineInsideDrawArea;
	wire				isInsideBBoxTriRectL;
	wire				isInsideBBoxTriRectR;

	// Test Current Pixel Pair against [Drawing Area]
	// [NEEDED FOR LINES] : Line are scanned independantly from draw area.
	wire				isTopInside 		= pixelY  >= extDAY0;
	wire				isBottomInside		= pixelY  <= extDAY1;
	wire				isTopInsideBBox		= pixelY  >= minTriDAY0; // PIXEL IS EXCLUSIVE
	wire				isBottomInsideBBox	= pixelY  <= maxTriDAY1; // PIXEL IS INCLUSIVE

	wire				isLeftPLXInside	= LPixelX >= extDAX0;
	wire				isLeftPRXInside	= RPixelX >= extDAX0;
	wire				isRightPLXInside= LPixelX <= extDAX1; // PIXEL IS INCLUSIVE
	wire				isRightPRXInside= RPixelX <= extDAX1; // PIXEL IS INCLUSIVE
	// [NEEDED FOR TRIANGLE AND RECTANGLE] : Intersection of draw area AND bounding box.
	wire				isLeftPLXminTri = LPixelX >= minTriDAX0;
	wire				isLeftPRXminTri = RPixelX >= minTriDAX0;
	assign				isRightPLXmaxTri= LPixelX <= maxTriDAX1; // PIXEL IS INCLUSIVE
	wire				isRightPRXmaxTri= RPixelX <= maxTriDAX1; // PIXEL IS INCLUSIVE

	wire				isValidHorizontal			= isTopInside     & isBottomInside;
	wire				isValidHorizontalTriBbox	= isTopInsideBBox & isBottomInsideBBox;

	// Test Current Pixel For Line primitive : Check vertically against the DRAW AREA and select the pixel in the PAIR (odd/even) that match the result of the pixel we want to test.
	assign				isLineRightPix			= ( pixelX[0] & isLeftPRXInside & isRightPRXInside);
	assign				isLineLeftPix			= (!pixelX[0] & isLeftPLXInside & isRightPLXInside);
	assign				isLineInsideDrawArea	= isValidHorizontal & (isLineRightPix | isLineLeftPix);
	// Is Inside Triangle & Box rendering (Draw Area Inter. BBox)
	assign				isInsideBBoxTriRectL	= isValidHorizontalTriBbox & isLeftPLXminTri & isRightPLXmaxTri;
	assign				isInsideBBoxTriRectR	= isValidHorizontalTriBbox & isLeftPRXminTri & isRightPRXmaxTri;

	// --- For Triangle ---
	// Bounding box triangle.
	// Vertex0/Vertex1 Box
	wire signed [11:0]	minX0X1 = isNegXAxis   ? RegX1 : RegX0;
	wire signed [11:0]	maxX0X1 = isNegXAxis   ? RegX0 : RegX1;
	wire signed [11:0]	minY0Y1 = isNegYAxis   ? RegY1 : RegY0;
	wire signed [11:0]	maxY0Y1 = isNegYAxis   ? RegY0 : RegY1;
	// Vertex0/1/2 Box
    reg signed [11:0] minX01_q, maxX01_q, minY01_q, maxY01_q;
    reg signed [11:0] x2_q, y2_q;
    reg signed [11:0] minXTri, maxXTri, minYTri, maxYTri;
    always @(posedge i_clk) begin
        minX01_q <= minX0X1; maxX01_q <= maxX0X1;
        minY01_q <= minY0Y1; maxY01_q <= maxY0Y1;
        x2_q <= RegX2; y2_q <= RegY2;
        minXTri <= x2_q < minX01_q ? x2_q : minX01_q;
        maxXTri <= x2_q > maxX01_q ? x2_q : maxX01_q;
        minYTri <= y2_q < minY01_q ? y2_q : minY01_q;
        maxYTri <= y2_q > maxY01_q ? y2_q : maxY01_q;
    end

	// Primitive Size (Triangle)
	wire signed [11:0] distXBBox = maxXTri - minXTri;
	wire signed [11:0] distYBBox = maxYTri - minYTri;

	// Primitive Size (Line)
	wire signed [11:0] distXBBoxLine = maxX0X1 - minX0X1;
	wire signed [11:0] distYBBoxLine = maxY0Y1 - minY0Y1;
	
	//
	wire invalidXAxis  = distXBBox >= 12'd1024;
	wire invalidYAxis  = distYBBox >= 12'd512;

	wire invalidXAxisLine  = distXBBoxLine >= 12'd1024;
	wire invalidYAxisLine  = distYBBoxLine >= 12'd512;
	
	// Bounding box vs Draw Area.
	reg earlyTriangleReject;

	// [Setup]
	wire				earlyTriRejectLeft   = maxXTri  < extDAX0;
	wire				earlyTriRejectTop    = maxYTri  < extDAY0;
	wire				earlyTriRejectRight  = minXTri  > extDAX1; // PIXEL IS INCLUSIVE, so reject must test AFTER last pixel in X DRAW AREA.
	wire				earlyTriRejectBottom = minYTri  > extDAY1; // PIXEL IS INCLUSIVE, so reject must test AFTER last pixel in Y DRAW AREA.

	wire				earlyLineRejectLeft  = maxX0X1 < extDAX0;
	wire				earlyLineRejectTop   = maxY0Y1 < extDAY0;
	wire				earlyLineRejectRight = minX0X1 > extDAX1;
	wire				earlyLineRejectBottom= minY0Y1 > extDAY1;
	wire				earlyLineReject      = invalidXAxisLine | invalidYAxisLine | earlyLineRejectLeft | earlyLineRejectTop | earlyLineRejectRight | earlyLineRejectBottom;

	// Thanks to earlyTriangleReject, we know the box are intersecting.
	// We know that Box is properly oriented (Min < Max), we assume that DrawArea X0 < X1 too.
	// [Setup]
    reg signed [11:0] minTriDAX0, maxTriDAX1, minTriDAY0, maxTriDAY1;
    always @(posedge i_clk) begin
        minTriDAX0 <= minXTri < extDAX0 ? extDAX0 : minXTri;
        maxTriDAX1 <= maxXTri >= extDAX1 ? extDAX1 : maxXTri;
        minTriDAY0 <= minYTri < extDAY0 ? extDAY0 : minYTri;
        maxTriDAY1 <= maxYTri >= extDAY1 ? extDAY1 : maxYTri;
        earlyTriangleReject <= invalidXAxis | invalidYAxis | earlyTriRejectLeft |
                               earlyTriRejectRight | earlyTriRejectTop | earlyTriRejectBottom;
    end

	// =================================================================
	// --- For Lines
	// =================================================================
	
	//------------------------------------------------------------------
	// [Setup] Line
	//------------------------------------------------------------------
	wire				isNegXAxis = c[11];
	wire				isNegYAxis = d[11];
	wire        [11:0]  absXAxis   = isNegXAxis ? negc : c;
	wire        [11:0]  absYAxis   = isNegYAxis ? negd : d;
	wire                swapAxis   = absYAxis > absXAxis;
	wire signed [11:0]  aDX2       = swapAxis ? absYAxis : absXAxis;
	wire signed [11:0]  aDY2       = swapAxis ? absXAxis : absYAxis;
	wire        [13:0]  initialD   = { 1'b0 ,aDY2, !swapAxis };

	//------------------------------------------------------------------
	// Runtime Lines
	//------------------------------------------------------------------
    reg lineNegX, lineNegY, lineSwapAxis;
    reg [11:0] lineMajor;
    reg [13:0] lineIncrStraight, lineIncrDiagonal;
    wire [12:0] incrDOff = (~{aDX2, 1'b0}) + 13'd1;
    wire [13:0] setupIncrStraight = {1'b0, aDY2, 1'b0};
    wire [13:0] setupIncrDiagonal = setupIncrStraight + {incrDOff[12], incrDOff};
    always @(posedge i_clk) begin
        if (i_lineStart) begin
            lineNegX <= isNegXAxis;
            lineNegY <= isNegYAxis;
            lineSwapAxis <= swapAxis;
            lineMajor <= aDX2;
            lineIncrStraight <= setupIncrStraight;
            lineIncrDiagonal <= setupIncrDiagonal;
        end
    end
    wire signed [13:0] compD = {2'b0, lineMajor};
    wire changeDir = DLine > compD;
    wire [13:0] incrD = changeDir ? lineIncrDiagonal : lineIncrStraight;
    wire incXOK = (changeDir & lineSwapAxis) | !lineSwapAxis;
    wire incYOK = (changeDir & !lineSwapAxis) | lineSwapAxis;
    wire signed [1:0] stepX = {lineNegX & incXOK, incXOK};
    wire signed [1:0] stepY = {lineNegY & incYOK, incYOK};
	wire signed [11:0]  incrX      = { {10{stepX[1]}}, stepX };
	wire signed [11:0]  incrY      = { {10{stepY[1]}}, stepY };
	wire signed [13:0]  nextD      = DLine + incrD;
	
	reg  signed [13:0]  DLine;
	always @(posedge i_clk)
		if (i_lineStart /* currWorkState == LINE_START */) begin
			DLine <= initialD;
		end else begin
			if (i_loadNext) begin
				DLine <= nextD;
			end
		end

	wire tstRightEqu0 = maxTriDAX1[0] ? w0R[EQUMSB] : w0L[EQUMSB];
	wire tstRightEqu1 = maxTriDAX1[0] ? w1R[EQUMSB] : w1L[EQUMSB];
	wire tstRightEqu2 = maxTriDAX1[0] ? w2R[EQUMSB] : w2L[EQUMSB];

	// ----
	// [Setup] AT Register Loading.
	wire signed [11:0]	a		= i_bIsLineCommand ?    d : preA;
	wire signed [11:0]	b		= i_bIsLineCommand ? negc : preB;
	wire signed [11:0]	negb	= -b;
	wire signed [11:0]	nega	= -a;

	reg  signed [11:0]	ra,rd,rnegb,rnegc;
	
	// Pipeline to do a,d,b,negc...
	wire signed [21:0]	/*P*/ DET1	= a * d;
	wire signed [21:0]	/*P*/ DET2	= b * negc;		// -b*c -> b*negc
	reg  signed [21:0]	/*P*/ rDET1,rDET2,rDET;

	// PIPELINE THAT SIDE OF THE DIVIDER INPUT.
	always @(posedge i_clk) begin
		ra		<= a;
		rd		<= d;
		rnegb	<= negb;
		rnegc	<= negc;
		
		// Warning order
		rDET	<= rDET1 + rDET2;
		
		rDET1	<= DET1;
		rDET2	<= DET2;
	end
	
	reg signed [11:0]	mulFA,mulFB;
	reg  signed [9:0]	v0C,v1C,v2C;

	// ------------------------------------------------------------------
	// 1st Step : Pipeline Compo/Vect from state machine, isolate.
	// ------------------------------------------------------------------
    localparam INTERP_TAG_STAGES = `GPU_DIV_LATENCY + 3;
    reg [4:0] interp_tag [0:INTERP_TAG_STAGES-1];
    reg [INTERP_TAG_STAGES-1:0] interp_valid;
    integer tag_i;
    always @(posedge i_clk) begin
        interp_tag[0] <= i_interpolationCounter;
        for (tag_i=1; tag_i<INTERP_TAG_STAGES; tag_i=tag_i+1)
            interp_tag[tag_i] <= interp_tag[tag_i-1];
        if (i_interpReset)
            interp_valid <= 0;
        else
            interp_valid <= {interp_valid[INTERP_TAG_STAGES-2:0], i_interpIssue};
    end
    wire [2:0] compoID = interp_tag[0][4:2];
    wire vectID = interp_tag[0][1];
    wire part = interp_tag[0][0];


	always @(*)
	begin
		case (compoID)
		default:	begin v0C = { 2'b0, RegR0 }; v1C = { 2'b0, RegR1 }; v2C = { 2'b0, RegR2 }; end
		3'd2:		begin v0C = { 2'b0, RegG0 }; v1C = { 2'b0, RegG1 }; v2C = { 2'b0, RegG2 }; end
		3'd3:		begin v0C = { 2'b0, RegB0 }; v1C = { 2'b0, RegB1 }; v2C = { 2'b0, RegB2 }; end
		3'd4:		begin v0C = { 2'b0, RegU0 }; v1C = { 2'b0, RegU1 }; v2C = { 2'b0, RegU2 }; end
		3'd5:		begin v0C = { 2'b0, RegV0 }; v1C = { 2'b0, RegV1 }; v2C = { 2'b0, RegV2 }; end
		endcase

		if (vectID) begin
			mulFA = rnegc;	mulFB = ra;
		end else begin
			mulFA = rd;   	mulFB = rnegb;
		end
	end
	wire signed [10:0]  negv0c  = -{1'b0,v0C};
	wire signed [10:0]	C20i	= i_bIsLineCommand ? 11'd0 : ({ 1'b0 ,v2C } + negv0c);
	wire signed [10:0]	C10i	=  { 1'b0 ,v1C } + negv0c; // -512..+511

    reg signed [11:0] divFactor;
    reg signed [10:0] divComponent;
    always @(posedge i_clk) begin
        divFactor <= part ? mulFB : mulFA;
        divComponent <= part ? C10i : C20i;
    end
    wire signed [20:0] inputDiv = divFactor * divComponent;

	parameter PREC				= 12;
	wire [PREC+8:0] ZERO_PREC	= 0;
	wire [PREC+8:0] ONE_PREC	= 21'h1      << PREC;
	wire [PREC+8:0] MONE_PREC	= 21'h1FFFFF << PREC;
	wire [PREC+8:0] HALF_PREC	= ONE_PREC >> 1;
	
    // as the multiplier inputs. Preserve the original 32-bit numerator wrap.
    wire signed [31:0] inputDivAShftPre =
        {11'b0, inputDiv} << PREC;
    reg signed [31:0] inputDivAShft;
    reg signed [21:0] inputDivDen;
    always @(posedge i_clk) begin
        inputDivAShft <= inputDivAShftPre;
        inputDivDen <= rDET;
    end

    wire signed [PREC+8:0] outputA;
    dividerWrapper #(.OUTSIZE(PREC+9)) instDivisorA(
        .clock(i_clk),
        .numerator(inputDivAShft),
        .denominator(inputDivDen),
        .outputV(outputA)
    );

    wire [4:0] resultTag = interp_tag[INTERP_TAG_STAGES-1];
    wire resultValid = interp_valid[INTERP_TAG_STAGES-1];
    reg signed [PREC+8:0] RegOutputA;
    reg [3:0] pairTag;
    reg pairValid;
    always @(posedge i_clk) begin
        if (i_interpReset) begin
            pairValid <= 1'b0;
        end else begin
            pairValid <= resultValid && !resultTag[0];
            if (resultValid && !resultTag[0]) begin
                RegOutputA <= outputA;
                pairTag <= resultTag[4:1];
            end
        end
    end
    wire signed [PREC+8:0] perPixelComponentIncrement = RegOutputA + outputA;

	// ---------------------------------------------------------------------------------------------------------------------
	//  [ Interpolator Storage Stage ]
	// ---------------------------------------------------------------------------------------------------------------------

	reg signed [PREC+8:0] RSX,RSY,GSX,GSY,BSX,BSY,USX,USY,VSX,VSY; // 1..10 Write, 0:Do nothing.

    wire [3:0] assignDivResult = resultTag[4:1];
    always @(posedge i_clk) begin
        if (!i_interpReset && !i_bIsRectCommand && resultValid &&
            resultTag[0] && pairValid && pairTag == assignDivResult) begin
			if (assignDivResult == 4'd2) begin RSX <= perPixelComponentIncrement; end
			if (assignDivResult == 4'd3) begin RSY <= perPixelComponentIncrement; end
			if (assignDivResult == 4'd4) begin GSX <= perPixelComponentIncrement; end
			if (assignDivResult == 4'd5) begin GSY <= perPixelComponentIncrement; end
			if (assignDivResult == 4'd6) begin BSX <= perPixelComponentIncrement; end
			if (assignDivResult == 4'd7) begin BSY <= perPixelComponentIncrement; end
			if (assignDivResult == 4'd8) begin USX <= perPixelComponentIncrement; end
			if (assignDivResult == 4'd9) begin USY <= perPixelComponentIncrement; end
			if (assignDivResult == 4'hA) begin VSX <= perPixelComponentIncrement; end
			if (assignDivResult == 4'hB) begin VSY <= perPixelComponentIncrement; end
		end

		// Assign rasterization parameter for RECT mode.
		if (i_assignRectSetup) begin
			RSX <= ZERO_PREC;
			RSY <= ZERO_PREC;
			GSX <= ZERO_PREC;
			GSY <= ZERO_PREC;
			BSX <= ZERO_PREC;
			BSY <= ZERO_PREC;
			USX <= GPU_REG_TextureXFlip ? MONE_PREC : ONE_PREC;
			USY <= ZERO_PREC;
			VSX <= ZERO_PREC;
			VSY <= GPU_REG_TextureYFlip ? MONE_PREC : ONE_PREC;
		end
	end

	// EQUMSB=22
	// D12(e   ,f)-> isTopLeft(D12) -> f    < 0 || (   f == 0) & e    < 0
	// D20(nega,b)-> isTopLeft(D20) -> b    < 0 || (   b == 0) & nega < 0
	// D01(c,negd)-> isTopLeft(D01) -> negd < 0 || (negd == 0) & c    < 0
	wire isTopLeftD12 					=    f[11] | ((   f == 12'd0) &    e[11]);
	wire isTopLeftD01 					= negd[11] | ((negd == 12'd0) &    c[11]);
	wire isTopLeftD20 					=    b[11] | ((   b == 12'd0) & nega[11]);

	wire signed [EQUMSB:0] bias0		= {23{isTopLeftD12}}; // -1 if true, 0 if false.
	wire signed [EQUMSB:0] bias1		= {23{isTopLeftD20}};
	wire signed [EQUMSB:0] bias2		= {23{isTopLeftD01}};
	
	// ---------------------------------------------------------------------------------------------------------------------
	//  [ Interpolator Compute Stage ]
	// ---------------------------------------------------------------------------------------------------------------------

    // Keep the 12-bit coordinate wrap and 23-bit edge arithmetic unchanged.
    reg signed [11:0] ex0_q, ey0_q, ex1_q, ey1_q, ex2_q, ey2_q;
    reg signed [11:0] ee_q, ef_q, ena_q, eb_q, ec_q, end_q, ed_q;
    reg signed [EQUMSB:0] ebias0_q, ebias1_q, ebias2_q;
    always @(posedge i_clk) begin
        ex0_q <= nRegX0; ey0_q <= nRegY0;
        ex1_q <= nRegX1; ey1_q <= nRegY1;
        ex2_q <= nRegX2; ey2_q <= nRegY2;
        ee_q <= e; ef_q <= f; ena_q <= nega; eb_q <= b;
        ec_q <= c; end_q <= negd; ed_q <= d;
        ebias0_q <= bias0; ebias1_q <= bias1; ebias2_q <= bias2;
    end
    wire signed [11:0] edx0 = LPixelX + ex0_q;
    wire signed [11:0] edy0 = pixelY + ey0_q;
    wire signed [11:0] edx1 = LPixelX + ex1_q;
    wire signed [11:0] edy1 = pixelY + ey1_q;
    wire signed [11:0] edx2 = LPixelX + ex2_q;
    wire signed [11:0] edy2 = pixelY + ey2_q;
    reg [1:0] mathPhase = 0;
    wire mathJump = i_loadNext &&
        ((i_selNextX != X_ASIS && i_selNextX != X_TRI_NEXT && i_selNextX != X_LINE_NEXT) ||
         (i_selNextY != Y_ASIS && i_selNextY != Y_TRI_NEXT && i_selNextY != Y_LINE_NEXT));
    wire mathCapture = i_rasterMathActive && !i_interpReset && mathPhase == 0;
    wire mathSeed = i_rasterMathActive && !i_interpReset && mathPhase == 1;
    assign o_rasterMathReady = mathPhase == 2;
    always @(posedge i_clk) begin
        if (i_interpReset || !i_rasterMathActive || mathJump)
            mathPhase <= 0;
        else if (mathPhase != 2)
            mathPhase <= mathPhase + 1'b1;
    end
    wire linePairStep = (stepX == 2'sd1 && pixelX[0]) ||
                        (stepX == -2'sd1 && !pixelX[0]);
    wire mathMove = i_rasterMathActive && o_rasterMathReady && i_loadNext && !mathJump && !i_interpReset;
    wire mathStepX = mathMove && (i_selNextX == X_TRI_NEXT ||
                                (i_selNextX == X_LINE_NEXT && linePairStep));
    wire mathStepY = mathMove && (i_selNextY == Y_TRI_NEXT ||
                                (i_selNextY == Y_LINE_NEXT && stepY != 0));
    wire mathNegX = i_bIsLineCommand ? stepX[1] : i_scanDirectionR2L;
    wire mathNegY = i_bIsLineCommand && stepY[1];
    wire mathTwoY = !i_bIsLineCommand && i_interlaceStep;

    function automatic [EQUMSB:0] edgeRight;
        input [EQUMSB:0] x, y, dx;
        begin
            edgeRight = (x ^ y ^ dx) + (((x & y) | (x & dx) | (y & dx)) << 1);
        end
    endfunction
    function automatic [PREC+8:0] componentRight;
        input [PREC+8:0] x, y, dx;
        begin
            componentRight = (x ^ y ^ dx) + (((x & y) | (x & dx) | (y & dx)) << 1);
        end
    endfunction
    wire signed [EQUMSB+1-1:0] edgeX0;
    gpu_raster_product #(.W(EQUMSB+1), .CW(12), .PAIR(1)) u_edgeX0 (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edx1), .coefficient(ef_q), .seed_offset({(EQUMSB+1){1'b0}}),
        .advance(mathStepX), .negative(mathNegX), .two(1'b1), .value(edgeX0)
    );
    wire signed [EQUMSB+1-1:0] edgeY0;
    gpu_raster_product #(.W(EQUMSB+1), .CW(12), .PAIR(0)) u_edgeY0 (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edy1), .coefficient(ee_q), .seed_offset(ebias0_q),
        .advance(mathStepY), .negative(mathNegY), .two(mathTwoY), .value(edgeY0)
    );
    wire signed [EQUMSB:0] edgeDX0 = ef_q;
    wire signed [EQUMSB:0] w0L = edgeX0 + edgeY0;
    wire signed [EQUMSB:0] w0R = edgeRight(edgeX0, edgeY0, edgeDX0);
    wire signed [EQUMSB+1-1:0] edgeX1;
    gpu_raster_product #(.W(EQUMSB+1), .CW(12), .PAIR(1)) u_edgeX1 (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edx2), .coefficient(eb_q), .seed_offset({(EQUMSB+1){1'b0}}),
        .advance(mathStepX), .negative(mathNegX), .two(1'b1), .value(edgeX1)
    );
    wire signed [EQUMSB+1-1:0] edgeY1;
    gpu_raster_product #(.W(EQUMSB+1), .CW(12), .PAIR(0)) u_edgeY1 (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edy2), .coefficient(ena_q), .seed_offset(ebias1_q),
        .advance(mathStepY), .negative(mathNegY), .two(mathTwoY), .value(edgeY1)
    );
    wire signed [EQUMSB:0] edgeDX1 = eb_q;
    wire signed [EQUMSB:0] w1L = edgeX1 + edgeY1;
    wire signed [EQUMSB:0] w1R = edgeRight(edgeX1, edgeY1, edgeDX1);
    wire signed [EQUMSB+1-1:0] edgeX2;
    gpu_raster_product #(.W(EQUMSB+1), .CW(12), .PAIR(1)) u_edgeX2 (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edx0), .coefficient(end_q), .seed_offset({(EQUMSB+1){1'b0}}),
        .advance(mathStepX), .negative(mathNegX), .two(1'b1), .value(edgeX2)
    );
    wire signed [EQUMSB+1-1:0] edgeY2;
    gpu_raster_product #(.W(EQUMSB+1), .CW(12), .PAIR(0)) u_edgeY2 (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edy0), .coefficient(ec_q), .seed_offset(ebias2_q),
        .advance(mathStepY), .negative(mathNegY), .two(mathTwoY), .value(edgeY2)
    );
    wire signed [EQUMSB:0] edgeDX2 = end_q;
    wire signed [EQUMSB:0] w2L = edgeX2 + edgeY2;
    wire signed [EQUMSB:0] w2R = edgeRight(edgeX2, edgeY2, edgeDX2);

	wire further[3];

	// 	further[0] 	= ((w0L <  0) & (((f   < 0) && (dir >= 0)) || ((f   >=0) && (dir < 0))) & (DET <  0))
	//		   		| ((w0L >= 0) & (((f   >=0) && (dir >= 0)) || ((f   < 0) && (dir < 0))) & (DET >= 0));
	assign further[0]	= ( w0L[EQUMSB] & (( ef_q[11] & (!i_dirReg)) | (!ef_q[11] & i_dirReg)) &   rDET[21] )
						| (!w0L[EQUMSB] & ((!ef_q[11] & (!i_dirReg)) | ( ef_q[11] & i_dirReg)) & (!rDET[21]));
	// further[1]	= ((w1L <  0) & (((b   < 0) && (dir >= 0)) || ((b   >=0) && (dir < 0))) & (DET <  0))
	//		   		| ((w1: >= 0) & (((b   >=0) && (dir >= 0)) || ((b   < 0) && (dir < 0))) & (DET >= 0));
	assign further[1]	= ( w1L[EQUMSB] & (( eb_q[11] & (!i_dirReg)) | (!eb_q[11] & i_dirReg)) &   rDET[21] )
						| (!w1L[EQUMSB] & ((!eb_q[11] & (!i_dirReg)) | ( eb_q[11] & i_dirReg)) & (!rDET[21]));
	// Reverse d conditions. (-d)
	// further[2]	= ((w2L <  0) & (((d   > 0) && (dir >= 0)) || ((d   < 0) && (dir < 0))) & (DET <  0))
	//				| ((w2L >= 0) & (((d   <=0) && (dir >= 0)) || ((d   >=0) && (dir < 0))) & (DET >= 0));
	assign further[2]	= ( w2L[EQUMSB] & ((!ed_q[11] & (!i_dirReg)) | ( ed_q[11] & i_dirReg)) &   rDET[21] )
						| (!w2L[EQUMSB] & (( ed_q[11] & (!i_dirReg)) | (!ed_q[11] & i_dirReg)) & (!rDET[21]));

						
	reg memW0,memW1,memW2;
	always @(posedge i_clk)
		if (i_memorizeLineEqu) begin
			// Backup the edge result for FIST PIXEL INSIDE BBOX.
			memW0 <= minTriDAX0[0] ? w0R[EQUMSB] : w0L[EQUMSB];
			memW1 <= minTriDAX0[0] ? w1R[EQUMSB] : w1L[EQUMSB];
			memW2 <= minTriDAX0[0] ? w2R[EQUMSB] : w2L[EQUMSB];
		end
	/*
		[Original Implementation in Avocado, based on the famous Ryg article about rasterization.]
		if ((w0L | w1L | w2L) > 0) {    but Avocado always garantee CCW oriented polygon.

		First, we can notice that the condition does not seems accurate :
		By 'oring' we allow one or two line equation >= 0 if another is > 0.

		HW implementation of >= 0 is a LOT easier.
		Did not change a simple pixel on basic triangle I tested.

		For opposite orientation, I use the opposite < 0.
	 */
	wire isCCWInsideL 					= !(w0L[EQUMSB] | w1L[EQUMSB] | w2L[EQUMSB]); // Same as : (w0 >= 0) && (w1 >= 0) && (w2 >= 0)
	wire isCWInsideL  					=  (w0L[EQUMSB] & w1L[EQUMSB] & w2L[EQUMSB]); // Same as : (w0 <  0) && (w1  < 0) && (w2  < 0)
	wire isCCWInsideR 					= !(w0R[EQUMSB] | w1R[EQUMSB] | w2R[EQUMSB]);
	wire isCWInsideR  					=  (w0R[EQUMSB] & w1R[EQUMSB] & w2R[EQUMSB]);

	//
	// [Component Interpolation Out]
	//
    wire signed [PREC+8:0] baseR = {1'b0, RegR0, 1'b1, {(PREC-1){1'b0}}};
    wire signed [PREC+9-1:0] compXR;
    gpu_raster_product #(.W(PREC+9), .CW(PREC+9), .PAIR(1)) u_compXR (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edx0), .coefficient(RSX), .seed_offset(ZERO_PREC),
        .advance(mathStepX), .negative(mathNegX), .two(1'b1), .value(compXR)
    );
    wire signed [PREC+9-1:0] compYR;
    gpu_raster_product #(.W(PREC+9), .CW(PREC+9), .PAIR(0)) u_compYR (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edy0), .coefficient(RSY), .seed_offset(baseR),
        .advance(mathStepY), .negative(mathNegY), .two(mathTwoY), .value(compYR)
    );
    wire signed [PREC+8:0] offR = compXR + compYR;
    wire signed [PREC+8:0] offRR = componentRight(compXR, compYR, RSX);
    wire signed [PREC+8:0] baseG = {1'b0, RegG0, 1'b1, {(PREC-1){1'b0}}};
    wire signed [PREC+9-1:0] compXG;
    gpu_raster_product #(.W(PREC+9), .CW(PREC+9), .PAIR(1)) u_compXG (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edx0), .coefficient(GSX), .seed_offset(ZERO_PREC),
        .advance(mathStepX), .negative(mathNegX), .two(1'b1), .value(compXG)
    );
    wire signed [PREC+9-1:0] compYG;
    gpu_raster_product #(.W(PREC+9), .CW(PREC+9), .PAIR(0)) u_compYG (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edy0), .coefficient(GSY), .seed_offset(baseG),
        .advance(mathStepY), .negative(mathNegY), .two(mathTwoY), .value(compYG)
    );
    wire signed [PREC+8:0] offG = compXG + compYG;
    wire signed [PREC+8:0] offGR = componentRight(compXG, compYG, GSX);
    wire signed [PREC+8:0] baseB = {1'b0, RegB0, 1'b1, {(PREC-1){1'b0}}};
    wire signed [PREC+9-1:0] compXB;
    gpu_raster_product #(.W(PREC+9), .CW(PREC+9), .PAIR(1)) u_compXB (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edx0), .coefficient(BSX), .seed_offset(ZERO_PREC),
        .advance(mathStepX), .negative(mathNegX), .two(1'b1), .value(compXB)
    );
    wire signed [PREC+9-1:0] compYB;
    gpu_raster_product #(.W(PREC+9), .CW(PREC+9), .PAIR(0)) u_compYB (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edy0), .coefficient(BSY), .seed_offset(baseB),
        .advance(mathStepY), .negative(mathNegY), .two(mathTwoY), .value(compYB)
    );
    wire signed [PREC+8:0] offB = compXB + compYB;
    wire signed [PREC+8:0] offBR = componentRight(compXB, compYB, BSX);
    wire signed [PREC+8:0] baseU = {1'b0, RegU0, 1'b1, {(PREC-1){1'b0}}};
    wire signed [PREC+9-1:0] compXU;
    gpu_raster_product #(.W(PREC+9), .CW(PREC+9), .PAIR(1)) u_compXU (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edx0), .coefficient(USX), .seed_offset(ZERO_PREC),
        .advance(mathStepX), .negative(mathNegX), .two(1'b1), .value(compXU)
    );
    wire signed [PREC+9-1:0] compYU;
    gpu_raster_product #(.W(PREC+9), .CW(PREC+9), .PAIR(0)) u_compYU (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edy0), .coefficient(USY), .seed_offset(baseU),
        .advance(mathStepY), .negative(mathNegY), .two(mathTwoY), .value(compYU)
    );
    wire signed [PREC+8:0] offU = compXU + compYU;
    wire signed [PREC+8:0] offUR = componentRight(compXU, compYU, USX);
    wire signed [PREC+8:0] baseV = {1'b0, RegV0, 1'b1, {(PREC-1){1'b0}}};
    wire signed [PREC+9-1:0] compXV;
    gpu_raster_product #(.W(PREC+9), .CW(PREC+9), .PAIR(1)) u_compXV (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edx0), .coefficient(VSX), .seed_offset(ZERO_PREC),
        .advance(mathStepX), .negative(mathNegX), .two(1'b1), .value(compXV)
    );
    wire signed [PREC+9-1:0] compYV;
    gpu_raster_product #(.W(PREC+9), .CW(PREC+9), .PAIR(0)) u_compYV (
        .clk(i_clk), .capture_seed(mathCapture), .seed(mathSeed),
        .seed_distance(edy0), .coefficient(VSY), .seed_offset(baseV),
        .advance(mathStepY), .negative(mathNegY), .two(mathTwoY), .value(compYV)
    );
    wire signed [PREC+8:0] offV = compXV + compYV;
    wire signed [PREC+8:0] offVR = componentRight(compXV, compYV, VSX);

	wire signed [PREC+8:0] offPrefUR 	= offU + ((i_scanDirectionR2L ? USX : -USX) * 16);
	wire signed [PREC+8:0] offPrefVR 	= offV + ((i_scanDirectionR2L ? VSX : -VSX) * 16);
	
`ifdef LAXER
	assign o_prefetchU					= offPrefUR[PREC+7:PREC];
	assign o_prefetchV					= offPrefVR[PREC+7:PREC];
`endif
	
	assign o_pixRL 						= offR[PREC+7:PREC];
	assign o_pixGL 						= offG[PREC+7:PREC];
	assign o_pixBL 						= offB[PREC+7:PREC];
	assign o_pixUL 						= offU[PREC+7:PREC];
	assign o_pixVL 						= offV[PREC+7:PREC];

	assign o_pixRR 						= offRR[PREC+7:PREC];
	assign o_pixGR 						= offGR[PREC+7:PREC];
	assign o_pixBR 						= offBR[PREC+7:PREC];
	assign o_pixUR 						= offUR[PREC+7:PREC];
	assign o_pixVR 						= offVR[PREC+7:PREC];

	assign o_isNULLDET					= (/*P*/rDET == 22'd0);
	assign o_isNegXAxis					= isNegXAxis;
	
	assign o_insideTriangle				= (isCCWInsideL | isCWInsideL) | (isCCWInsideR | isCWInsideR);
	assign o_outSideLeft				= (!isLeftPLXminTri ) & (!isLeftPRXminTri );
	assign o_outSideRight				= (!isRightPLXmaxTri) & (!isRightPRXmaxTri);
	assign o_further					= (further[0] | further[1] | further[2]) | o_outSideLeft | o_outSideRight;
	
	assign o_isValidPixelL				= (isCCWInsideL | isCWInsideL) & isInsideBBoxTriRectL;
	assign o_isValidPixelR				= (isCCWInsideR | isCWInsideR) & isInsideBBoxTriRectR;
	assign o_earlyTriangleReject		= earlyTriangleReject;
	assign o_earlyLineReject			= earlyLineReject;
	
	// Check that TRIANGLE EDGE did not SWITCH between the LEFT and RIGHT side of the bounding box.
	assign o_edgeDidNOTSwitchLeftRightBB = (memW0 == tstRightEqu0) && (memW1 == tstRightEqu1) && (memW2 == tstRightEqu2);
	
	assign o_isValidHorizontalTriBbox	= isValidHorizontalTriBbox;
	assign o_isRightPLXmaxTri			= isRightPLXmaxTri;
	assign o_isInsideBBoxTriRectL		= isInsideBBoxTriRectL;
	assign o_isInsideBBoxTriRectR		= isInsideBBoxTriRectR;
	assign o_isBottomInsideBBox			= isBottomInsideBBox;
	
	assign o_isLineInsideDrawArea		= isLineInsideDrawArea;
	assign o_isLineLeftPix				= isLineLeftPix;
	assign o_isLineRightPix				= isLineRightPix;
	assign o_isNegPreB					= preB[11];
	
	assign o_nextLineX					= pixelX + incrX;
	assign o_nextLineY					= pixelY + incrY;	
	
	assign o_minTriDAX0 				= minTriDAX0;
	assign o_maxTriDAX1 				= maxTriDAX1;
	assign o_minTriDAY0 				= minTriDAY0;
	assign o_reachEdgeTriScan			= (((pixelX > maxXTri) & !i_scanDirectionR2L) || ((pixelX < minXTri) & i_scanDirectionR2L));

endmodule

// primitive coefficient. Keep 12-bit wrap EXACT: a +/- step that crosses
module gpu_raster_product #(
    parameter W = 23,
    parameter CW = 12,
    parameter PAIR = 1
)(
    input clk,
    input capture_seed, seed,
    input signed [11:0] seed_distance,
    input signed [CW-1:0] coefficient,
    input signed [W-1:0] seed_offset,
    input advance, negative, two,
    output signed [W-1:0] value
);
    reg signed [11:0] distance_q;
    reg signed [W-1:0] product_q;
    wire signed [W-1:0] c = coefficient;
    wire signed [W-1:0] wrap = c <<< 12;
    reg signed [W-1:0] minus1;
    wire signed [W-1:0] plus2 = c <<< 1;
    wire signed [W-1:0] minus2 = minus1 <<< 1;
    wire signed [W-1:0] p2w = (c <<< 1) - wrap;
    wire signed [W-1:0] n2w = -(c <<< 1) + wrap;
    reg [W-1:12] p2w_hi, n2w_hi;
    always @(posedge clk) if (capture_seed) begin
        minus1 <= -c;
        p2w_hi <= p2w[W-1:12];
        n2w_hi <= n2w[W-1:12];
    end
    wire signed [W-1:0] plus2wrap = {p2w_hi, plus2[11:0]};
    wire signed [W-1:0] minus2wrap = {n2w_hi, minus2[11:0]};
    wire signed [W-1:0] seed_product = distance_q * coefficient;
    wire signed [W-1:0] next_product;
    wire signed [11:0] next_distance;
    generate if (PAIR) begin : pair_step
        wire wrap_pos = !distance_q[11] && (&distance_q[10:1]);
        wire wrap_neg = distance_q[11] && !(|distance_q[10:1]);
        wire signed [W-1:0] pos = product_q + (wrap_pos ? plus2wrap : plus2);
        wire signed [W-1:0] neg = product_q + (wrap_neg ? minus2wrap : minus2);
        assign next_product = negative ? neg : pos;
        assign next_distance = negative ? distance_q - 12'sd2 : distance_q + 12'sd2;
    end else begin : row_step
        wire signed [W-1:0] p1w = c - wrap;
        wire signed [W-1:0] n1w = -c + wrap;
        reg [W-1:12] p1w_hi, n1w_hi;
        always @(posedge clk) if (capture_seed) begin
            p1w_hi <= p1w[W-1:12];
            n1w_hi <= n1w[W-1:12];
        end
        wire signed [W-1:0] plus1wrap = {p1w_hi, c[11:0]};
        wire signed [W-1:0] minus1wrap = {n1w_hi, minus1[11:0]};
        wire wrap_pos = !distance_q[11] && (&distance_q[10:1]) && (two || distance_q[0]);
        wire wrap_neg = distance_q == 12'sh800;
        wire signed [W-1:0] delta = negative ? (wrap_neg ? minus1wrap : minus1) :
            (two ? (wrap_pos ? plus2wrap : plus2) : (wrap_pos ? plus1wrap : c));
        assign next_product = product_q + delta;
        assign next_distance = negative ? distance_q - 12'sd1 :
            (two ? distance_q + 12'sd2 : distance_q + 12'sd1);
    end endgenerate
    always @(posedge clk) begin
        if (capture_seed) distance_q <= seed_distance;
        else if (advance) distance_q <= next_distance;
        if (seed) product_q <= seed_product + seed_offset;
        else if (advance) product_q <= next_product;
    end
    assign value = product_q;
endmodule
