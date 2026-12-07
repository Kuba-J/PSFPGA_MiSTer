/* ----------------------------------------------------------------------------------------------------------------------

PS-FPGA Licenses (DUAL License GPLv2 and commercial license)

This PS-FPGA source code is copyright (C) 2019 Romain PIQUOIS and licensed under the GNU General Public License v2.0, 
 and a commercial licensing option.
If you wish to use the source code from PS-FPGA, email laxer3a [at] hotmail [dot] com for commercial licensing.

See LICENSE file.
---------------------------------------------------------------------------------------------------------------------- */

`include "spu_def.sv"

module spu_ADSRUpdate (
    input i_validSampleStage2,
    input i_reg_SPUEnable,
    input i_curr_KON,
    input signed [15:0] i_curr_AdsrVOL,
    input [15:0] i_curr_AdsrLo,
    input [15:0] i_curr_AdsrHi,
    input [2:0] i_curr_AdsrState,
    input [22:0] i_curr_AdsrCycleCount,
    output o_updateADSRVolReg,
    output o_updateADSRState,
    output o_clearKON,
    output reg [2:0] o_nextAdsrState,
    output reg signed [15:0] o_nextAdsrVol,
    output reg [22:0] o_nextAdsrCycle
);
    reg exponential, decreasing, frozen;
    reg [4:0] shift;
    reg signed [3:0] step;
    always @* begin
        exponential = 1'b0;
        decreasing = 1'b0;
        frozen = 1'b0;
        shift = 5'd0;
        step = 4'sd0;
        case (i_curr_AdsrState)
            ADSR_ATTACK: begin
                exponential = i_curr_AdsrLo[15];
                shift = i_curr_AdsrLo[14:10];
                step = $signed({2'b01,~i_curr_AdsrLo[9:8]});
                frozen = &i_curr_AdsrLo[14:8];
            end
            ADSR_DECAY: begin
                exponential = 1'b1;
                decreasing = 1'b1;
                shift = {1'b0,i_curr_AdsrLo[7:4]};
                step = 4'sh8;
            end
            ADSR_SUSTAIN: begin
                exponential = i_curr_AdsrHi[15];
                decreasing = i_curr_AdsrHi[14];
                shift = i_curr_AdsrHi[12:8];
                step = decreasing ? $signed({2'b10,i_curr_AdsrHi[7:6]}) : $signed({2'b01,~i_curr_AdsrHi[7:6]});
                frozen = &i_curr_AdsrHi[12:6];
            end
            ADSR_RELEASE: begin
                exponential = i_curr_AdsrHi[5];
                decreasing = 1'b1;
                shift = i_curr_AdsrHi[4:0];
                step = 4'sh8;
                frozen = &i_curr_AdsrHi[4:0];
            end
            default: frozen = 1'b1;
        endcase
    end

    wire [15:0] increment;
    wire signed [15:0] adsrStep;
    ADSRCycleCountModule ADSRCycleCountInstance (
        .i_EnvShift(shift), .i_EnvStep(step), .i_adsrLevel(i_curr_AdsrVOL),
        .i_shift2ExpIncr(exponential && !decreasing && (i_curr_AdsrVOL >= 16'sh6000)),
        .i_step2ExpDecr(exponential && decreasing), .i_rateFrozen(frozen),
        .o_CounterIncrement(increment), .o_AdsrStep(adsrStep)
    );
    wire [15:0] acc = {1'b0,i_curr_AdsrCycleCount[14:0]} + increment;
    wire tick = acc[15] && !frozen;
    wire signed [16:0] levelSum = $signed({i_curr_AdsrVOL[15],i_curr_AdsrVOL}) + $signed({adsrStep[15],adsrStep});
    wire signed [15:0] steppedLevel = (decreasing && levelSum < 17'sd0) ? 16'sd0 :
                               (levelSum < -17'sd32768) ? 16'sh8000 :
                               (levelSum > 17'sd32767) ? 16'sh7fff : levelSum[15:0];
    wire signed [15:0] level = tick ? steppedLevel : i_curr_AdsrVOL;
    wire [15:0] sustainRaw = ({12'd0,i_curr_AdsrLo[3:0]} + 16'd1) << 11;
    wire signed [15:0] sustainTarget = sustainRaw[15] ? 16'sh7fff : $signed(sustainRaw);
    wire active = i_curr_AdsrState != ADSR_OFF;

    always @* begin
        o_nextAdsrState = i_curr_AdsrState;
        o_nextAdsrVol = level;
        o_nextAdsrCycle = tick ? 23'd0 : {8'd0,acc[14:0]};
        if (!i_reg_SPUEnable) begin
            o_nextAdsrState = ADSR_OFF;
            o_nextAdsrVol = 16'sd0;
            o_nextAdsrCycle = 23'd0;
        end else if (!active) begin
            o_nextAdsrVol = i_curr_AdsrVOL;
            o_nextAdsrCycle = 23'd0;
        end else begin
            // Use the newly computed level, not the level from the previous tick.
            case (i_curr_AdsrState)
                ADSR_ATTACK: if (level == 16'sh7fff) o_nextAdsrState = ADSR_DECAY;
                ADSR_DECAY: if (level < sustainTarget) o_nextAdsrState = ADSR_SUSTAIN;
                ADSR_RELEASE: if (level == 16'sd0) o_nextAdsrState = ADSR_OFF;
                default: ;
            endcase
            if (o_nextAdsrState != i_curr_AdsrState)
                o_nextAdsrCycle = 23'd0;
        end
    end
    assign o_updateADSRVolReg = i_validSampleStage2 && ((active && tick) || (!i_reg_SPUEnable && i_curr_AdsrVOL != 16'sd0));
    assign o_updateADSRState = i_validSampleStage2 && (o_nextAdsrState != i_curr_AdsrState);
    assign o_clearKON = i_validSampleStage2 && i_curr_KON;
endmodule
