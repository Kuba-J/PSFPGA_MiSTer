// Verilog rewrite of PSX_MiSTer rtl/cd_xa.vhd (Robert Peip, GPLv2).

module cd_xa (
   input  logic               clk1x,
   input  logic               reset,

   input  logic               spu_tick,

   input  logic               CDDA_write,
   input  logic        [31:0] CDDA_data,

   input  logic         [9:0] XA_addr,
   input  logic        [31:0] XA_data,
   input  logic               XA_write,
   input  logic               XA_start,
   input  logic               XA_reset,

   output logic               XA_eof        = 1'b0,

   output logic signed [15:0] cdaudio_left  = '0,
   output logic signed [15:0] cdaudio_right = '0
);

   // ram IN
   logic         [9:0] RamIn_addrA;
   logic        [11:0] RamIn_addrB;
   logic         [7:0] RamIn_dataB;

   // adpcm decoding
   localparam logic [3:0] ADPCM_IDLE            = 4'd0;
   localparam logic [3:0] ADPCM_EVALEOF         = 4'd1;
   localparam logic [3:0] ADPCM_EVALHEADER      = 4'd2;
   localparam logic [3:0] ADPCM_NEXTCHUNK       = 4'd3;
   localparam logic [3:0] ADPCM_NEXTBLOCK       = 4'd4;
   localparam logic [3:0] ADPCM_READBLOCKHEADER = 4'd5;
   localparam logic [3:0] ADPCM_EVALBLOCKHEADER = 4'd6;
   localparam logic [3:0] ADPCM_STARTSAMPLE     = 4'd7;
   localparam logic [3:0] ADPCM_READSAMPLE      = 4'd8;
   localparam logic [3:0] ADPCM_GETNIBBLE       = 4'd9;
   localparam logic [3:0] ADPCM_CALCRESULT      = 4'd10;
   localparam logic [3:0] ADPCM_CLAMP           = 4'd11;

   logic         [3:0] AdpcmState = ADPCM_IDLE;

   logic         [1:0] bitsPerSample;
   logic         [1:0] stereo;
   logic               sampleRate;

   logic         [4:0] chunkCounter;   // 0..18
   logic        [11:0] chunkPtr;       // 0..4095

   logic         [3:0] blockCounter;   // 0..8
   logic         [3:0] blockCount;     // 4..8

   logic         [3:0] adpcm_shift;    // 0..12
   logic signed  [7:0] filterPos;
   logic signed  [7:0] filterNeg;

   logic         [4:0] sampleCounter;  // 0..28
   logic signed [15:0] sampleNew;
   logic signed [31:0] oldSum;
   logic signed [23:0] sample;
   logic signed [15:0] clamped;

   logic signed [23:0] AdpcmLast0_L;
   logic signed [23:0] AdpcmLast0_R;
   logic signed [23:0] AdpcmLast1_L;
   logic signed [23:0] AdpcmLast1_R;

   logic signed [23:0] adpcm_mul1;
   logic signed  [7:0] adpcm_mul2;
   logic signed [31:0] adpcm_mulres;

   // fifo ADPCM
   logic               adpcm_writeLeft    = 1'b0;
   logic               adpcm_writeRight   = 1'b0;

   logic               FifoADPCM_L_reset  = 1'b0;
   logic               FifoADPCM_R_reset  = 1'b0;
   logic        [15:0] FifoADPCM_L_Dout;
   logic        [15:0] FifoADPCM_R_Dout;
   logic               FifoADPCM_Rd       = 1'b0;
   logic               FifoADPCM_Empty;
   logic               FifoADPCM_NearFull;

   // resample
   localparam logic [3:0] RESAMPLE_IDLE       = 4'd0;
   localparam logic [3:0] RESAMPLE_CLEAR      = 4'd1;
   localparam logic [3:0] RESAMPLE_WAITFIFO   = 4'd2;
   localparam logic [3:0] RESAMPLE_READFIFO   = 4'd3;
   localparam logic [3:0] RESAMPLE_WRITERING  = 4'd4;
   localparam logic [3:0] RESAMPLE_NEXTSAMPLE = 4'd5;
   localparam logic [3:0] RESAMPLE_READRING   = 4'd6;
   localparam logic [3:0] RESAMPLE_MUL        = 4'd7;
   localparam logic [3:0] RESAMPLE_SUM        = 4'd8;
   localparam logic [3:0] RESAMPLE_CLAMP      = 4'd9;

   logic         [3:0] ResampleState = RESAMPLE_IDLE;

   logic signed [15:0] XaRingBufferL [0:31];
   logic signed [15:0] XaRingBufferR [0:31];

   logic         [4:0] XaRing_pointer;
   logic         [4:0] XaRing_readpointer;
   logic         [2:0] XaSixStep;          // 0..6

   logic               resampleDup;
   logic signed [15:0] ringInL;
   logic signed [15:0] ringInR;

   logic               resampleDir;
   logic         [2:0] resampleSamples   = '0;
   logic         [4:0] resampleSampleCnt = '0;

   logic signed [15:0] ringOut;
   logic         [7:0] zigZagAddr;
   logic signed [15:0] zigZagOut;
   logic signed [16:0] resampleMul;
   logic signed [21:0] resampleSum;

   // fifoOut
   logic               FifoOut_reset    = 1'b0;
   logic        [31:0] FifoOut_Din      = '0;
   logic               FifoOut_Wr       = 1'b0;
   logic               FifoOut_NearFull;
   logic        [31:0] FifoOut_Dout;
   logic               FifoOut_Rd       = 1'b0;
   logic               FifoOut_Empty;

   assign RamIn_addrA = XA_addr;

   dpram_dif #(
      .addr_width_a (10),
      .data_width_a (32),
      .addr_width_b (12),
      .data_width_b (8)
   ) iRAmIN (
      .clock_a   (clk1x),
      .address_a (RamIn_addrA),
      .data_a    (XA_data),
      .clken_a   (1'b1),
      .wren_a    (XA_write),
      .q_a       (),
      .cs_a      (1'b1),

      .clock_b   (clk1x),
      .address_b (RamIn_addrB),
      .data_b    (8'h00),
      .clken_b   (1'b1),
      .wren_b    (1'b0),
      .q_b       (RamIn_dataB),
      .cs_b      (1'b1)
   );

   // adpcm decoding
   logic signed [31:0] calc_sum;
   logic signed [31:0] calc_div;
   assign calc_sum = oldSum + adpcm_mulres + 32'sd32;
   assign calc_div = calc_sum / 32'sd64;

   always_ff @(posedge clk1x) begin

      XA_eof            <= 1'b0;

      FifoADPCM_L_reset <= 1'b0;
      FifoADPCM_R_reset <= 1'b0;

      adpcm_writeLeft   <= 1'b0;
      adpcm_writeRight  <= 1'b0;

      adpcm_mulres <= adpcm_mul1 * adpcm_mul2;

      if (reset) begin

         AdpcmState <= ADPCM_IDLE;

      end else begin

         case (AdpcmState)

            ADPCM_IDLE: begin
               chunkCounter <= 5'd0;
               chunkPtr     <= 12'd24;
               RamIn_addrB  <= 12'd18;
               if (XA_start && !FifoADPCM_NearFull) begin // skip sector if Fifo still has data -> e.g. used in Rugrats - Search for Reptar
                  AdpcmState  <= ADPCM_EVALEOF;
                  RamIn_addrB <= 12'd19;
               end
            end

            ADPCM_EVALEOF: begin
               AdpcmState <= ADPCM_EVALHEADER;
               if (RamIn_dataB[7])
                  XA_eof <= 1'b1;
            end

            ADPCM_EVALHEADER: begin
               AdpcmState    <= ADPCM_NEXTCHUNK;
               bitsPerSample <= RamIn_dataB[5:4];
               stereo        <= RamIn_dataB[1:0];
               sampleRate    <= RamIn_dataB[2];
            end

            ADPCM_NEXTCHUNK: begin
               if (chunkCounter == 5'd18) begin
                  AdpcmState <= ADPCM_IDLE;
               end else begin
                  if (bitsPerSample == 2'b01) blockCount <= 4'd4; else blockCount <= 4'd8;
                  blockCounter <= 4'd0;
                  AdpcmState   <= ADPCM_NEXTBLOCK;
               end
            end

            ADPCM_NEXTBLOCK: begin
               if (blockCounter == blockCount) begin
                  chunkCounter <= chunkCounter + 5'd1;
                  AdpcmState   <= ADPCM_NEXTCHUNK;
                  chunkPtr     <= chunkPtr + 12'd128;
               end else begin
                  RamIn_addrB <= chunkPtr + 12'd4 + 12'(blockCounter);
                  AdpcmState  <= ADPCM_READBLOCKHEADER;
               end
            end

            ADPCM_READBLOCKHEADER: begin
               AdpcmState <= ADPCM_EVALBLOCKHEADER;
            end

            ADPCM_EVALBLOCKHEADER: begin
               AdpcmState    <= ADPCM_STARTSAMPLE;
               sampleCounter <= 5'd0;
               if (RamIn_dataB[3:0] < 4'd13)
                  adpcm_shift <= RamIn_dataB[3:0];
               else
                  adpcm_shift <= 4'd9;
               case (RamIn_dataB[5:4])
                  2'b00: begin filterPos <= 8'sd0;   filterNeg <= 8'sd0;   end
                  2'b01: begin filterPos <= 8'sd60;  filterNeg <= 8'sd0;   end
                  2'b10: begin filterPos <= 8'sd115; filterNeg <= -8'sd52; end
                  2'b11: begin filterPos <= 8'sd98;  filterNeg <= -8'sd55; end
               endcase
            end

            ADPCM_STARTSAMPLE: begin
               AdpcmState <= ADPCM_READSAMPLE;
               if (bitsPerSample == 2'b01)
                  RamIn_addrB <= chunkPtr + 12'd16 + 12'(blockCounter) + 12'({sampleCounter, 2'b00});
               else
                  RamIn_addrB <= chunkPtr + 12'd16 + 12'(blockCounter[3:1]) + 12'({sampleCounter, 2'b00});

               if (blockCounter[0] && stereo == 2'b01)
                  adpcm_mul1 <= AdpcmLast0_R;
               else
                  adpcm_mul1 <= AdpcmLast0_L;
               adpcm_mul2 <= filterPos;
            end

            ADPCM_READSAMPLE: begin
               AdpcmState <= ADPCM_GETNIBBLE;

               if (blockCounter[0] && stereo == 2'b01)
                  adpcm_mul1 <= AdpcmLast1_R;
               else
                  adpcm_mul1 <= AdpcmLast1_L;
               adpcm_mul2 <= filterNeg;
            end

            ADPCM_GETNIBBLE: begin
               AdpcmState <= ADPCM_CALCRESULT;
               if (bitsPerSample == 2'b01) begin
                  sampleNew <= $signed({RamIn_dataB, 8'h00}) >>> adpcm_shift;
               end else begin
                  if (blockCounter[0])
                     sampleNew <= $signed({RamIn_dataB[7:4], 12'h000}) >>> adpcm_shift;
                  else
                     sampleNew <= $signed({RamIn_dataB[3:0], 12'h000}) >>> adpcm_shift;
               end

               oldSum <= adpcm_mulres;
            end

            ADPCM_CALCRESULT: begin
               AdpcmState <= ADPCM_CLAMP;
               sample     <= $signed({calc_div[31], calc_div[22:0]}) + 24'(sampleNew);
            end

            ADPCM_CLAMP: begin
               if (sampleCounter == 5'd27) begin
                  AdpcmState   <= ADPCM_NEXTBLOCK;
                  blockCounter <= blockCounter + 4'd1;
               end else begin
                  sampleCounter <= sampleCounter + 5'd1;
                  AdpcmState    <= ADPCM_STARTSAMPLE;
               end

               if (sample < -24'sd32768)     clamped <= 16'h8000;
               else if (sample > 24'sd32767) clamped <= 16'h7FFF;
               else                          clamped <= sample[15:0];

               if (stereo == 2'b01) begin
                  if (blockCounter[0])
                     adpcm_writeRight <= 1'b1;
                  else
                     adpcm_writeLeft  <= 1'b1;
               end else begin
                  adpcm_writeLeft  <= 1'b1;
                  adpcm_writeRight <= 1'b1;
               end

               if (blockCounter[0] && stereo == 2'b01) begin
                  AdpcmLast0_R <= sample;
                  AdpcmLast1_R <= AdpcmLast0_R;
               end else begin
                  AdpcmLast0_L <= sample;
                  AdpcmLast1_L <= AdpcmLast0_L;
               end
            end

            default: ;

         endcase

      end

      if (XA_reset) begin
         XA_eof            <= 1'b1;

         FifoADPCM_L_reset <= 1'b1;
         FifoADPCM_R_reset <= 1'b1;

         AdpcmLast0_L      <= '0;
         AdpcmLast1_L      <= '0;
         AdpcmLast0_R      <= '0;
         AdpcmLast1_R      <= '0;
      end

   end

   SyncFifo #(
      .SIZE             (4096),
      .DATAWIDTH        (16),
      .NEARFULLDISTANCE (16)
   ) ififoADPCM_L (
      .clk      (clk1x),
      .reset    (FifoADPCM_L_reset),

      .Din      (clamped),
      .Wr       (adpcm_writeLeft),
      .Full     (),
      .NearFull (),

      .Dout     (FifoADPCM_L_Dout),
      .Rd       (FifoADPCM_Rd),
      .Empty    ()
   );

   SyncFifo #(
      .SIZE             (4096),
      .DATAWIDTH        (16),
      .NEARFULLDISTANCE (16)
   ) ififoADPCM_R (
      .clk      (clk1x),
      .reset    (FifoADPCM_R_reset),

      .Din      (clamped),
      .Wr       (adpcm_writeRight),
      .Full     (),
      .NearFull (FifoADPCM_NearFull),

      .Dout     (FifoADPCM_R_Dout),
      .Rd       (FifoADPCM_Rd),
      .Empty    (FifoADPCM_Empty)
   );

   assign zigZagAddr = {resampleSamples, resampleSampleCnt};

   cd_xa_zigzag icd_xa_zigzag (
      .clk1x (clk1x),
      .addr  (zigZagAddr),
      .data  (zigZagOut)
   );

   // resample
   logic signed [15:0] clamp;
   logic signed [31:0] ringMulFull;
   logic signed [31:0] ringMulDiv;
   assign ringMulFull = ringOut * zigZagOut;
   assign ringMulDiv  = ringMulFull / 32'sd32768;

   always_comb begin
      if (resampleSum < -22'sd32768)     clamp = 16'h8000;
      else if (resampleSum > 22'sd32767) clamp = 16'h7FFF;
      else                               clamp = resampleSum[15:0];
   end

   always_ff @(posedge clk1x) begin

      FifoADPCM_Rd  <= 1'b0;

      FifoOut_reset <= 1'b0;
      FifoOut_Wr    <= 1'b0;

      if (reset || XA_reset) begin

         FifoOut_reset  <= 1'b1;
         ResampleState  <= RESAMPLE_CLEAR;
         resampleDup    <= 1'b0;
         XaRing_pointer <= '0;

      end else begin

         if (CDDA_write) begin
            FifoOut_Wr  <= 1'b1;
            FifoOut_Din <= CDDA_data;
         end

         case (ResampleState)

            RESAMPLE_IDLE: begin
               if (XaSixStep == 3'd6) begin
                  ResampleState   <= RESAMPLE_NEXTSAMPLE;
                  resampleSamples <= '0;
                  XaSixStep       <= 3'd0;
                  resampleDir     <= 1'b0;
               end else if (!FifoOut_NearFull && resampleDup) begin
                  ResampleState <= RESAMPLE_WRITERING;
                  resampleDup   <= 1'b0;
               end else if (!FifoOut_NearFull && !FifoADPCM_Empty) begin
                  ResampleState <= RESAMPLE_WAITFIFO;
                  FifoADPCM_Rd  <= 1'b1;
               end
            end

            RESAMPLE_CLEAR: begin
               XaRing_pointer <= XaRing_pointer + 5'd1;
               if (XaRing_pointer == 5'd31)
                  ResampleState <= RESAMPLE_IDLE;

               XaRingBufferL[XaRing_pointer] <= '0;
               XaRingBufferR[XaRing_pointer] <= '0;
               XaSixStep <= 3'd0;
            end

            RESAMPLE_WAITFIFO: begin
               ResampleState <= RESAMPLE_READFIFO;
            end

            RESAMPLE_READFIFO: begin
               ringInL       <= FifoADPCM_L_Dout;
               ringInR       <= FifoADPCM_R_Dout;
               ResampleState <= RESAMPLE_WRITERING;

               if (sampleRate)
                  resampleDup <= 1'b1;
            end

            RESAMPLE_WRITERING: begin
               ResampleState  <= RESAMPLE_IDLE;
               XaSixStep      <= XaSixStep + 3'd1;
               XaRing_pointer <= XaRing_pointer + 5'd1;
               XaRingBufferL[XaRing_pointer] <= ringInL;
               XaRingBufferR[XaRing_pointer] <= ringInR;
            end

            RESAMPLE_NEXTSAMPLE: begin
               if (resampleSamples == 3'd7) begin
                  ResampleState <= RESAMPLE_IDLE;
               end else begin
                  ResampleState      <= RESAMPLE_READRING;
                  resampleSampleCnt  <= '0;
                  resampleSum        <= '0;
                  XaRing_readpointer <= XaRing_pointer;
               end
            end

            RESAMPLE_READRING: begin
               ResampleState <= RESAMPLE_MUL;
               if (!resampleDir)
                  ringOut <= XaRingBufferL[XaRing_readpointer];
               else
                  ringOut <= XaRingBufferR[XaRing_readpointer];
               XaRing_readpointer <= XaRing_readpointer - 5'd1;
            end

            RESAMPLE_MUL: begin
               ResampleState <= RESAMPLE_SUM;
            end

            RESAMPLE_SUM: begin
               resampleSum <= resampleSum + 22'(resampleMul);

               if (resampleSampleCnt == 5'd28) begin
                  ResampleState <= RESAMPLE_CLAMP;
               end else begin
                  ResampleState     <= RESAMPLE_READRING;
                  resampleSampleCnt <= resampleSampleCnt + 5'd1;
               end
            end

            RESAMPLE_CLAMP: begin
               if (!resampleDir) begin
                  FifoOut_Din[15:0]  <= clamp;
                  resampleDir        <= 1'b1;
                  ResampleState      <= RESAMPLE_READRING;
                  resampleSampleCnt  <= '0;
                  resampleSum        <= '0;
                  XaRing_readpointer <= XaRing_pointer;
               end else begin
                  FifoOut_Wr         <= 1'b1;
                  FifoOut_Din[31:16] <= clamp;
                  resampleDir        <= 1'b0;
                  ResampleState      <= RESAMPLE_NEXTSAMPLE;
                  resampleSamples    <= resampleSamples + 3'd1;
               end
            end

            default: ;

         endcase

      end

      resampleMul <= $signed({ringMulDiv[31], ringMulDiv[15:0]});

   end

   SyncFifoFallThrough #(
      .SIZE              (1024),
      .DATAWIDTH         (32),
      .NEARFULLDISTANCE  (16),
      .NEAREMPTYDISTANCE (0)
   ) ififoOut (
      .clk       (clk1x),
      .reset     (FifoOut_reset),

      .Din       (FifoOut_Din),
      .Wr        (FifoOut_Wr),
      .Full      (),
      .NearFull  (FifoOut_NearFull),

      .Dout      (FifoOut_Dout),
      .Rd        (FifoOut_Rd),
      .Empty     (FifoOut_Empty),
      .NearEmpty ()
   );

   // output
   always_ff @(posedge clk1x) begin

      FifoOut_Rd <= 1'b0;

      if (reset || XA_reset) begin
         cdaudio_left  <= '0;
         cdaudio_right <= '0;
      end else begin
         if (spu_tick) begin
            if (!FifoOut_Empty) begin
               FifoOut_Rd    <= 1'b1;
               cdaudio_left  <= FifoOut_Dout[15:0];
               cdaudio_right <= FifoOut_Dout[31:16];
            end
         end
      end

   end

endmodule
