// Verilog rewrite of PSX_MiSTer rtl/gpu_videoout.vhd (Robert Peip, GPLv2).

module gpu_videoout
(
   input  logic              clk1x,
   input  logic              clk2x,
   input  logic              clkvid,
   input  logic              ce,
   input  logic              reset,
   input  logic              softReset,

   output logic              allowunpause,
   input  logic              savestate_pause,
   input  logic              system_paused,

   input  pGPU::tvideoout_settings videoout_settings,
   output pGPU::tvideoout_reports  videoout_reports,

   input  logic              videoout_on,
   output logic              requestVRAMEnable,
   output logic              requestVRAMMirror = 1'b0,
   output logic        [9:0] requestVRAMXPos,
   output logic        [8:0] requestVRAMYPos,
   output logic       [10:0] requestVRAMSize,
   input  logic              requestVRAMIdle,
   input  logic              requestVRAMDone,

   input  logic       [63:0] vram_DOUT,
   input  logic              vram_DOUT_READY,

   output pGPU::tvideoout_out      videoout_out,

   input  pGPU::tvideoout_ss       videoout_ss_in,
   output pGPU::tvideoout_ss       videoout_ss_out
);

   logic       [9:0] DisplayOffsetX;
   logic       [8:0] DisplayOffsetY = '0;
   logic       [9:0] vDisplayStart;
   logic       [9:0] vDisplayEnd;
   logic       [9:0] DisplayAdjustY   = '0;
   logic      [10:0] DisplayLineCount = '0;
   logic             blankLine        = 1'b0;
   logic      [63:0] lineram_din;

   pGPU::tvideoout_request videoout_request_clk2x;
   logic      [10:0] videoout_readAddr;
   logic      [15:0] videoout_pixelRead;
   logic      [15:0] videoout_pixelRead2;

   localparam logic [2:0] WAITNEWLINE = 3'd0;
   localparam logic [2:0] WAITREQUEST = 3'd1;
   localparam logic [2:0] REQUEST     = 3'd2;
   localparam logic [2:0] REQUEST2    = 3'd3;
   localparam logic [2:0] WAITREAD    = 3'd4;
   localparam logic [2:0] WAITREAD2   = 3'd5;

   logic       [2:0] state     = WAITNEWLINE;

   logic       [1:0] waitcnt;                 // 0..3

   logic       [9:0] reqPosX   = '0;
   logic       [8:0] reqPosY   = '0;
   logic      [10:0] reqSize   = '0;
   logic       [8:0] lineAct   = '0;
   logic       [8:0] fillAddr  = '0;
   logic       [8:0] fillAddr2 = '0;
   logic             store     = 1'b0;
   logic             store2    = 1'b0;

   gpu_videoout_async igpu_videoout_async (
      .clk1x                (clk1x),
      .clk2x                (clk2x),
      .clkvid               (clkvid),
      .ce_1x                (ce),
      .reset_1x             (reset),
      .softReset_1x         (softReset),
      .savestate_pause_1x   (savestate_pause),
      .system_paused_1x     (system_paused),

      .allowunpause1x       (allowunpause),

      .videoout_settings_1x (videoout_settings),
      .videoout_reports_1x  (videoout_reports),

      .videoout_request_2x  (videoout_request_clk2x),
      .videoout_request_vid (),
      .videoout_readAddr    (videoout_readAddr),
      .videoout_pixelRead   (videoout_pixelRead),
      .videoout_pixelRead2  (videoout_pixelRead2),

      .videoout_out         (videoout_out),

      .videoout_ss_in       (videoout_ss_in),
      .videoout_ss_out      (videoout_ss_out)
   );

   // vram reading
   logic request_now;
   assign request_now       = (state == REQUEST || state == REQUEST2) && requestVRAMIdle;
   assign requestVRAMEnable = request_now;
   assign requestVRAMXPos   = request_now ? reqPosX : '0;
   assign requestVRAMYPos   = request_now ? reqPosY : '0;
   assign requestVRAMSize   = request_now ? reqSize : '0;

   assign DisplayOffsetX = videoout_settings.vramRange[9:0];

   assign vDisplayStart  = videoout_settings.vDisplayRange[9:0];
   assign vDisplayEnd    = videoout_settings.vDisplayRange[19:10];

   // lines pushed past the end of the display by the vertical offset adjustment are shown black
   assign lineram_din = blankLine ? 64'd0 : vram_DOUT;

   always_ff @(posedge clk2x) begin

      // display offset is adjusted if display start is below typical line for CRTs
      DisplayOffsetY <= videoout_settings.vramRange[18:10];
      DisplayAdjustY <= '0;
      if (videoout_settings.GPUSTAT_PalVideoMode && !videoout_settings.pal60) begin
         if (vDisplayStart < 10'd19) begin
            if (videoout_settings.GPUSTAT_VerRes && videoout_settings.GPUSTAT_VertInterlace) begin
               DisplayOffsetY <= 9'(videoout_settings.vramRange[18:10] + (10'd19 - vDisplayStart) * 2);
               DisplayAdjustY <= 10'((10'd19 - vDisplayStart) * 2);
            end else begin
               DisplayOffsetY <= 9'(videoout_settings.vramRange[18:10] + (10'd19 - vDisplayStart));
               DisplayAdjustY <= 10'd19 - vDisplayStart;
            end
         end
      end else begin
         if (vDisplayStart < 10'd16) begin
            if (videoout_settings.GPUSTAT_VerRes && videoout_settings.GPUSTAT_VertInterlace) begin
               DisplayOffsetY <= 9'(videoout_settings.vramRange[18:10] + (10'd16 - vDisplayStart) * 2);
               DisplayAdjustY <= 10'((10'd16 - vDisplayStart) * 2);
            end else begin
               DisplayOffsetY <= 9'(videoout_settings.vramRange[18:10] + (10'd16 - vDisplayStart));
               DisplayAdjustY <= 10'd16 - vDisplayStart;
            end
         end
      end

      // number of displayed lines (in VRAM lines)
      if (vDisplayEnd > vDisplayStart) begin
         if (videoout_settings.GPUSTAT_VerRes)
            DisplayLineCount <= {vDisplayEnd - vDisplayStart, 1'b0};
         else
            DisplayLineCount <= {1'b0, vDisplayEnd - vDisplayStart};
      end else begin
         DisplayLineCount <= '1;
      end

      if (state == WAITREAD || state == WAITREAD2) begin
         if (vram_DOUT_READY) begin
            if (state == WAITREAD)
               fillAddr  <= fillAddr + 9'd1;
            else
               fillAddr2 <= fillAddr2 + 9'd1;
         end
         if (requestVRAMDone) begin
            store  <= 1'b0;
            store2 <= 1'b0;
            if (state == WAITREAD && videoout_settings.render24) begin
               requestVRAMMirror <= 1'b1;
               state             <= REQUEST2;
            end else begin
               state             <= WAITNEWLINE;
            end
         end
      end

      if (reset) begin

         state   <= WAITNEWLINE;
         lineAct <= '0;

      end else if (!savestate_pause) begin

         case (state)

            WAITNEWLINE: begin
               requestVRAMMirror <= 1'b0;
               if (videoout_on && videoout_request_clk2x.lineInNext != lineAct && videoout_request_clk2x.fetch && !videoout_settings.GPUSTAT_DisplayDisable) begin
                  waitcnt <= 2'd3;
                  state   <= WAITREQUEST;
               end
            end

            WAITREQUEST: begin
               if (waitcnt > 2'd0) begin
                  waitcnt <= waitcnt - 2'd1;
               end else begin
                  state     <= REQUEST;
                  lineAct   <= videoout_request_clk2x.lineInNext;
                  reqPosX   <= DisplayOffsetX;
                  reqPosY   <= videoout_request_clk2x.lineInNext + DisplayOffsetY;
                  blankLine <= 1'b0;
                  if (DisplayAdjustY > 10'd0 && (11'(videoout_request_clk2x.lineInNext) + 11'(DisplayAdjustY)) >= DisplayLineCount)
                     blankLine <= 1'b1;
                  fillAddr  <= {videoout_request_clk2x.lineInNext[0], 8'h00};
                  fillAddr2 <= {videoout_request_clk2x.lineInNext[0], 8'h00};
                  if (videoout_settings.GPUSTAT_VerRes) begin
                     fillAddr[8]  <= videoout_request_clk2x.lineInNext[1];
                     fillAddr2[8] <= videoout_request_clk2x.lineInNext[1];
                  end
                  if (videoout_settings.GPUSTAT_ColorDepth24)
                     reqSize <= 11'(videoout_request_clk2x.fetchsize) + 11'(videoout_request_clk2x.fetchsize[9:1]);
                  else
                     reqSize <= {1'b0, videoout_request_clk2x.fetchsize};
               end
            end

            REQUEST: begin
               if (requestVRAMIdle) begin
                  state <= WAITREAD;
                  store <= 1'b1;
               end
            end

            WAITREAD: ; // handled outside due to savestate_pause

            REQUEST2: begin
               if (requestVRAMIdle) begin
                  state  <= WAITREAD2;
                  store2 <= 1'b1;
               end
            end

            WAITREAD2: ; // handled outside due to savestate_pause

            default: ;

         endcase

      end

   end

   dpram_dif #(
      .addr_width_a (9),
      .data_width_a (64),
      .addr_width_b (11),
      .data_width_b (16)
   ) ilineram (
      .clock_a   (clk2x),
      .address_a (fillAddr),
      .data_a    (lineram_din),
      .clken_a   (1'b1),
      .wren_a    (vram_DOUT_READY & store),
      .q_a       (),
      .cs_a      (1'b1),

      .clock_b   (clkvid),
      .address_b (videoout_readAddr),
      .data_b    (16'h0000),
      .clken_b   (1'b1),
      .wren_b    (1'b0),
      .q_b       (videoout_pixelRead),
      .cs_b      (1'b1)
   );

   dpram_dif #(
      .addr_width_a (9),
      .data_width_a (64),
      .addr_width_b (11),
      .data_width_b (16)
   ) ilineram2 (
      .clock_a   (clk2x),
      .address_a (fillAddr2),
      .data_a    (lineram_din),
      .clken_a   (1'b1),
      .wren_a    (vram_DOUT_READY & store2),
      .q_a       (),
      .cs_a      (1'b1),

      .clock_b   (clkvid),
      .address_b (videoout_readAddr),
      .data_b    (16'h0000),
      .clken_b   (1'b1),
      .wren_b    (1'b0),
      .q_b       (videoout_pixelRead2),
      .cs_b      (1'b1)
   );

endmodule
