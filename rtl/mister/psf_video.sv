// ---------------------------------------------------------------------------------------------
// psf_video : display side for the ps-fpga system on MiSTer
//
//  * GP1 shadow registers (snooped from CPU writes to 1F801814h, the GPU itself is Laxer3a's)
//  * gpu_videoout from PSX_MiSTer (Robert Peip): PSX accurate timing, VRAM scanout
//  * VRAM line fetch from DDR3 (ddr_arb client) for gpu_videoout
//  * timing signals for timers / IRQ / Laxer GPU (hblank, vblank, field, dotclock)
//
// License: GPLv2
// ---------------------------------------------------------------------------------------------

module psf_video
#(
   parameter logic [27:0] VRAM_BASE = 28'h3000000
)(
   input  logic        clk1x,
   input  logic        clk2x,
   input  logic        clkvid,
   input  logic        reset,

   // options
   input  logic        pal60,
   input  logic        hCrop,
   input  logic        fixedVBlank,
   input  logic        syncInterlace,

   // GP1 writes (clk1x)
   input  logic        gp1_write,
   input  logic [31:0] gp1_data,

   // timing for system (clk1x)
   output logic        timing_hblank,
   output logic        timing_vblank,
   output logic        timing_field,
   output logic        timing_stat31,
   output logic        timing_stat13,
   output logic        timing_dotclock,
   output logic        timing_isPal,

   // ddr_arb client (clk2x)
   output logic        c_req   = 1'b0,
   input  logic        c_gnt,
   output logic [27:0] c_addr  = '0,
   output logic  [7:0] c_burst = '0,
   output logic        c_rd    = 1'b0,
   input  logic [63:0] c_dout,
   input  logic        c_dout_ready,
   input  logic        c_busy,

   // video out (clkvid)
   output logic        video_hsync,
   output logic        video_vsync,
   output logic        video_hblank,
   output logic        video_vblank,
   output logic        video_ce,
   output logic        video_interlace,
   output logic  [7:0] video_r,
   output logic  [7:0] video_g,
   output logic  [7:0] video_b,
   output logic        video_isPal,
   output logic  [2:0] video_hResMode,
   output logic [10:0] video_DisplayWidth,
   output logic  [9:0] video_DisplayHeight
);

   logic              softReset              = 1'b0;

   logic              GPUSTAT_HorRes2        = 1'b0;
   logic        [1:0] GPUSTAT_HorRes1        = 2'b00;
   logic              GPUSTAT_VerRes         = 1'b0;
   logic              GPUSTAT_PalVideoMode   = 1'b0;
   logic              GPUSTAT_ColorDepth24   = 1'b0;
   logic              GPUSTAT_VertInterlace  = 1'b0;
   logic              GPUSTAT_DisplayDisable = 1'b1;
   logic       [18:0] vramRange              = '0;
   logic       [23:0] hDisplayRange          = 24'hC60260;
   logic       [19:0] vDisplayRange          = 20'h3FC10;

   pGPU::tvideoout_settings videoout_settings;
   pGPU::tvideoout_reports  videoout_reports;
   pGPU::tvideoout_out      videoout_out;
   pGPU::tvideoout_ss       videoout_ss_in;

   logic              req_enable;
   logic              req_mirror;
   logic        [9:0] req_xpos;
   logic        [8:0] req_ypos;
   logic       [10:0] req_size;
   logic              req_idle;
   logic              req_done               = 1'b0;
   logic              fetch_ready;

   localparam logic [1:0] IDLE     = 2'd0;
   localparam logic [1:0] WAITGNT  = 2'd1;
   localparam logic [1:0] READCMD  = 2'd2;
   localparam logic [1:0] READDATA = 2'd3;

   logic        [1:0] state                  = IDLE;
   logic        [7:0] remain;
   logic        [7:0] nextburst;
   logic        [7:0] wrapburst;
   logic              second;
   logic       [27:0] base_addr;

   // ------------------------------------------------------------------ GP1 shadow
   always_ff @(posedge clk1x) begin
      softReset <= 1'b0;
      if (reset) begin
         GPUSTAT_HorRes2        <= 1'b0;
         GPUSTAT_HorRes1        <= 2'b00;
         GPUSTAT_VerRes         <= 1'b0;
         GPUSTAT_PalVideoMode   <= 1'b0;
         GPUSTAT_ColorDepth24   <= 1'b0;
         GPUSTAT_VertInterlace  <= 1'b0;
         GPUSTAT_DisplayDisable <= 1'b1;
         vramRange              <= '0;
         hDisplayRange          <= 24'hC60260;
         vDisplayRange          <= 20'h3FC10;
      end else if (gp1_write) begin
         case (gp1_data[29:24])
            6'h00: begin
               softReset              <= 1'b1;
               GPUSTAT_DisplayDisable <= 1'b1;
               vramRange              <= '0;
               hDisplayRange          <= 24'hC60260;
               vDisplayRange          <= 20'h3FC10;
               GPUSTAT_HorRes2        <= 1'b0;
               GPUSTAT_HorRes1        <= 2'b00;
               GPUSTAT_VerRes         <= 1'b0;
               GPUSTAT_PalVideoMode   <= 1'b0;
               GPUSTAT_ColorDepth24   <= 1'b0;
               GPUSTAT_VertInterlace  <= 1'b0;
            end
            6'h03: GPUSTAT_DisplayDisable <= gp1_data[0];
            6'h05: vramRange              <= {gp1_data[18:1], 1'b0};
            6'h06: hDisplayRange          <= gp1_data[23:0];
            6'h07: vDisplayRange          <= gp1_data[19:0];
            6'h08: begin
               GPUSTAT_HorRes1       <= gp1_data[1:0];
               GPUSTAT_VerRes        <= gp1_data[2];
               GPUSTAT_PalVideoMode  <= gp1_data[3];
               GPUSTAT_ColorDepth24  <= gp1_data[4];
               GPUSTAT_VertInterlace <= gp1_data[5];
               GPUSTAT_HorRes2       <= gp1_data[6];
            end
            default: ;
         endcase
      end
   end

   always_comb begin
      videoout_settings.GPUSTAT_VerRes         = GPUSTAT_VerRes;
      videoout_settings.GPUSTAT_PalVideoMode   = GPUSTAT_PalVideoMode;
      videoout_settings.GPUSTAT_VertInterlace  = GPUSTAT_VertInterlace;
      videoout_settings.GPUSTAT_HorRes2        = GPUSTAT_HorRes2;
      videoout_settings.GPUSTAT_HorRes1        = GPUSTAT_HorRes1;
      videoout_settings.GPUSTAT_ColorDepth24   = GPUSTAT_ColorDepth24;
      videoout_settings.GPUSTAT_DisplayDisable = GPUSTAT_DisplayDisable;
      videoout_settings.vramRange              = vramRange;
      videoout_settings.hDisplayRange          = hDisplayRange;
      videoout_settings.vDisplayRange          = vDisplayRange;
      videoout_settings.pal60                  = pal60;
      videoout_settings.syncInterlace          = syncInterlace;
      videoout_settings.rotate180              = 1'b0;
      videoout_settings.fixedVBlank            = fixedVBlank;
      videoout_settings.vCrop                  = 2'b00;   // vertical crop removed
      videoout_settings.hCrop                  = hCrop;
      videoout_settings.render24               = 1'b0;
   end

   always_comb begin
      videoout_ss_in.interlacedDisplayField = 1'b0;
      videoout_ss_in.nextHCount             = '0;
      videoout_ss_in.vpos                   = '0;
      videoout_ss_in.vdisp                  = '0;
      videoout_ss_in.inVsync                = 1'b0;
      videoout_ss_in.activeLineLSB          = 1'b0;
      videoout_ss_in.GPUSTAT_InterlaceField = 1'b0;
      videoout_ss_in.GPUSTAT_DrawingOddline = 1'b0;
   end

   // ------------------------------------------------------------------ video out
   gpu_videoout igpu_videoout (
      .clk1x             (clk1x),
      .clk2x             (clk2x),
      .clkvid            (clkvid),
      .ce                (1'b1),
      .reset             (reset),
      .softReset         (softReset),

      .allowunpause      (),
      .savestate_pause   (1'b0),
      .system_paused     (1'b0),

      .videoout_settings (videoout_settings),
      .videoout_reports  (videoout_reports),

      .videoout_on       (1'b1),
      .requestVRAMEnable (req_enable),
      .requestVRAMMirror (req_mirror),
      .requestVRAMXPos   (req_xpos),
      .requestVRAMYPos   (req_ypos),
      .requestVRAMSize   (req_size),
      .requestVRAMIdle   (req_idle),
      .requestVRAMDone   (req_done),

      .vram_DOUT         (c_dout),
      .vram_DOUT_READY   (fetch_ready),

      .videoout_out      (videoout_out),

      .videoout_ss_in    (videoout_ss_in),
      .videoout_ss_out   ()
   );

   assign video_hsync         = videoout_out.hsync;
   assign video_vsync         = videoout_out.vsync;
   assign video_hblank        = videoout_out.hblank;
   assign video_vblank        = videoout_out.vblank;
   assign video_ce            = videoout_out.ce;
   assign video_interlace     = videoout_out.interlace;
   assign video_r             = videoout_out.r;
   assign video_g             = videoout_out.g;
   assign video_b             = videoout_out.b;
   assign video_isPal         = videoout_out.isPal;
   assign video_hResMode      = videoout_out.hResMode;
   assign video_DisplayWidth  = videoout_out.DisplayWidthReal;
   assign video_DisplayHeight = videoout_out.DisplayHeightReal;

   assign timing_hblank   = videoout_reports.hblank_tmr;
   assign timing_vblank   = videoout_reports.inVsync;
   assign timing_field    = ~videoout_reports.GPUSTAT_DrawingOddline;
   assign timing_dotclock = videoout_reports.dotclock;
   assign timing_stat31   = videoout_reports.GPUSTAT_DrawingOddline;
   assign timing_stat13   = ~videoout_reports.GPUSTAT_InterlaceField;
   assign timing_isPal    = GPUSTAT_PalVideoMode;

   // ------------------------------------------------------------------ VRAM line fetch (clk2x)
   assign req_idle    = (state == IDLE);
   assign fetch_ready = (state == READDATA) ? c_dout_ready : 1'b0;

   logic [10:0] size_r;
   logic [27:0] line_addr;
   logic [10:0] size_rest;
   logic  [8:0] words_total;
   logic  [8:0] words_first;

   always_comb begin
      // same rounding as gpu.vhd (64 bit words of 4 pixels)
      size_r = req_size;
      if (req_size[1:0] != 2'b00)
         size_r[10:2] = size_r[10:2] + 9'd1;
      if (req_xpos[1:0] != 2'b00 && (req_xpos[1:0] + req_size) > 4)
         size_r[10:2] = size_r[10:2] + 9'd1;
      if (size_r > 11'd1024) size_r = 11'd1024;

      line_addr = VRAM_BASE + 28'({req_ypos, req_xpos[9:2], 3'b000});
      size_rest = size_r - 11'd512;
      // words up to the right edge of VRAM (x=1023); the rest wraps to x=0 of the same line
      words_total = size_r[10:2];
      words_first = 9'd256 - {1'b0, req_xpos[9:2]};
   end

   always_ff @(posedge clk2x) begin
      req_done <= 1'b0;
      if (reset) begin
         state <= IDLE;
         c_req <= 1'b0;
         c_rd  <= 1'b0;
      end else begin
         case (state)
            IDLE: begin
               if (req_enable) begin
                  base_addr <= line_addr;
                  c_addr    <= line_addr;
                  second    <= 1'b0;
                  wrapburst <= '0;
                  if (size_r > 11'd512) begin
                     c_burst   <= 8'h80;
                     remain    <= 8'h7F;
                     nextburst <= 8'(size_rest / 11'd4);
                  end else begin
                     c_burst   <= size_r[9:2];
                     remain    <= size_r[9:2] - 8'd1;
                     nextburst <= '0;
                  end
                  // line crosses x=1023: first part ends at the end of the VRAM line,
                  // the rest is read from x=0 of the same line
                  if (words_total > words_first) begin
                     wrapburst <= 8'(words_total - words_first);
                     if (words_first > 9'd128) begin
                        c_burst   <= 8'h80;
                        remain    <= 8'h7F;
                        nextburst <= 8'(words_first - 9'd128);
                     end else begin
                        c_burst   <= words_first[7:0];
                        remain    <= words_first[7:0] - 8'd1;
                        nextburst <= '0;
                     end
                  end
                  if (size_r == 11'd0) begin
                     req_done <= 1'b1;
                  end else begin
                     c_req <= 1'b1;
                     state <= WAITGNT;
                  end
               end
            end

            WAITGNT: begin
               if (c_gnt) begin
                  c_rd  <= 1'b1;
                  state <= READCMD;
               end
            end

            READCMD: begin
               if (!c_busy) begin
                  c_rd  <= 1'b0;
                  state <= READDATA;
               end
            end

            READDATA: begin
               if (c_dout_ready) begin
                  if (remain > 8'd0) begin
                     remain <= remain - 8'd1;
                  end else if (nextburst > 8'd0) begin
                     // second part of a long line (gpu.vhd sets address bit 10)
                     c_addr    <= {c_addr[27:11], 1'b1, c_addr[9:0]};
                     c_burst   <= nextburst;
                     remain    <= nextburst - 8'd1;
                     nextburst <= '0;
                     c_rd      <= 1'b1;
                     state     <= READCMD;
                  end else if (wrapburst > 8'd0) begin
                     // wrapped part: x=0 of the same line, max 128 words per burst
                     c_addr    <= {base_addr[27:11], 11'd0};
                     wrapburst <= '0;
                     if (wrapburst > 8'd128) begin
                        c_burst   <= 8'h80;
                        remain    <= 8'h7F;
                        nextburst <= wrapburst - 8'd128;
                     end else begin
                        c_burst   <= wrapburst;
                        remain    <= wrapburst - 8'd1;
                        nextburst <= '0;
                     end
                     c_rd      <= 1'b1;
                     state     <= READCMD;
                  end else begin
                     c_req    <= 1'b0;
                     req_done <= 1'b1;
                     state    <= IDLE;
                  end
               end
            end
         endcase
      end
   end

endmodule
