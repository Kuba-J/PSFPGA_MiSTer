// Verilog rewrite of PSX_MiSTer rtl/gpu_videoout_async.vhd (Robert Peip, GPLv2).

module gpu_videoout_async
(
   input  logic              clk1x,
   input  logic              clk2x,
   input  logic              clkvid,
   input  logic              ce_1x,
   input  logic              reset_1x,
   input  logic              softReset_1x,
   input  logic              savestate_pause_1x,
   input  logic              system_paused_1x,

   output logic              allowunpause1x,

   input  pGPU::tvideoout_settings videoout_settings_1x,
   output pGPU::tvideoout_reports  videoout_reports_1x,

   output pGPU::tvideoout_request  videoout_request_2x  = '0,
   output pGPU::tvideoout_request  videoout_request_vid,

   output logic       [10:0] videoout_readAddr    = '0,
   input  logic       [15:0] videoout_pixelRead,
   input  logic       [15:0] videoout_pixelRead2,

   output pGPU::tvideoout_out      videoout_out,

   input  pGPU::tvideoout_ss       videoout_ss_in,
   output pGPU::tvideoout_ss       videoout_ss_out
);

   // clk1x -> clkvid
   pGPU::tvideoout_settings videoout_settings_s2;
   pGPU::tvideoout_settings videoout_settings_s1;
   pGPU::tvideoout_settings videoout_settings;

   logic ce_s2;
   logic ce_s1;
   logic ce;
   logic ce_1;

   logic reset_s2;
   logic reset_s1;
   logic reset;

   logic softReset_s2;
   logic softReset_s1;
   logic softReset;

   logic savestate_pause_s2;
   logic savestate_pause_s1;
   logic savestate_pause;

   logic system_paused_s2;
   logic system_paused_s1;
   logic system_paused;

   // clkvid -> clk1x
   pGPU::tvideoout_reports videoout_reports_s2;
   pGPU::tvideoout_reports videoout_reports_s1;
   pGPU::tvideoout_reports videoout_reports;

   logic allowunpause;
   logic allowunpause_s1;
   logic allowunpause_s2;

   // clkvid -> clk2x
   pGPU::tvideoout_request videoout_request_s2 = '0;
   pGPU::tvideoout_request videoout_request_s1 = '0;
   pGPU::tvideoout_request videoout_request;

   // fields of videoout_reports / videoout_request / videoout_out written by the clkvid processes
   logic        rep_irq_VBLANK;
   logic        rep_hblank_tmr;
   logic        rep_GPUSTAT_InterlaceField;
   logic        rep_GPUSTAT_DrawingOddline;
   logic        rep_inVsync;
   logic        rep_interlacedDisplayField;
   logic        rep_activeLineLSB;

   logic        req_fetch      = 1'b0;
   logic  [8:0] req_lineInNext = '0;
   logic  [8:0] req_lineDisp   = '0;

   logic        out_hsync;
   logic        out_vsync;
   logic        out_hblank;
   logic [10:0] out_DisplayWidth;
   logic  [9:0] out_DisplayHeight;
   logic        out_ce;
   logic  [7:0] out_r;
   logic  [7:0] out_g;
   logic  [7:0] out_b;
   logic  [2:0] out_hResMode;

   // timing
   logic  [9:0] lineMax                      = 10'd512;  // 0..512
   logic  [8:0] lineIn                       = '0;
   logic [11:0] nextHCount;                              // 0..4095

   logic  [8:0] vpos;                                    // 0..511
   logic  [8:0] vdisp;                                   // 0..511

   logic [11:0] nextHCount_pause;
   logic  [8:0] vpos_pause;
   logic        field_pause                  = 1'b0;
   logic        activeLSBpause               = 1'b0;
   logic  [8:0] vdisp_pause;
   logic        inVsync_pause                = 1'b0;
   logic        GPUSTAT_InterlaceField_pause = 1'b0;
   logic        GPUSTAT_DrawingOddline_pause = 1'b0;
   logic  [1:0] unpauseCnt                   = 2'd0;     // 0..3

   logic [11:0] htotal;                                  // 3405..3413
   logic        ntsc_half_phase              = 1'b0;
   logic  [3:0] dot_phase                    = 4'd0;     // 0..10
   logic        dot_toggle                   = 1'b0;
   (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *) logic dot_meta  = 1'b0;
   (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *) logic dot_sync  = 1'b0;
   (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *) logic dot_sync2 = 1'b0;
   logic        dot_last                     = 1'b0;
   logic  [8:0] vtotal;                                  // 262..314
   logic  [8:0] vDisplayStart;                           // 0..314
   logic  [8:0] vDisplayEnd;                             // 0..314
   logic  [8:0] vDisplayCnt                  = 9'd0;     // 0..314
   logic  [8:0] vDisplayMax                  = 9'd239;   // 0..314
   logic        displayStarted               = 1'b0;
   logic        preStart                     = 1'b0;
   logic        holdStart                    = 1'b0;

   logic        InterlaceFieldN              = 1'b0;
   logic        mode480i_1                   = 1'b0;

   logic        vblankFixed                  = 1'b0;

   logic        noDraw                       = 1'b0;
   logic        newLineTrigger               = 1'b0;
   logic  [8:0] nextLineCalcSaved            = '0;

   // output
   localparam logic [2:0] WAITNEWLINE        = 3'd0;
   localparam logic [2:0] WAITHBLANKEND      = 3'd1;
   localparam logic [2:0] WAITHBLANKENDVSYNC = 3'd2;
   localparam logic [2:0] WAITINVSYNC        = 3'd3;
   localparam logic [2:0] DRAW               = 3'd4;

   logic  [2:0] state = WAITNEWLINE;

   logic  [7:0] pixelData_R   = '0;
   logic  [7:0] pixelData_G   = '0;
   logic  [7:0] pixelData_B   = '0;

   logic  [3:0] clkDiv        = 4'd4;    // 4..10
   logic  [3:0] clkCnt        = 4'd0;    // 0..10
   logic  [9:0] xmax          = 10'd256; // 0..1023
   logic  [9:0] xpos          = 10'd256; // 0..1023
   logic  [9:0] xCount        = 10'd256; // 0..1023
   logic  [9:0] readAddrCount = '0;
   logic        rotate180     = 1'b0;

   logic [11:0] hsync_start;             // 0..4095
   logic [11:0] hsync_end;               // 0..4095

   logic [11:0] hCropCount    = '0;
   logic  [1:0] hCropPixels   = '0;

   localparam logic [2:0] IDLE      = 3'd0;
   localparam logic [2:0] READ16    = 3'd1;
   localparam logic [2:0] READ24_0  = 3'd2;
   localparam logic [2:0] READ24_8  = 3'd3;
   localparam logic [2:0] READ24_16 = 3'd4;
   localparam logic [2:0] READ24_24 = 3'd5;

   logic  [2:0] readstate   = IDLE;
   logic  [2:0] readstate24 = READ24_0;

   logic        fetchNext   = 1'b0;

   // clk1x -> clkvid
   always_ff @(posedge clkvid) begin

      videoout_settings_s2 <= videoout_settings_1x;
      videoout_settings_s1 <= videoout_settings_s2;
      videoout_settings    <= videoout_settings_s1;

      ce_s2                <= ce_1x;
      ce_s1                <= ce_s2;
      ce                   <= ce_s1;

      reset_s2             <= reset_1x;
      reset_s1             <= reset_s2;
      reset                <= reset_s1;

      softReset_s2         <= softReset_1x;
      softReset_s1         <= softReset_s2;
      softReset            <= softReset_s1;

      savestate_pause_s2   <= savestate_pause_1x;
      savestate_pause_s1   <= savestate_pause_s2;
      savestate_pause      <= savestate_pause_s1;

      system_paused_s2     <= system_paused_1x;
      system_paused_s1     <= system_paused_s2;
      system_paused        <= system_paused_s1;

   end

   // Keep the toggle across GPU resets: clearing it would create a false event.
   always_ff @(posedge clkvid) begin
      if (reset || softReset) begin
         dot_phase <= 4'd0;
      end else begin
         if (dot_phase >= clkDiv - 4'd1) begin
            dot_phase  <= 4'd0;
            dot_toggle <= ~dot_toggle;
         end else begin
            dot_phase  <= dot_phase + 4'd1;
         end
         if (nextHCount <= 12'd1) begin
            if (htotal == 12'd3405 && clkDiv == 4'd8) dot_phase <= 4'd3;
            else                                      dot_phase <= 4'd0;
         end
      end
   end

   // clkvid -> clk1x
   always_ff @(posedge clk1x) begin

      videoout_reports_s1 <= videoout_reports;
      videoout_reports_s2 <= videoout_reports_s1;
      dot_meta            <= dot_toggle;
      dot_sync            <= dot_meta;
      dot_sync2           <= dot_sync;
      dot_last            <= dot_sync2;

      videoout_reports_1x          <= videoout_reports_s2;
      videoout_reports_1x.dotclock <= (dot_sync2 ^ dot_last) & ~reset_1x;

      allowunpause_s1     <= allowunpause;
      allowunpause_s2     <= allowunpause_s1;
      allowunpause1x      <= allowunpause_s2;

   end

   // clkvid -> clk2x
   assign videoout_request_vid = videoout_request;

   always_ff @(posedge clk2x) begin

      videoout_request_s1 <= videoout_request;
      videoout_request_s2 <= videoout_request_s1;
      videoout_request_2x <= videoout_request_s2;

   end

   // video timing

   // savestates must save values when going into pause!
   always_comb begin
      videoout_ss_out.interlacedDisplayField = field_pause;
      videoout_ss_out.nextHCount             = nextHCount_pause;
      videoout_ss_out.vpos                   = vpos_pause;
      videoout_ss_out.vdisp                  = vdisp_pause;
      videoout_ss_out.inVsync                = inVsync_pause;
      videoout_ss_out.activeLineLSB          = activeLSBpause;
      videoout_ss_out.GPUSTAT_InterlaceField = GPUSTAT_InterlaceField_pause;
      videoout_ss_out.GPUSTAT_DrawingOddline = GPUSTAT_DrawingOddline_pause;
   end

   always_comb begin
      videoout_request.fetch      = req_fetch;
      videoout_request.fetchsize  = xmax;
      videoout_request.lineInNext = req_lineInNext;
      videoout_request.xpos       = xpos;
      videoout_request.lineDisp   = req_lineDisp;
   end

   always_comb begin
      videoout_reports.vsync                  = out_vsync;
      videoout_reports.irq_VBLANK             = rep_irq_VBLANK;
      videoout_reports.hblank_tmr             = rep_hblank_tmr;
      videoout_reports.GPUSTAT_InterlaceField = rep_GPUSTAT_InterlaceField;
      videoout_reports.GPUSTAT_DrawingOddline = rep_GPUSTAT_DrawingOddline;
      videoout_reports.inVsync                = rep_inVsync;
      videoout_reports.interlacedDisplayField = rep_interlacedDisplayField;
      videoout_reports.activeLineLSB          = rep_activeLineLSB;
      videoout_reports.dotclock               = 1'b0;
   end

   always_comb begin
      videoout_out.hsync             = out_hsync;
      videoout_out.vsync             = out_vsync;
      videoout_out.hblank            = out_hblank;
      videoout_out.DisplayWidth      = out_DisplayWidth;
      videoout_out.DisplayHeight     = out_DisplayHeight;
      videoout_out.ce                = out_ce;
      videoout_out.r                 = out_r;
      videoout_out.g                 = out_g;
      videoout_out.b                 = out_b;
      videoout_out.hResMode          = out_hResMode;

      videoout_out.isPal             = videoout_settings.GPUSTAT_PalVideoMode;

      videoout_out.DisplayWidthReal  = 11'(xmax);
      videoout_out.DisplayHeightReal = lineMax;

      // timing generation reading
      videoout_out.vblank            = videoout_settings.fixedVBlank ? vblankFixed :
                                       (vDisplayCnt < vDisplayMax) ? rep_inVsync : 1'b1;

      videoout_out.interlace         = videoout_settings.GPUSTAT_VerRes & rep_GPUSTAT_InterlaceField;

      videoout_out.DisplayOffsetX    = videoout_settings.vramRange[9:0];
      videoout_out.DisplayOffsetY    = videoout_settings.vramRange[18:10];
   end


   logic        mode480i;
   logic        isVsync;
   logic  [8:0] vdispNew;
   logic        vblankFixedNew;
   logic        interlacedDisplayFieldNew;
   logic  [8:0] nextLineCalc;
   logic  [7:0] pal60offset;
   logic  [8:0] startNew;
   logic  [8:0] endNew;
   logic        startedNew;
   logic        activeLineLSBMuxed;
   logic        interlacedDisplayFieldMuxed;

   always @(posedge clkvid) begin

      if (videoout_settings.GPUSTAT_PalVideoMode) begin
         if (videoout_settings.pal60)
            vDisplayMax <= 9'd256;
         else
            vDisplayMax <= 9'd288;
      end else begin
         vDisplayMax <= 9'd240;
      end

      if (videoout_settings.GPUSTAT_VerRes)
         lineMax <= 10'((vDisplayEnd - vDisplayStart) * 2);
      else
         lineMax <= 10'(vDisplayEnd - vDisplayStart);

      startNew = 9'(videoout_settings.vDisplayRange[9:0]);
      endNew   = 9'(videoout_settings.vDisplayRange[19:10]);
      if (videoout_settings.pal60 && videoout_settings.vDisplayRange[19:10] > 10'd260) begin
         pal60offset = 8'(videoout_settings.vDisplayRange[19:10] - 10'd260);
         if (pal60offset < videoout_settings.vDisplayRange[9:0]) begin
            startNew = 9'(videoout_settings.vDisplayRange[9:0]  - pal60offset);
            endNew   = 9'(videoout_settings.vDisplayRange[19:10] - pal60offset);
         end else begin
            startNew = 9'd5;
            endNew   = 9'd260;
         end
      end
      // display start moved to a line that already passed, right before the picture starts (Ridge Racer Turbo adjust screen):
      // keep the old range until this picture ends, otherwise the whole field is lost. The new range applies from the next field.
      if (preStart && startNew < vDisplayStart) begin
         holdStart <= 1'b1;
      end else if (!holdStart) begin
         vDisplayStart <= startNew;
         vDisplayEnd   <= endNew;
      end

      newLineTrigger <= 1'b0;

      if (reset) begin

         rep_irq_VBLANK             <= 1'b0;

         rep_interlacedDisplayField <= videoout_ss_in.interlacedDisplayField;
         nextHCount                 <= videoout_ss_in.nextHCount;
         ntsc_half_phase            <= 1'b0;
         vpos                       <= videoout_ss_in.vpos;
         rep_inVsync                <= videoout_ss_in.inVsync;
         rep_activeLineLSB          <= videoout_ss_in.activeLineLSB;
         rep_GPUSTAT_DrawingOddline <= videoout_ss_in.GPUSTAT_DrawingOddline;
         rep_GPUSTAT_InterlaceField <= videoout_ss_in.GPUSTAT_InterlaceField;

         vdisp            <= videoout_ss_in.vdisp;
         displayStarted   <= ~videoout_ss_in.inVsync;
         preStart         <= 1'b0;
         holdStart        <= 1'b0;

         allowunpause     <= 1'b1;
         unpauseCnt       <= 2'd3;
         nextHCount_pause <= 12'd1;
         vpos_pause       <= 9'd0;
         field_pause      <= 1'b0;

      end else begin

         ce_1 <= ce;
         if (ce_1 && !ce) begin
            nextHCount_pause             <= nextHCount;
            vpos_pause                   <= vpos;
            field_pause                  <= rep_interlacedDisplayField;
            activeLSBpause               <= rep_activeLineLSB;
            vdisp_pause                  <= vdisp;
            inVsync_pause                <= rep_inVsync;
            GPUSTAT_InterlaceField_pause <= rep_GPUSTAT_InterlaceField;
            GPUSTAT_DrawingOddline_pause <= rep_GPUSTAT_DrawingOddline;
         end

         if (unpauseCnt > 2'd0)
            unpauseCnt <= unpauseCnt - 2'd1;
         else
            allowunpause <= 1'b0;

         if (softReset || (vpos_pause == vpos && nextHCount_pause == nextHCount && rep_interlacedDisplayField == field_pause)) begin
            allowunpause <= 1'b1;
            unpauseCnt   <= 2'd3;
         end

         //gpu timing calc
         if (videoout_settings.GPUSTAT_PalVideoMode && !videoout_settings.pal60) begin
            htotal <= 12'd3405;
            if (!videoout_settings.GPUSTAT_VertInterlace || videoout_settings.syncInterlace)
               vtotal <= 9'd314;
            else if (!InterlaceFieldN)
               vtotal <= 9'd313;
            else
               vtotal <= 9'd312;
         end else begin
            htotal <= 12'd3413;
            if (!videoout_settings.GPUSTAT_VertInterlace || !InterlaceFieldN || videoout_settings.syncInterlace)
               vtotal <= 9'd263;
            else
               vtotal <= 9'd262;
         end

         // variables can be calculated always
         mode480i = videoout_settings.GPUSTAT_VerRes && videoout_settings.GPUSTAT_VertInterlace;
         mode480i_1 <= mode480i;

         vdispNew = vdisp + 9'd1;

         // set interlace field when turning on interlaced mode based on odd/even frame
         if (!mode480i_1 && mode480i) begin
            rep_interlacedDisplayField <= rep_GPUSTAT_DrawingOddline;
            rep_GPUSTAT_InterlaceField <= rep_GPUSTAT_DrawingOddline;
         end

         // gpu timing count
         if (nextHCount > 12'd1) begin
            nextHCount <= nextHCount - 12'd1;
         end else begin

            if (htotal == 12'd3413) begin
               if (ntsc_half_phase) nextHCount <= 12'd3412;
               else                 nextHCount <= 12'd3413;
               ntsc_half_phase <= ~ntsc_half_phase;
            end else begin
               nextHCount      <= 12'd3405;
               ntsc_half_phase <= 1'b0;
            end

            vpos <= vpos + 9'd1;
            if (vpos + 1 == vtotal)
               vpos <= 9'd0;

            // todo: timer 1
            if (out_vsync)
               vdispNew = 9'd0;

            if (vdisp != 9'd0 && vdispNew == 9'd0) begin
               if (videoout_settings.GPUSTAT_VertInterlace)
                  rep_GPUSTAT_InterlaceField <= ~rep_GPUSTAT_InterlaceField;
               else
                  rep_GPUSTAT_InterlaceField <= 1'b0;
            end

            vdisp <= vdispNew;

            if (vDisplayCnt < vDisplayMax)
               vDisplayCnt <= vDisplayCnt + 9'd1;

            isVsync = rep_inVsync;
            if (vdispNew == vDisplayStart) begin
               isVsync     = 1'b0;
               vDisplayCnt <= 9'd0;
            end else if (vdispNew == vDisplayEnd || vdispNew == 9'd0) begin
               isVsync     = 1'b1;
            end

            startedNew = displayStarted;
            if (vdisp != 9'd0 && vdispNew == 9'd0) startedNew = 1'b0;
            if (!isVsync)                           startedNew = 1'b1;
            displayStarted <= startedNew;

            if (!isVsync) begin
               if (videoout_settings.GPUSTAT_VerRes) begin
                  if (rep_interlacedDisplayField)
                     lineIn <= 9'(((vdispNew - vDisplayStart) * 2) + 1);
                  else
                     lineIn <= 9'((vdispNew - vDisplayStart) * 2);
               end else begin
                  lineIn <= 9'(vdispNew - vDisplayStart);
               end
            end

            rep_irq_VBLANK <= 1'b0;
            interlacedDisplayFieldNew = rep_interlacedDisplayField;
            if (isVsync != rep_inVsync) begin
               if (isVsync) begin
                  req_fetch      <= 1'b0;
                  rep_irq_VBLANK <= 1'b1;
                  holdStart      <= 1'b0;
                  if (mode480i)
                     interlacedDisplayFieldNew = ~rep_GPUSTAT_InterlaceField;
                  else
                     interlacedDisplayFieldNew = 1'b0;
               end
               rep_inVsync <= isVsync;
               //Timer.gateChange(1, inVsync);
            end
            rep_interlacedDisplayField <= interlacedDisplayFieldNew;

            rep_activeLineLSB <= 1'b0;
            if (mode480i) begin
               if (!videoout_settings.vramRange[10] &&  interlacedDisplayFieldNew) rep_activeLineLSB <= 1'b1;
               if ( videoout_settings.vramRange[10] && !interlacedDisplayFieldNew) rep_activeLineLSB <= 1'b1;
            end else begin
               rep_GPUSTAT_DrawingOddline <= 1'b0;
               if (!videoout_settings.vramRange[10] &&  vdispNew[0]) rep_GPUSTAT_DrawingOddline <= 1'b1;
               if ( videoout_settings.vramRange[10] && !vdispNew[0]) rep_GPUSTAT_DrawingOddline <= 1'b1;
            end

            if (isVsync)
               rep_GPUSTAT_DrawingOddline <= 1'b0;

            // fixed vblank
            vblankFixedNew = 1'b1;
            if (videoout_settings.GPUSTAT_PalVideoMode && !videoout_settings.pal60) begin
               if (videoout_settings.vCrop == 2'b01) begin
                  if (vdispNew >= 9'd28 && vdispNew < 9'd298) vblankFixedNew = 1'b0;  // 270 lines
               end else if (videoout_settings.vCrop == 2'b10) begin
                  if (vdispNew >= 9'd35 && vdispNew < 9'd291) vblankFixedNew = 1'b0;  // 256 lines
               end else begin
                  if (vdispNew >= 9'd19 && vdispNew < 9'd307) vblankFixedNew = 1'b0;  // 288 lines
               end
            end else begin
               if (videoout_settings.vCrop == 2'b01) begin
                  if (vdispNew >= 9'd24 && vdispNew < 9'd248) vblankFixedNew = 1'b0;  // 224 lines
               end else if (videoout_settings.vCrop == 2'b10) begin
                  if (vdispNew >= 9'd28 && vdispNew < 9'd244) vblankFixedNew = 1'b0;  // 216 lines
               end else begin
                  if (vdispNew >= 9'd16 && vdispNew < 9'd256) vblankFixedNew = 1'b0;  // 240 lines
               end
            end
            vblankFixed <= vblankFixedNew;

            newLineTrigger <= 1'b1;

            vdispNew = vdispNew + 9'd1;
            // next line starts the picture
            preStart <= vdispNew == vDisplayStart && isVsync && !startedNew;
            // GPUSTAT_DrawingOddline in interlaced mode is set 1 line before vsync ends (tested on 7502 PAL console)
            if (mode480i) begin
               if (vdispNew == vDisplayStart) begin
                  if (!videoout_settings.vramRange[10] &&  rep_interlacedDisplayField) rep_GPUSTAT_DrawingOddline <= 1'b1;
                  if ( videoout_settings.vramRange[10] && !rep_interlacedDisplayField) rep_GPUSTAT_DrawingOddline <= 1'b1;
               end
               if (vdispNew == vDisplayEnd || vdispNew == 9'd0)
                  rep_GPUSTAT_DrawingOddline <= 1'b0;
            end

            // fetching of next line from framebuffer
            activeLineLSBMuxed          = rep_activeLineLSB;
            interlacedDisplayFieldMuxed = rep_interlacedDisplayField;
            if (system_paused) begin
               activeLineLSBMuxed          = field_pause;
               interlacedDisplayFieldMuxed = activeLSBpause;
            end

            nextLineCalc = nextLineCalcSaved;
            if (vDisplayStart > 9'd0) begin
               if (vdispNew >= vDisplayStart && vdispNew < vDisplayEnd) begin
                  if (videoout_settings.GPUSTAT_VerRes) begin
                     if (activeLineLSBMuxed ^ videoout_settings.vramRange[10])
                        nextLineCalc = 9'(((vdispNew - vDisplayStart) * 2) + 1);
                     else
                        nextLineCalc = 9'((vdispNew - vDisplayStart) * 2);
                  end else begin
                     nextLineCalc = 9'(vdispNew - vDisplayStart);
                  end
                  req_fetch <= ~savestate_pause;
               end
            end else begin
               if (vdispNew == vtotal) begin
                  if (rotate180) begin
                     if (videoout_settings.GPUSTAT_VerRes && interlacedDisplayFieldMuxed)
                        nextLineCalc = 9'(lineMax - 10'd2);
                     else
                        nextLineCalc = 9'(lineMax - 10'd1);
                  end else begin
                     if (videoout_settings.GPUSTAT_VerRes && interlacedDisplayFieldMuxed)
                        nextLineCalc = 9'd1;
                     else
                        nextLineCalc = 9'd0;
                  end
                  req_fetch <= ~savestate_pause;
               end else if (vdispNew >= vDisplayStart && vdispNew < vDisplayEnd) begin
                  if (videoout_settings.GPUSTAT_VerRes) begin
                     if (activeLineLSBMuxed ^ videoout_settings.vramRange[10])
                        nextLineCalc = 9'(((vdispNew - vDisplayStart) * 2) + 1);
                     else
                        nextLineCalc = 9'((vdispNew - vDisplayStart) * 2);
                  end else begin
                     nextLineCalc = 9'(vdispNew - vDisplayStart);
                  end
                  req_fetch <= ~savestate_pause;
               end
            end
            nextLineCalcSaved <= nextLineCalc;

            if (rotate180)
               req_lineInNext <= 9'(lineMax - 10'd1) - nextLineCalc;
            else
               req_lineInNext <= nextLineCalc;

         end

         if (softReset) begin
            rep_GPUSTAT_InterlaceField <= 1'b1;
            rep_GPUSTAT_DrawingOddline <= 1'b0;
            rep_irq_VBLANK             <= 1'b0;

            vpos                       <= 9'd0;
            vdisp                      <= 9'd0;
            nextHCount                 <= htotal;
            ntsc_half_phase            <= 1'b1;
            rep_inVsync                <= 1'b0;
         end

      end
   end

   logic [11:0] vsync_hstart;
   logic  [8:0] vsync_vstart_now;
   logic  [8:0] vsync_vstart = 9'd0;   // value of the previous clock (read before it is updated)
   logic  [8:0] nextLineCalc2;

   always @(posedge clkvid) begin

      out_ce <= 1'b0;

      rotate180 <= videoout_settings.rotate180 & ~videoout_settings.GPUSTAT_ColorDepth24;

      if (videoout_settings.GPUSTAT_HorRes2) begin
         clkDiv <= 4'd7; out_hResMode <= 3'b010; // 368
      end else begin
         case (videoout_settings.GPUSTAT_HorRes1)
            2'b00: begin clkDiv <= 4'd10; out_hResMode <= 3'b100; end // 256;
            2'b01: begin clkDiv <= 4'd8;  out_hResMode <= 3'b011; end // 320;
            2'b10: begin clkDiv <= 4'd5;  out_hResMode <= 3'b001; end // 512;
            2'b11: begin clkDiv <= 4'd4;  out_hResMode <= 3'b000; end // 640;
         endcase
      end

      if (videoout_settings.GPUSTAT_HorRes2) begin
         out_DisplayWidth <= 11'd368;
      end else begin
         case (videoout_settings.GPUSTAT_HorRes1)
            2'b00: out_DisplayWidth <= 11'd256;
            2'b01: out_DisplayWidth <= 11'd320;
            2'b10: out_DisplayWidth <= 11'd512;
            2'b11: out_DisplayWidth <= 11'd640;
         endcase
      end

      if (videoout_settings.GPUSTAT_VerRes)
         out_DisplayHeight <= 10'd480;
      else
         out_DisplayHeight <= 10'd240;

      if (reset) begin

         state           <= WAITNEWLINE;

         clkCnt          <= 4'd0;
         out_hblank      <= 1'b1;
         out_vsync       <= 1'b0;
         req_lineDisp    <= '0;
         readstate       <= IDLE;

         InterlaceFieldN <= videoout_ss_in.GPUSTAT_InterlaceField;

         rep_hblank_tmr  <= 1'b0;

      end else begin

         if (clkCnt < (clkDiv - 4'd1)) begin
            clkCnt <= clkCnt + 4'd1;
         end else begin
            clkCnt <= 4'd0;
            out_ce <= 1'b1;
         end

         if (newLineTrigger) //clock divider reset at end of line
            clkCnt <= 4'd0;

         hCropCount <= hCropCount + 12'd1;

         case (state)

            WAITNEWLINE: begin
               out_hblank     <= 1'b1;
               rep_hblank_tmr <= 1'b1;

               nextLineCalc2 = 9'(lineMax - 10'd1) - lineIn;

               if ((rotate180 && nextLineCalc2 != req_lineDisp) || (!rotate180 && lineIn != req_lineDisp)) begin
                  state <= WAITHBLANKEND;

                  if (rotate180) begin
                     xpos              <= xmax - 10'd1;
                     videoout_readAddr <= {lineIn[0], 10'(readAddrCount - 10'd1)};
                     req_lineDisp      <= nextLineCalc2;
                  end else begin
                     xpos              <= 10'd0;
                     // must add lower 2 bits of display offset here as fetching from ddr3 vram is done in 64bits = 4 pixel steps
                     // so if image is shifted in steps below 4, it must be fetched with offset from linebuffer.
                     videoout_readAddr <= {lineIn[0], 8'h00, videoout_out.DisplayOffsetX[1:0]};
                     req_lineDisp      <= lineIn;
                  end

                  if (videoout_settings.GPUSTAT_VerRes) // interlaced mode
                     videoout_readAddr[10] <= lineIn[1];

                  xCount        <= 10'd0;
                  readAddrCount <= '0;
                  hCropCount    <= '0;
                  hCropPixels   <= '0;

                  noDraw        <= 1'b0;

               end else if (newLineTrigger && videoout_settings.fixedVBlank && !vblankFixed) begin

                  state         <= WAITHBLANKEND;

                  xCount        <= 10'd0;
                  readAddrCount <= '0;
                  hCropCount    <= '0;
                  hCropPixels   <= '0;

                  noDraw        <= 1'b1;

               end else if (newLineTrigger) begin

                  state         <= WAITHBLANKENDVSYNC;
                  hCropCount    <= '0;
                  hCropPixels   <= '0;

               end
            end

            WAITHBLANKEND, WAITHBLANKENDVSYNC: begin
               if (clkCnt >= (clkDiv - 4'd1)) begin
                  if (hCropCount >= videoout_settings.hDisplayRange[11:0]) begin
                     if (state == WAITHBLANKENDVSYNC)
                        state <= WAITINVSYNC;
                     else
                        state <= DRAW;
                     readstate   <= IDLE;
                     readstate24 <= READ24_0;
                  end
               end
            end

            WAITINVSYNC: begin
               if (clkCnt >= (clkDiv - 4'd1)) begin
                  rep_hblank_tmr <= 1'b0;
                  hCropPixels    <= hCropPixels + 2'd1;
                  if (12'(hCropCount + 12'd1) >= videoout_settings.hDisplayRange[23:12]) begin
                     if (2'(hCropPixels + 2'd1) == 2'd0)
                        state <= WAITNEWLINE;
                  end
               end
               if (nextHCount == 12'd1738 && vpos == vsync_vstart && vtotal == 9'd262) begin // one additional hblank for timer in 480i mode
                  state          <= WAITHBLANKENDVSYNC;
                  rep_hblank_tmr <= 1'b1;
               end
            end

            DRAW: begin
               if (clkCnt >= (clkDiv - 4'd1)) begin
                  out_hblank     <= 1'b0;
                  rep_hblank_tmr <= 1'b0;
                  if (videoout_settings.fixedVBlank && vblankFixed) begin
                     out_r <= '0;
                     out_g <= '0;
                     out_b <= '0;
                  end else if (videoout_settings.hCrop && 11'(xCount) >= out_DisplayWidth) begin
                     out_r <= '0;
                     out_g <= '0;
                     out_b <= '0;
                  end else if (videoout_settings.GPUSTAT_DisplayDisable || savestate_pause || noDraw) begin
                     out_r <= '0;
                     out_g <= '0;
                     out_b <= '0;
                  end else begin
                     out_r <= pixelData_R;
                     out_g <= pixelData_G;
                     out_b <= pixelData_B;
                  end

                  if (xCount < 10'd1023)
                     xCount <= xCount + 10'd1;

                  if (rotate180 && xpos > 10'd0)
                     xpos <= xpos - 10'd1;
                  else if (!rotate180 && xpos < 10'd1023)
                     xpos <= xpos + 10'd1;

                  hCropPixels <= hCropPixels + 2'd1;
                  if (12'(hCropCount + 12'd1) >= videoout_settings.hDisplayRange[23:12]) begin
                     if (2'(hCropPixels + 2'd1) == 2'd0) begin
                        state <= WAITNEWLINE;
                        xmax  <= xCount + 10'd1;
                     end
                  end

               end

               case (readstate)

                  IDLE: begin
                     if (clkCnt == 4'd0) begin
                        if (videoout_settings.GPUSTAT_ColorDepth24) begin
                           videoout_readAddr <= videoout_readAddr + 11'd1;
                           if (xCount == 10'd0 || readstate24 == READ24_0)
                              readstate <= READ24_0;
                           else
                              readstate <= READ24_8;
                        end else begin
                           readstate <= READ16;
                        end
                     end
                  end

                  READ16: begin
                     readstate     <= IDLE;
                     readAddrCount <= readAddrCount + 10'd1;

                     if (rotate180)
                        videoout_readAddr <= videoout_readAddr - 11'd1;
                     else
                        videoout_readAddr <= videoout_readAddr + 11'd1;
                     if (videoout_settings.render24) begin
                        pixelData_R <= {videoout_pixelRead[4:0],   videoout_pixelRead2[2:0]};
                        pixelData_G <= {videoout_pixelRead[9:5],   videoout_pixelRead2[5:3]};
                        pixelData_B <= {videoout_pixelRead[14:10], videoout_pixelRead2[8:6]};
                     end else begin
                        pixelData_R <= {videoout_pixelRead[4:0],   videoout_pixelRead[4:2]};
                        pixelData_G <= {videoout_pixelRead[9:5],   videoout_pixelRead[9:7]};
                        pixelData_B <= {videoout_pixelRead[14:10], videoout_pixelRead[14:12]};
                     end
                  end

                  READ24_0: begin
                     readstate   <= READ24_16;
                     pixelData_R <= videoout_pixelRead[7:0];
                     pixelData_G <= videoout_pixelRead[15:8];
                  end

                  READ24_8: begin
                     readstate   <= READ24_24;
                     pixelData_R <= videoout_pixelRead[15:8];
                  end

                  READ24_16: begin
                     readstate   <= IDLE;
                     readstate24 <= READ24_8;
                     pixelData_B <= videoout_pixelRead[7:0];
                  end

                  READ24_24: begin
                     readstate         <= IDLE;
                     readstate24       <= READ24_0;
                     videoout_readAddr <= videoout_readAddr + 11'd1;
                     pixelData_G       <= videoout_pixelRead[7:0];
                     pixelData_B       <= videoout_pixelRead[15:8];
                  end

                  default: ;

               endcase
            end

            default: ;

         endcase

         hsync_start <= 12'd32;

         if (nextHCount == hsync_start) begin
            hsync_end <= 12'd252;
            out_hsync <= 1'b1;
         end

         if (hsync_end > 12'd0) begin
            hsync_end <= hsync_end - 12'd1;
            if (hsync_end == 12'd1)
               out_hsync <= 1'b0;
         end

         if (vpos == 9'd214)
            InterlaceFieldN <= rep_GPUSTAT_InterlaceField;

         vsync_hstart     = hsync_start;
         vsync_vstart_now = 9'd242;
         if (videoout_settings.GPUSTAT_VertInterlace && !InterlaceFieldN && !videoout_settings.syncInterlace) begin
            // half line later
            vsync_hstart     = 12'(12'd32 + htotal / 12'd2);
            vsync_vstart_now = vsync_vstart_now + 9'd1;
         end
         vsync_vstart <= vsync_vstart_now;

         if (nextHCount == vsync_hstart) begin
            if (vpos == vsync_vstart_now)         out_vsync <= 1'b1;
            if (vpos == vsync_vstart_now + 9'd3) begin

               out_vsync <= 1'b0;
            end
         end

         if (softReset)
            InterlaceFieldN <= 1'b1;

      end

   end

endmodule
