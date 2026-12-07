// Verilog rewrite of PSX_MiSTer rtl/pGPU.vhd (Robert Peip, GPLv2).

package pGPU;

   typedef struct packed {
      logic               start;
      logic               done;
      logic signed [44:0] dividend;
      logic signed [24:0] divisor;
      logic signed [44:0] quotient;
      logic signed [24:0] remainder;
   } div_type;

   typedef struct packed {
      logic        GPUSTAT_VerRes;
      logic        GPUSTAT_PalVideoMode;
      logic        GPUSTAT_VertInterlace;
      logic        GPUSTAT_HorRes2;
      logic  [1:0] GPUSTAT_HorRes1;
      logic        GPUSTAT_ColorDepth24;
      logic        GPUSTAT_DisplayDisable;
      logic [18:0] vramRange;
      logic [23:0] hDisplayRange;
      logic [19:0] vDisplayRange;
      logic        pal60;
      logic        syncInterlace;
      logic        rotate180;
      logic        fixedVBlank;
      logic  [1:0] vCrop;
      logic        hCrop;
      logic        render24;
   } tvideoout_settings;

   typedef struct packed {
      logic        vsync;
      logic        irq_VBLANK;
      logic        hblank_tmr;
      logic        GPUSTAT_InterlaceField;
      logic        GPUSTAT_DrawingOddline;
      logic        inVsync;
      logic        interlacedDisplayField;
      logic        activeLineLSB;
      logic        dotclock;
   } tvideoout_reports;

   typedef struct packed {
      logic        interlacedDisplayField;
      logic [11:0] nextHCount;
      logic  [8:0] vpos;
      logic  [8:0] vdisp;
      logic        inVsync;
      logic        activeLineLSB;
      logic        GPUSTAT_InterlaceField;
      logic        GPUSTAT_DrawingOddline;
   } tvideoout_ss;

   typedef struct packed {
      logic        fetch;
      logic  [9:0] fetchsize;
      logic  [8:0] lineInNext;
      logic  [9:0] xpos;       // 0..1023
      logic  [8:0] lineDisp;
   } tvideoout_request;

   typedef struct packed {
      logic        hsync;
      logic        vsync;
      logic        hblank;
      logic        vblank;
      logic [10:0] DisplayWidth;
      logic  [9:0] DisplayHeight;
      logic [10:0] DisplayWidthReal;
      logic  [9:0] DisplayHeightReal;
      logic  [9:0] DisplayOffsetX;
      logic  [8:0] DisplayOffsetY;
      logic        ce;
      logic        interlace;
      logic  [7:0] r;
      logic  [7:0] g;
      logic  [7:0] b;
      logic        isPal;
      logic  [2:0] hResMode;
   } tvideoout_out;

endpackage
