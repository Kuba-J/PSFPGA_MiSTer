// Verilog rewrite of PSX_MiSTer rtl/cd_top.vhd (Robert Peip, GPLv2).

module cd_top (
   input  logic               clk1x,
   input  logic               ce,
   input  logic               reset,

   input  logic               INSTANTSEEK,
   input  logic         [2:0] FORCECDSPEED,
   input  logic               LIMITREADSPEED,
   input  logic               hasCD,
   input  logic               LIDopen,
   input  logic               fastCD,
   input  logic               testSeek,
   input  logic               pauseOnCDSlow,
   input  logic         [1:0] region,
   output logic         [1:0] region_out,

   output logic               pauseCD        = 1'b0,
   output logic               Pause_idle_cd  = 1'b0,
   output logic               fullyIdle,
   output logic               cdSlow         = 1'b0,
   output logic               error          = 1'b0,
   output logic        [19:0] LBAdisplay,

   output logic               irqOut         = 1'b0,

   input  logic               spu_tick,
   output logic signed [15:0] cd_left        = '0,
   output logic signed [15:0] cd_right       = '0,

   input  logic               mdec_idle,

   input  logic         [3:0] bus_addr,
   input  logic         [7:0] bus_dataWrite,
   input  logic               bus_read,
   input  logic               bus_write,
   output logic         [7:0] bus_dataRead   = '0,

   input  logic               dma_read,
   output logic         [7:0] dma_readdata,
   output logic               dma_readvalid,

   output logic               cd_hps_req     = 1'b0,
   output logic        [31:0] cd_hps_lba,
   output logic        [31:0] cd_hps_lba_sim = '0,
   input  logic               cd_hps_ack,
   input  logic               cd_hps_write,
   input  logic        [15:0] cd_hps_data,

   input  logic        [31:0] trackinfo_data,
   input  logic         [8:0] trackinfo_addr,
   input  logic               trackinfo_write,
   output logic               resetFromCD    = 1'b0,

   input  logic               SS_reset,
   input  logic        [31:0] SS_DataWrite,
   input  logic        [13:0] SS_Adr,
   input  logic               SS_wren,
   input  logic               SS_rden,
   output logic        [31:0] SS_DataRead,
   output logic               SS_idle
);

   localparam int RAW_SECTOR_SIZE        = 2352;
   localparam int SECTOR_SYNC_SIZE       = 12;
   localparam int RAW_SECTOR_OUTPUT_SIZE = RAW_SECTOR_SIZE - SECTOR_SYNC_SIZE;
   localparam int DATA_SECTOR_SIZE       = 2048;
   localparam int PREGAPSIZE             = 150;

   localparam int FRAMES_PER_SECOND      = 75;
   localparam int FRAMES_PER_MINUTE      = 75 * 60;
   localparam logic [7:0] LEAD_OUT_TRACK_NUMBER = 8'hAA;

   localparam int READSPEED1X            = 44100 * 'h300 / 75;
   localparam int READSPEED2X            = 44100 * 'h300 / 150;
   localparam int READSPEED4X            = 44100 * 'h300 / 300;
   localparam int READSPEED6X            = 44100 * 'h300 / 450;
   localparam int READSPEED8X            = 44100 * 'h300 / 600;

   // data fifo
   logic        FifoData_reset            = 1'b0;
   logic  [7:0] FifoData_Din              = '0;
   logic        FifoData_Wr               = 1'b0;
   logic  [7:0] FifoData_Dout;
   logic        FifoData_Rd;
   logic        FifoData_Empty;

   // cpu interface
   logic  [7:0] CDROM_STATUS;
   logic  [4:0] CDROM_IRQENA;
   logic  [4:0] CDROM_IRQFLAG;

   logic        beginCommand              = 1'b0;
   logic  [7:0] newCmd;
   logic  [7:0] nextCmd;

   logic  [4:0] pendingDriveIRQ;
   logic  [7:0] pendingDriveResponse;
   logic        ackPendingIRQ             = 1'b0;
   logic        ackPendingSector          = 1'b0;
   logic        ackRead_valid             = 1'b0;
   logic [13:0] irqTimeout                = '0;     // 0..10000

   logic        FifoParam_reset           = 1'b0;
   logic  [7:0] FifoParam_Din             = '0;
   logic        FifoParam_Wr              = 1'b0;
   logic        FifoParam_NearFull;
   logic  [7:0] FifoParam_Dout;
   logic        FifoParam_Rd              = 1'b0;
   logic        FifoParam_Empty;

   // command processing
   logic        cmd_busy                  = 1'b0;
   logic [16:0] cmd_delay;                          // 0..120000
   logic        cmdPending                = 1'b0;
   logic        handleCommand             = 1'b0;
   logic  [2:0] paramCount;                         // 0..6
   logic  [4:0] fifoParamCount;                     // 0..16
   logic        working                   = 1'b0;
   logic  [7:0] workCommand;
   logic [24:0] workDelay;                          // 0..33554431
   logic        cmdAck                    = 1'b0;
   logic        cmdIRQ                    = 1'b0;
   logic        driveAck                  = 1'b0;
   logic        getIDAck                  = 1'b0;
   logic        startMotorCMD             = 1'b0;
   logic        softReset                 = 1'b0;
   logic        ackPendingIRQNext         = 1'b0;
   logic        cmdResetXa                = 1'b0;
   logic        updatePhysicalPosition    = 1'b0;
   logic        muted;

   logic        setLocActive              = 1'b0;
   logic  [2:0] setLocReadStep;                     // 0..5
   logic  [7:0] setLocMinute;
   logic  [7:0] setLocSecond;
   logic  [7:0] setLocFrame;

   logic  [7:0] session;
   logic signed [7:0] fastForwardRate;

   logic  [1:0] setFilterReadStep;                  // 0..3
   logic  [7:0] XaFilterFile;
   logic  [7:0] XaFilterChannel;
   logic        ClearXACurrentSet;

   logic  [7:0] XaCurrentFile;
   logic  [7:0] XaCurrentChannel;
   logic        XaCurrentSet;

   logic  [4:0] lastreportCDDA;
   logic  [3:0] CDDA_outcnt;                        // 0..8

   logic        seekOnDiskCmd             = 1'b0;
   logic        setMode                   = 1'b0;
   logic  [7:0] newMode;
   logic        readSN                    = 1'b0;
   logic        play                      = 1'b0;
   logic        playTrack                 = 1'b0;
   logic        setSession                = 1'b0;
   logic        cmdStartMotor             = 1'b0;
   logic        cmdStop                   = 1'b0;
   logic        drive_stop                = 1'b0;
   logic        shell_close               = 1'b0;

   logic        errorResponseCmd_new      = 1'b0;
   logic  [7:0] errorResponseCmd_error;
   logic  [7:0] errorResponseCmd_reason;

   logic        errorResponseNext_new     = 1'b0;
   logic  [7:0] errorResponseNext_reason;

   logic        FifoResponse_reset        = 1'b0;
   logic  [7:0] FifoResponse_Din          = '0;
   logic        FifoResponse_Wr           = 1'b0;
   logic  [7:0] FifoResponse_Dout;
   logic        FifoResponse_Rd           = 1'b0;
   logic        FifoResponse_Empty;

   // drive
   localparam logic [3:0] DRIVE_IDLE                 = 4'd0;
   localparam logic [3:0] DRIVE_SEEKPHYSICAL         = 4'd1;
   localparam logic [3:0] DRIVE_SEEKLOGICAL          = 4'd2;
   localparam logic [3:0] DRIVE_SEEKIMPLICIT         = 4'd3;
   localparam logic [3:0] DRIVE_READING              = 4'd4;
   localparam logic [3:0] DRIVE_PLAYING              = 4'd5;
   localparam logic [3:0] DRIVE_SPEEDCHANGEORTOCREAD = 4'd6;
   localparam logic [3:0] DRIVE_SPINNINGUP           = 4'd7;
   localparam logic [3:0] DRIVE_CHANGESESSION        = 4'd8;
   localparam logic [3:0] DRIVE_OPENING              = 4'd9;

   logic  [3:0] driveState                = DRIVE_IDLE;

   logic  [7:0] internalStatus;
   logic  [7:0] internalStatus_1;
   logic  [7:0] modeReg;

   logic        driveBusy;
   logic [26:0] driveDelay;                         // 0..134217727
   logic [26:0] driveDelayNext;                     // 0..134217727
   logic [26:0] driveREADSPEED;                     // 0..134217727

   logic        allow_speedhack           = 1'b0;

   logic        handleDrive               = 1'b0;
   logic        startMotor                = 1'b0;
   logic        startMotorReset           = 1'b0;
   logic        ackDrive                  = 1'b0;
   logic        ackDriveEnd               = 1'b0;
   logic        seekOnDiskDrive           = 1'b0;
   logic        seekOnDiskPlay            = 1'b0;
   logic        ackRead                   = 1'b0;
   logic        calcSeekTime              = 1'b0;
   logic        addSeekTime               = 1'b0;
   logic        limitDelayTime            = 1'b0;
   logic        seekOverlap               = 1'b0;

   logic [18:0] currentLBA;                         // 0..524287
   logic [18:0] physicalLBA;
   // Head position for the seek start. The disc keeps turning: while the motor runs and the drive
   // is idle (paused / after a seek) the head goes on sector by sector inside the hold window of
   // the current track (the same window as the GetLocP position), one sector per sector time.
   // physicalLBA (GetLocP) is unchanged.
   logic [18:0] headLBA                   = '0;
   logic [26:0] headTick                  = '0;
   logic  [4:0] head_spt_q                = 5'd8;
   logic [18:0] seekStartLBA              = '0;
   logic [18:0] seekLBA;
   logic [18:0] playLBA;
   logic [18:0] diffLBA;
   logic  [7:0] seekTimeMul;                        // 0..137
   logic  [7:0] currentTrackBCD;
   logic  [7:0] nextTrack;

   logic        readAfterSeek             = 1'b0;
   logic        playAfterSeek             = 1'b0;
   logic        lastSectorHeaderValid     = 1'b0;

   logic        errorResponseDrive_new    = 1'b0;
   logic  [7:0] errorResponseDrive_error;
   logic  [7:0] errorResponseDrive_reason;

   // exchange with data part
   logic        readOnDisk                = 1'b0;
   logic        readOnDisk_buffer         = 1'b0;
   logic [18:0] readLBA;
   logic [18:0] readLBA_buffer;
   logic  [7:0] trackNumberBCD            = 8'h00;
   logic  [6:0] trackNumber;

   logic        copyData                  = 1'b0;
   logic        seekOK                    = 1'b1;
   logic        afterSeek                 = 1'b0;
   logic        startReading              = 1'b0;
   logic        startPlaying              = 1'b0;
   logic        processDataSector         = 1'b0;
   logic        processCDDASector         = 1'b0;
   logic        processSeekHeader         = 1'b0;
   logic        clearSectorBuffers        = 1'b0;
   logic  [2:0] writeSectorPointer        = '0;
   logic  [2:0] readSectorPointer         = '0;
   logic        firstSectorPending        = 1'b0;

   localparam logic [2:0] PHYSICALUPDATE_IDLE           = 3'd0;
   localparam logic [2:0] PHYSICALUPDATE_START          = 3'd1;
   localparam logic [2:0] PHYSICALUPDATE_CHECK          = 3'd2;
   localparam logic [2:0] PHYSICALUPDATE_CALC1          = 3'd3;
   localparam logic [2:0] PHYSICALUPDATE_CALC2          = 3'd4;
   localparam logic [2:0] PHYSICALUPDATE_CALCDONE       = 3'd5;
   localparam logic [2:0] PHYSICALUPDATE_READSUBCHANNEL = 3'd6;

   logic  [2:0] physicalUpdateState       = PHYSICALUPDATE_IDLE;

   logic [18:0] phy_base;
   logic  [4:0] phy_oldOffset;                      // 0..31
   logic  [4:0] phy_newOffset;                      // 0..31
   logic  [4:0] phy_spt                   = 5'd8;   // 8..22
   logic [23:0] pause_rotation_ticks      = '0;     // one disc rotation in ticks

   // sector fetch
   localparam logic [2:0] SFETCH_IDLE    = 3'd0;
   localparam logic [2:0] SFETCH_DELAY   = 3'd1;
   localparam logic [2:0] SFETCH_START   = 3'd2;
   localparam logic [2:0] SFETCH_HPSACK  = 3'd3;
   localparam logic [2:0] SFETCH_HPSWORD = 3'd4;
   localparam logic [2:0] SFETCH_HPSDATA = 3'd5;

   logic  [2:0] sectorFetchState          = SFETCH_IDLE;

   logic  [9:0] sectorBuffer_addrA        = '0;
   logic [31:0] sectorBuffer_DataA        = '0;
   logic        sectorBuffer_wrenA;
   logic  [9:0] sectorBuffer_addrB;
   logic [31:0] sectorBuffer_DataB;

   logic signed [19:0] positionInIndex;             // -524288..524287
   logic [18:0] lastReadSector;
   logic [18:0] subchannelSector;
   logic  [9:0] fetchCount;                         // 0..588
   logic  [3:0] fetchDelay;                         // 0..15

   logic [23:0] slow_timeout              = '0;
   logic        slow_block                = 1'b0;

   logic signed [15:0] peakvolumeL;
   logic signed [15:0] peakvolumeR;

   // read subchannel
   localparam logic [1:0] SSUB_IDLE       = 2'd0;
   localparam logic [1:0] SSUB_START      = 2'd1;
   localparam logic [1:0] SSUB_CALCPOS    = 2'd2;
   localparam logic [1:0] SSUB_CALCSECTOR = 2'd3;

   logic  [1:0] readSubchannelState       = SSUB_IDLE;

   logic        readSubchannel            = 1'b0;
   logic        triggerUpdateSubchannel   = 1'b0;
   logic        UpdateSubchannel          = 1'b0;
   logic        UpdateSubchannelDone      = 1'b0;
   logic [18:0] subchannelLBAwork;
   logic  [3:0] sub_SecondsHigh;
   logic  [3:0] sub_SecondsLow;
   logic  [3:0] sub_MinutesHigh;
   logic  [3:0] sub_MinutesLow;

   // sector process
   localparam logic [3:0] SPROC_IDLE              = 4'd0;
   localparam logic [3:0] SPROC_SEEKREADHEADER    = 4'd1;
   localparam logic [3:0] SPROC_SEEKREADSUBHEADER = 4'd2;
   localparam logic [3:0] SPROC_READHEADER        = 4'd3;
   localparam logic [3:0] SPROC_READSUBHEADER     = 4'd4;
   localparam logic [3:0] SPROC_START             = 4'd5;
   localparam logic [3:0] SPROC_FIRST             = 4'd6;
   localparam logic [3:0] SPROC_DATA              = 4'd7;
   localparam logic [3:0] SPROC_XA_FIRST          = 4'd8;
   localparam logic [3:0] SPROC_XA                = 4'd9;
   localparam logic [3:0] SPROC_CDDAFIRST         = 4'd10;
   localparam logic [3:0] SPROC_CDDA              = 4'd11;

   logic  [3:0] sectorProcessState        = SPROC_IDLE;

   logic  [9:0] sectorBufferSizes [0:7];            // 0..588

   logic        sectorBufferFilled        = 1'b0;

   logic [12:0] sectorBuffers_addrA       = '0;
   logic [31:0] sectorBuffers_DataA       = '0;
   logic        sectorBuffers_wrenA;
   logic [12:0] sectorBuffers_addrB;
   logic [31:0] sectorBuffers_DataB;

   logic  [9:0] procCount;                          // 0..588
   logic  [9:0] procSize;                           // 0..588
   logic  [9:0] procReadAddr;                       // 0..588
   logic [31:0] header;
   logic [31:0] subheader;
   logic        headerIsData;
   logic        headerDataCheck;
   logic        headerDataSector;

   logic  [7:0] subdata     [0:11];
   logic  [7:0] nextSubdata [0:11];

   logic  [9:0] XA_addr;                            // 0..587
   logic [31:0] XA_data;
   logic        XA_write                  = 1'b0;
   logic        XA_start                  = 1'b0;
   logic        XA_reset;
   logic        XA_EOF;
   logic        xa_muted;
   logic        Xa_playing;
   logic signed [15:0] cdaudio_left;
   logic signed [15:0] cdaudio_right;

   logic        CDDA_write;
   logic [31:0] CDDA_data;

   // copy data
   localparam logic [1:0] COPY_IDLE  = 2'd0;
   localparam logic [1:0] COPY_FIRST = 2'd1;
   localparam logic [1:0] COPY_DATA  = 2'd2;

   logic  [1:0] copyState                 = COPY_IDLE;

   logic  [9:0] copyCount;                          // 0..588
   logic  [1:0] copyByteCnt;                        // 0..3
   logic  [9:0] copySize;                           // 0..588
   logic  [9:0] copyReadAddr;                       // 0..588

   logic  [2:0] copySectorPointer         = '0;
   logic        ackRead_data              = 1'b0;

   // cd audio volume
   logic  [7:0] cdvol_next00              = '0;
   logic  [7:0] cdvol_next01              = '0;
   logic  [7:0] cdvol_next10              = '0;
   logic  [7:0] cdvol_next11              = '0;
   logic  [7:0] cdvol_00                  = '0;
   logic  [7:0] cdvol_01                  = '0;
   logic  [7:0] cdvol_10                  = '0;
   logic  [7:0] cdvol_11                  = '0;

   logic  [2:0] cd_volume_step;                     // 0..7
   logic signed [16:0] soundmulresult     = '0;
   logic signed [15:0] soundmul1          = '0;
   logic         [7:0] soundmul2          = '0;
   logic signed [17:0] soundsum           = '0;

   // track infos
   logic  [7:0] trackcountBCD;
   logic  [7:0] totalSecondsBCD;
   logic  [7:0] totalMinutesBCD;

   logic  [6:0] trackInfo_addrA           = '0;
   logic [54:0] trackInfo_DataA           = '0;
   logic [54:0] trackInfo_DataOutA;
   logic        trackInfo_wrenA;
   logic  [6:0] trackInfo_addrB           = '0;
   logic [54:0] trackInfo_DataOutB;

   logic [18:0] startLBA;
   logic [18:0] endLBA;
   logic  [7:0] minutesBCD;
   logic  [7:0] secondsBCD;
   logic        isAudio;

   logic        isAudioCD                 = 1'b0;
   logic [15:0] libcryptKey;

   localparam logic [1:0] TRACKSEARCH_IDLE  = 2'd0;
   localparam logic [1:0] TRACKSEARCH_READ  = 2'd1;
   localparam logic [1:0] TRACKSEARCH_CHECK = 2'd2;

   logic  [1:0] trackSearchState          = TRACKSEARCH_IDLE;

   logic [25:0] newCDCounter;                       // ~2seconds
   logic        newCD                     = 1'b0;
   logic        newCD_1                   = 1'b0;

   // savestates
   logic [127:0][31:0] ss_in = '0;
   logic        [31:0] ss_out [0:127];

   logic        SS_rden_sectorbuffer;
   logic        SS_rden_sectorbuffers;

   logic  [2:0] ss_idle_timeout;                    // 0..7

   logic [23:0] ss_timeout;

   // PSX mech sectors-per-track table (based on DuckStation / rama measurements)
   function automatic int getSectorsPerTrack(input int lba);
      int mm;
      mm = lba / FRAMES_PER_MINUTE;
      if      (mm == 0)  return 8;
      else if (mm <= 4)  return 9;
      else if (mm <= 7)  return 10;
      else if (mm <= 11) return 11;
      else if (mm <= 16) return 12;
      else if (mm <= 23) return 13;
      else if (mm <= 27) return 14;
      else if (mm <= 32) return 15;
      else if (mm <= 39) return 16;
      else if (mm <= 44) return 17;
      else if (mm <= 52) return 18;
      else if (mm <= 60) return 19;
      else if (mm <= 67) return 20;
      else if (mm <= 74) return 21;
      else               return 22;
   endfunction

   // same table as getSectorsPerTrack, by LBA compares (minute m starts at m * 4500)
   function automatic logic [4:0] sptOfLBA(input logic [18:0] lba);
      if      (lba <  19'd4500)   return 5'd8;
      else if (lba <  19'd22500)  return 5'd9;
      else if (lba <  19'd36000)  return 5'd10;
      else if (lba <  19'd54000)  return 5'd11;
      else if (lba <  19'd76500)  return 5'd12;
      else if (lba <  19'd108000) return 5'd13;
      else if (lba <  19'd126000) return 5'd14;
      else if (lba <  19'd148500) return 5'd15;
      else if (lba <  19'd180000) return 5'd16;
      else if (lba <  19'd202500) return 5'd17;
      else if (lba <  19'd238500) return 5'd18;
      else if (lba <  19'd274500) return 5'd19;
      else if (lba <  19'd306000) return 5'd20;
      else if (lba <  19'd337500) return 5'd21;
      else                        return 5'd22;
   endfunction

   // Seek timing based on measurements from real PlayStation hardware (SCPH-5501).
   function automatic logic [7:0] getMeasuredSeekTimeMul(input logic [18:0] distance, input logic doubleSpeed);
      logic [7:0] mul;
      if (doubleSpeed) begin
         if      (distance < 19'd32)     mul = 8'd23;
         else if (distance < 19'd128)    mul = 8'd12;
         else if (distance < 19'd512)    mul = 8'd14;
         else if (distance < 19'd2048)   mul = 8'd21;
         else if (distance < 19'd4096)   mul = 8'd22 + 8'(distance >> 8);
         else if (distance < 19'd8192)   mul = 8'd30 + 8'(distance >> 9);
         else if (distance < 19'd16384)  mul = 8'd46;
         else if (distance < 19'd32768)  mul = 8'd43;
         else if (distance < 19'd131072) mul = 8'd27 + 8'(distance >> 11);
         else                         mul = 8'd59 + 8'(distance >> 12);
      end else begin
         if      (distance < 19'd32)     mul = 8'd23;
         else if (distance < 19'd128)    mul = 8'd22;
         else if (distance < 19'd512)    mul = 8'd16;
         else if (distance < 19'd2048)   mul = 8'd17;
         else if (distance < 19'd4500)   mul = 8'd3 + 8'(distance >> 7);
         else if (distance < 19'd8192)   mul = 8'd37;
         else if (distance < 19'd16384)  mul = 8'd33;
         else if (distance < 19'd32768)  mul = 8'd27;
         else if (distance < 19'd65536)  mul = 8'd31 + 8'(distance >> 13);
         else if (distance < 19'd86016)  mul = 8'd38;
         else                         mul = 8'd17 + 8'(distance >> 12);
      end

      if (mul > 8'd137) return 8'd137;
      return mul;
   endfunction

   assign fullyIdle = (!cmd_busy && !working && !driveBusy && sectorFetchState == SFETCH_IDLE && sectorProcessState == SPROC_IDLE && copyState == COPY_IDLE);

   SyncFifoFallThrough #(
      .SIZE              (4096),
      .DATAWIDTH         (8),
      .NEARFULLDISTANCE  (16),
      .NEAREMPTYDISTANCE (0)
   ) ififoData (
      .clk       (clk1x),
      .reset     (FifoData_reset),

      .Din       (FifoData_Din),
      .Wr        (FifoData_Wr),
      .Full      (),
      .NearFull  (),

      .Dout      (FifoData_Dout),
      .Rd        (FifoData_Rd),
      .Empty     (FifoData_Empty),
      .NearEmpty ()
   );

   assign FifoData_Rd   = (!FifoData_Empty && bus_read && bus_addr[3:0] == 4'b0010) ? ce :
                          (!FifoData_Empty && dma_read)                              ? ce :
                                                                                       1'b0;

   assign dma_readdata  = !FifoData_Empty ? FifoData_Dout : 8'h00;
   assign dma_readvalid = !FifoData_Empty;

   assign LBAdisplay    = 20'(currentLBA);

   // cpu interface
   always_ff @(posedge clk1x) begin

      FifoData_reset  <= 1'b0;
      FifoResponse_Rd <= 1'b0;
      FifoParam_Wr    <= 1'b0;

      if (reset) begin

         FifoData_reset  <= 1'b1;

         irqTimeout      <= '0;

         CDROM_STATUS    <= ss_in[21][7:0];   // x"18";
         CDROM_IRQENA    <= ss_in[21][12:8];  // (others => '0');
         CDROM_IRQFLAG   <= ss_in[21][20:16]; // (others => '0');
         pendingDriveIRQ <= ss_in[13][28:24]; // (others => '0');
         xa_muted        <= ss_in[22][17];    // '0';

         cdvol_next00    <= ss_in[23][7:0];   // x"80"
         cdvol_next01    <= ss_in[23][15:8];  // x"00"
         cdvol_next10    <= ss_in[23][23:16]; // x"00"
         cdvol_next11    <= ss_in[23][31:24]; // x"80"
         cdvol_00        <= ss_in[24][7:0];   // x"80"
         cdvol_01        <= ss_in[24][15:8];  // x"00"
         cdvol_10        <= ss_in[24][23:16]; // x"00"
         cdvol_11        <= ss_in[24][31:24]; // x"80"

      end else if (ce) begin

         beginCommand     <= 1'b0;
         irqOut           <= 1'b0;
         ackRead_valid    <= 1'b0;
         ackPendingIRQ    <= 1'b0;
         ackPendingSector <= 1'b0;
         copyData         <= 1'b0;


         CDROM_STATUS[2] <= 1'b0;                 // ADPBUSY XA-ADPCM fifo empty  (0=Empty) ;set when playing XA-ADPCM sound -> not used in duckstation
         CDROM_STATUS[3] <= FifoParam_Empty;      // PRMEMPT Parameter fifo empty (1=Empty) ;triggered before writing 1st byte
         CDROM_STATUS[4] <= ~FifoParam_NearFull;  // PRMWRDY Parameter fifo full  (0=Full)  ;triggered after writing 16 bytes
         CDROM_STATUS[5] <= ~FifoResponse_Empty;  // RSLRRDY Response fifo empty  (0=Empty) ;triggered after reading LAST byte
         CDROM_STATUS[6] <= ~FifoData_Empty;      // DRQSTS  Data fifo empty      (0=Empty) ;triggered after reading LAST byte
         CDROM_STATUS[7] <= cmdPending;           // BUSYSTS Command/parameter transmission busy  (1=Busy)

         if (bus_write) begin

            if (bus_addr == 4'h0) begin
               CDROM_STATUS[1:0] <= bus_dataWrite[1:0];
            end else begin
               case (CDROM_STATUS[1:0])
                  2'b00: begin
                     case (bus_addr)
                        4'h1: begin
                           beginCommand <= 1'b1;
                           newCmd       <= bus_dataWrite;
                        end

                        4'h2: begin
                           //todo: if (fifoParam.size() == 16) fifoParam.pop_front();
                           FifoParam_Wr  <= 1'b1;
                           FifoParam_Din <= bus_dataWrite;
                        end

                        4'h3: begin
                           if (bus_dataWrite[7]) begin
                              if (FifoData_Empty) begin

                                 if (!firstSectorPending)
                                    copyData <= 1'b1;

                              end
                           end else begin
                              FifoData_reset <= 1'b1;
                           end
                        end
                        default: ;
                     endcase
                  end

                  2'b01: begin
                     case (bus_addr)
                        4'h1: ; // sound map write -> do nothing
                        4'h2: begin
                           CDROM_IRQENA <= bus_dataWrite[4:0];
                        end

                        4'h3: begin
                           CDROM_IRQFLAG <= CDROM_IRQFLAG & ~bus_dataWrite[4:0];
                           if (bus_dataWrite[6]) begin
                              //todo: clear param fifo
                           end
                        end

                        default: ;
                     endcase
                  end

                  2'b10: begin
                     case (bus_addr)
                        4'h1: ; // sound map coding info write -> do nothing
                        4'h2: cdvol_next00 <= bus_dataWrite;
                        4'h3: cdvol_next01 <= bus_dataWrite;
                        default: ;
                     endcase
                  end

                  2'b11: begin
                     case (bus_addr)
                        4'h1: cdvol_next11 <= bus_dataWrite;
                        4'h2: cdvol_next10 <= bus_dataWrite;
                        4'h3: begin
                           if (bus_dataWrite[5]) begin
                              cdvol_00 <= cdvol_next00;
                              cdvol_01 <= cdvol_next01;
                              cdvol_10 <= cdvol_next10;
                              cdvol_11 <= cdvol_next11;
                           end
                           xa_muted <= bus_dataWrite[0];
                        end
                        default: ;
                     endcase
                  end
               endcase
            end

         end // end bus write

         if (bus_read) begin
            bus_dataRead <= '0;
            case (bus_addr)
               4'h0: begin
                  bus_dataRead <= CDROM_STATUS;
               end

               4'h1: begin
                  if (FifoResponse_Empty) begin
                     bus_dataRead    <= '0;
                  end else begin
                     bus_dataRead    <= FifoResponse_Dout;
                     FifoResponse_Rd <= 1'b1;
                  end
               end

               4'h2: begin
                  if (!FifoData_Empty)
                     bus_dataRead <= FifoData_Dout;
                  else
                     bus_dataRead <= '0;
               end

               4'h3: begin
                  if (CDROM_STATUS[0])
                     bus_dataRead <= {3'b111, CDROM_IRQFLAG};
                  else
                     bus_dataRead <= {3'b111, CDROM_IRQENA};
               end

               default: ;
            endcase
         end

         if (CDROM_IRQFLAG != 5'b00000) begin
            irqTimeout <= '0;
         end else if (irqTimeout < 14'd10000) begin
            irqTimeout <= irqTimeout + 14'd1;
         end else if (pendingDriveIRQ != 5'b00000 && !ackPendingIRQ && !ackPendingIRQNext) begin
            ackPendingIRQ <= 1'b1;
            if (pendingDriveIRQ == 5'b00001)
               ackPendingSector <= 1'b1;
         end

         if (cmdAck || cmdIRQ) begin
            CDROM_IRQFLAG <= 5'b00011;
            if (CDROM_IRQENA[1:0] != 2'b00)
               irqOut <= 1'b1;
         end

         if (driveAck || ackDrive) begin
            if (CDROM_IRQFLAG != 5'b00000) begin
               pendingDriveIRQ      <= 5'b00010;
               pendingDriveResponse <= internalStatus;
            end else begin
               CDROM_IRQFLAG <= 5'b00010;
               if (CDROM_IRQENA[1])
                  irqOut <= 1'b1;
            end
         end

         if (ackDriveEnd) begin
            if (CDROM_IRQFLAG != 5'b00000) begin
               pendingDriveIRQ      <= 5'b00100;
               pendingDriveResponse <= internalStatus_1;
            end else begin
               CDROM_IRQFLAG <= 5'b00100;
               if (CDROM_IRQENA[2])
                  irqOut <= 1'b1;
            end
         end

         // INT1 (Data Ready)
         // INT1 is always queued via pendingDriveIRQ to preserve hardware-like delay
         // and avoid INT1/INT3 race conditions (Burger Burger, Jikkyō '95),
         // while still guaranteeing delivery (Crime Crackers, Parodius).
         if (ackRead || ackRead_data) begin
            if (pendingDriveIRQ != 5'b00001) begin
               pendingDriveIRQ      <= 5'b00001;
               pendingDriveResponse <= internalStatus;
            end
         end

         if (ackPendingIRQNext) begin
            CDROM_IRQFLAG   <= pendingDriveIRQ;
            pendingDriveIRQ <= '0;
            if ((CDROM_IRQENA & pendingDriveIRQ) != 5'b00000)
               irqOut <= 1'b1;
         end

         if (getIDAck && (!hasCD || isAudioCD)) begin // no async here, working will halt in case irq is still pending
            CDROM_IRQFLAG <= 5'b00101;
            if (CDROM_IRQENA[0] || CDROM_IRQENA[2])
               irqOut <= 1'b1;
         end
         if (getIDAck && (hasCD && !isAudioCD)) begin // no async here, working will halt in case irq is still pending
            CDROM_IRQFLAG <= 5'b00010;
            if (CDROM_IRQENA[1])
               irqOut <= 1'b1;
         end

         if (errorResponseNext_new) begin
            CDROM_IRQFLAG   <= 5'b00101;
            pendingDriveIRQ <= '0;
            if (CDROM_IRQENA[2] || CDROM_IRQENA[0])
               irqOut <= 1'b1;
         end

         if (CDDA_outcnt == 4'd8) begin
            CDROM_IRQFLAG <= 5'b00001;
            if (CDROM_IRQENA[0])
               irqOut <= 1'b1;
         end

         if (softReset)
            FifoData_reset <= 1'b1;

      end // ce
   end

   SyncFifoFallThrough #(
      .SIZE              (32),
      .DATAWIDTH         (8),
      .NEARFULLDISTANCE  (16),
      .NEAREMPTYDISTANCE (0)
   ) ififoParam (
      .clk       (clk1x),
      .reset     (FifoParam_reset),

      .Din       (FifoParam_Din),
      .Wr        (FifoParam_Wr),
      .Full      (),
      .NearFull  (FifoParam_NearFull),

      .Dout      (FifoParam_Dout),
      .Rd        (FifoParam_Rd),
      .Empty     (FifoParam_Empty),
      .NearEmpty ()
   );

   // command processing
   logic  [2:0] paramCountNew;
   logic        applyNewcommand;
   logic [26:0] pause_elapsed_v;
   logic [26:0] pause_target_v;

   always @(posedge clk1x) begin

      FifoResponse_reset <= 1'b0;
      FifoResponse_Wr    <= 1'b0;
      FifoParam_Rd       <= 1'b0;
      FifoParam_reset    <= 1'b0;

      cmdResetXa         <= 1'b0;

      if (reset) begin

         FifoParam_reset    <= 1'b1;
         FifoResponse_reset <= 1'b1;
         cmdPending         <= ss_in[18][1];      // '0'
         cmd_busy           <= ss_in[18][0];      // '0'
         cmd_delay          <= ss_in[12][16:0];   // 0
         nextCmd            <= ss_in[13][23:16];  // '0';
         fifoParamCount     <= '0;
         working            <= ss_in[18][2];      // '0'
         workDelay          <= 25'(ss_in[0]);     // 0
         workCommand        <= ss_in[14][15:8];

         muted              <= ss_in[18][7];      // '0'

         setLocActive       <= ss_in[18][3];      // '0'
         setLocMinute       <= ss_in[14][23:16];
         setLocSecond       <= ss_in[14][31:24];
         setLocFrame        <= ss_in[15][7:0];

         session            <= ss_in[17][7:0];    // 0
         fastForwardRate    <= ss_in[15][23:16];  // 0

         XaFilterFile       <= ss_in[16][23:16];
         XaFilterChannel    <= ss_in[16][31:24];

         lastreportCDDA     <= ss_in[25][20:16];  // x"1F";
         CDDA_outcnt        <= 4'd0;

      end else if (ce) begin

         handleCommand          <= 1'b0;
         cmdAck                 <= 1'b0;
         cmdIRQ                 <= 1'b0;
         driveAck               <= 1'b0;
         getIDAck               <= 1'b0;
         softReset              <= 1'b0;
         seekOnDiskCmd          <= 1'b0;
         setMode                <= 1'b0;
         readSN                 <= 1'b0;
         play                   <= 1'b0;
         setSession             <= 1'b0;
         cmdStartMotor          <= 1'b0;
         cmdStop                <= 1'b0;
         drive_stop             <= 1'b0;
         startMotorCMD          <= 1'b0;
         shell_close            <= 1'b0;
         errorResponseCmd_new   <= 1'b0;
         errorResponseNext_new  <= 1'b0;
         ClearXACurrentSet      <= 1'b0;
         updatePhysicalPosition <= 1'b0;

         // receive new command request or decrease wait timer on pending command
         if (beginCommand) begin

            case (newCmd)
               8'h02:   paramCountNew = 3'd3; //Setloc
               8'h0D:   paramCountNew = 3'd2; //SetFilter
               8'h0E:   paramCountNew = 3'd1; //Setmode
               8'h12:   paramCountNew = 3'd1; //SetSession
               8'h14:   paramCountNew = 3'd1; //GetTD
               8'h19:   paramCountNew = 3'd1; //Test
               8'h1D:   paramCountNew = 3'd2; //GetQ
               8'h1F:   paramCountNew = 3'd6; //VideoCD
               default: paramCountNew = 3'd0;
            endcase

            // if a second command is executed when a first is still pending depends on which commands they are according to duckstation
            // so we use the heuristic from duckstation and extend it by the exceptions that don't work in duckstation
            // until a better solution is found
            applyNewcommand = 1'b1;

            if (cmdPending) begin
               if (newCmd == 8'h0E && nextCmd == 8'h02) applyNewcommand = 1'b0; // happens in "reel fishing" startup -> ignore second command
            end

            if (applyNewcommand) begin

               if (cmdPending && paramCount > paramCountNew)
                  FifoParam_reset <= 1'b1;

               working <= 1'b0; // second response from reset will interfere with command (e.g. wipeout xl)

               cmdPending <= 1'b1;
               cmd_busy   <= 1'b1;
               if (driveState == DRIVE_OPENING)
                  cmd_delay <= 17'(15000 - 2);
               else
                  cmd_delay <= 17'(25000 - 2);
               if (newCmd == 8'h1C) // init
                  cmd_delay <= 17'(120000 - 2);

               nextCmd    <= newCmd;
               paramCount <= paramCountNew;

               if (driveState == DRIVE_IDLE && internalStatus[1] && newCmd == 8'h11)
                  updatePhysicalPosition <= 1'b1;

            end

         end else if (cmd_busy) begin
            if (CDROM_IRQFLAG != 5'b00000 || dma_read) begin
               if (cmd_delay < 17'd8192)
                  cmd_delay <= 17'd8192;
            end else begin
               if (cmd_delay > 17'd0) begin
                  if (cmd_delay < 17'd16 || ((!driveBusy || driveDelay > 27'd100) && (!working || workDelay > 25'd100)))
                     cmd_delay <= cmd_delay - 17'd1;
               end else begin
                  handleCommand <= 1'b1;
                  cmd_busy      <= 1'b0;
               end
            end
         end

         // command processing time is up -> handle it
         if (handleCommand) begin
            if (fifoParamCount < 5'(paramCount)) begin
               errorResponseCmd_new    <= 1'b1;
               errorResponseCmd_error  <= 8'h01;
               errorResponseCmd_reason <= 8'h20;
               cmdPending              <= 1'b0;
               FifoParam_reset         <= 1'b1;
            end else begin

               if (!FifoResponse_Empty && nextCmd != 8'h0F && nextCmd != 8'h10 && nextCmd != 8'h11 && nextCmd != 8'h13 && nextCmd != 8'h14 && nextCmd != 8'h19)
                  FifoResponse_reset <= 1'b1;

               if (nextCmd != 8'h02 && nextCmd != 8'h0D)
                  FifoParam_reset <= 1'b1;

               case (nextCmd)
                  8'h00: begin // Sync
                     errorResponseCmd_new    <= 1'b1;
                     errorResponseCmd_error  <= 8'h01;
                     errorResponseCmd_reason <= 8'h40;
                     cmdPending <= 1'b0;
                  end

                  8'h01: begin // Getstat
                     cmdAck     <= 1'b1;
                     cmdPending <= 1'b0;
                     if (hasCD && driveState != DRIVE_OPENING)
                        shell_close <= 1'b1;
                  end

                  8'h02: begin // Setloc
                     setLocReadStep <= 3'd5;
                     setLocActive   <= 1'b1;
                     cmdAck         <= 1'b1;
                     cmdPending     <= 1'b0;
                  end

                  8'h03: begin // play
                     cmdPending <= 1'b0;
                     if (!hasCD) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h80;
                     end else begin

                        playTrack <= 1'b0;
                        nextTrack <= 8'h00;
                        if (!FifoParam_Empty) begin
                           playLBA   <= 19'(trackInfo_DataOutA[18:0] + PREGAPSIZE);
                           playTrack <= 1'b1;
                           nextTrack <= FifoParam_Dout;
                        end

                        cmdAck          <= 1'b1;
                        fastForwardRate <= '0;

                        if ((FifoParam_Empty || FifoParam_Dout == 8'h00) && (!setLocActive || seekLBA == lastReadSector) && (driveState == DRIVE_PLAYING || ((driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL || driveState == DRIVE_SEEKIMPLICIT) && playAfterSeek))) begin
                           playLBA <= currentLBA;
                        end else begin
                           play           <= 1'b1;
                           lastreportCDDA <= '1;
                           if (FifoParam_Empty || FifoParam_Dout == 8'h00)
                              playLBA <= currentLBA;
                        end
                     end
                  end

                  8'h04: begin // forward
                     if (driveState != DRIVE_PLAYING) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h80;
                     end else begin
                        if (fastForwardRate < 0)
                           fastForwardRate <= 8'sd4;
                        else if (fastForwardRate < 12)
                           fastForwardRate <= fastForwardRate + 8'sd4;
                        cmdAck     <= 1'b1;
                        cmdPending <= 1'b0;
                     end
                  end

                  8'h05: begin // backward
                     if (driveState != DRIVE_PLAYING) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h80;
                     end else begin
                        if (fastForwardRate > 0)
                           fastForwardRate <= -8'sd4;
                        else if (fastForwardRate > -12)
                           fastForwardRate <= fastForwardRate - 8'sd4;
                        cmdAck     <= 1'b1;
                        cmdPending <= 1'b0;
                     end
                  end

                  //when "06" => readN at readS 0x1B

                  8'h07: begin // MotorOn
                     cmdPending <= 1'b0;
                     if (internalStatus[1]) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h20;
                     end else begin
                        cmdAck <= 1'b1;
                        if (!working) begin
                           working     <= 1'b1;
                           workDelay   <= 25'(400000 - 2);
                           workCommand <= nextCmd;
                           if (hasCD)
                              cmdStartMotor <= 1'b1;
                        end
                     end
                  end

                  8'h08: begin // Stop
                     cmdAck     <= 1'b1;
                     cmdPending <= 1'b0;
                     if (internalStatus[1]) begin
                        if (modeReg[7])
                           workDelay <= 25'(25000000 - 2);
                        else
                           workDelay <= 25'(13000000 - 2);
                     end else begin
                        workDelay <= 25'(7000 - 2);
                     end
                     working     <= 1'b1;
                     workCommand <= nextCmd;
                     cmdStop     <= 1'b1;
                  end

                  8'h09: begin // pause
                     // Reject pause while seeking (SeekL/SeekP) or while reading/playing before the first sector has been processed (verified on real hardware).
                     if (driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL ||
                         ((driveState == DRIVE_READING || driveState == DRIVE_PLAYING) && internalStatus[6])) begin
                        cmdPending              <= 1'b0;
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01; // STAT_ERROR
                        errorResponseCmd_reason <= 8'h80; // NOT_READY
                     end else begin
                        cmdAck      <= 1'b1;
                        cmdPending  <= 1'b0;
                        working     <= 1'b1;
                        workDelay   <= 25'(7000 - 2);
                        workCommand <= nextCmd;
                        cmdResetXa  <= 1'b1;

                        // Pause waits one disc rotation back to the hold position
                        if (driveState == DRIVE_READING || driveState == DRIVE_PLAYING) begin
                           // ticks already elapsed in the current sector
                           if (driveDelayNext > driveDelay)
                              pause_elapsed_v = driveDelayNext - driveDelay;
                           else
                              pause_elapsed_v = '0;

                           // data mode: 2 sectors less, holding is based on subq
                           if (driveState == DRIVE_READING)
                              pause_target_v = 27'(pause_rotation_ticks) - 27'({driveREADSPEED, 1'b0});
                           else
                              pause_target_v = 27'(pause_rotation_ticks);

                           if (pause_target_v > pause_elapsed_v)
                              pause_target_v = pause_target_v - pause_elapsed_v;
                           else
                              pause_target_v = '0;

                           // minimum Pause time, values from psx spx doc.
                           if (modeReg[7]) begin
                              if (pause_target_v < 27'd1066874)
                                 workDelay <= 25'd1066874;
                              else
                                 workDelay <= 25'(pause_target_v);
                           end else begin
                              if (pause_target_v < 27'd2157295)
                                 workDelay <= 25'd2157295;
                              else
                                 workDelay <= 25'(pause_target_v);
                           end
                        end

                        drive_stop <= 1'b1;
                     end
                  end

                  8'h0A: begin // reset
                     if (working && workCommand == 8'h0A) begin
                        cmdPending <= 1'b0;
                     end else begin
                        //todo
                        //if (driveState == DRIVESTATE::SEEKLOGICAL || driveState == DRIVESTATE::SEEKPHYSICAL || driveState == DRIVESTATE::SEEKIMPLICIT)
                        //{
                        //   updatePositionWhileSeeking();
                        //}
                        cmdAck      <= 1'b1;
                        softReset   <= 1'b1;
                        working     <= 1'b1;
                        // cannot ignore old workdelay, otherwise reset after pause is too fast(e.g. GTA PAL)
                        // increased 399999->3999999 (~12ms->~118ms, = DuckStation INIT_TICKS) to fix Virtual Pool 3 and the logo intro in Disruptor
                        workDelay   <= workDelay + 25'd3999999;
                        workCommand <= nextCmd;
                        // call here second time, so response has new values after reset?
                        cmd_delay   <= 17'(24999 - 2);
                        cmd_busy    <= 1'b1;
                     end
                  end

                  8'h0B: begin // mute
                     muted      <= 1'b1;
                     cmdAck     <= 1'b1;
                     cmdPending <= 1'b0;
                  end

                  8'h0C: begin // demute
                     muted      <= 1'b0;
                     cmdAck     <= 1'b1;
                     cmdPending <= 1'b0;
                  end

                  8'h0D: begin // setfilter
                     setFilterReadStep <= 2'd3;
                     ClearXACurrentSet <= 1'b1;
                     cmdAck            <= 1'b1;
                     cmdPending        <= 1'b0;
                  end

                  8'h0E: begin // setmode
                     setMode    <= 1'b1;
                     newMode    <= FifoParam_Dout;
                     cmdAck     <= 1'b1;
                     cmdPending <= 1'b0;
                  end

                  8'h0F: begin // getparam
                     cmdPending <= 1'b0;
                     cmdIRQ     <= 1'b1;
                  end

                  8'h10: begin // GetLocL
                     cmdPending <= 1'b0;
                     if (!lastSectorHeaderValid) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h80;
                     end else begin
                        // todo: update position?
                        cmdIRQ <= 1'b1;
                     end
                  end

                  8'h11: begin // GetLocP
                     cmdPending <= 1'b0;
                     if (!hasCD) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h80;
                     end else begin
                        // todo: update position?
                        cmdIRQ <= 1'b1;
                     end
                  end

                  8'h12: begin // SetSession
                     cmdPending <= 1'b0;
                     if (!hasCD || driveState == DRIVE_READING || driveState == DRIVE_PLAYING) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h80;
                     end else begin
                        session    <= FifoParam_Dout;
                        setSession <= 1'b1;
                        cmdAck     <= 1'b1;
                     end
                  end

                  8'h13: begin // GetTN
                     cmdPending <= 1'b0;
                     if (!hasCD) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h80;
                     end else begin
                        cmdIRQ <= 1'b1;
                     end
                  end

                  8'h14: begin // GetTD
                     cmdPending <= 1'b0;
                     if (!hasCD) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h80;
                     end else if (FifoParam_Dout > trackcountBCD) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h10;
                     end else begin
                        cmdIRQ <= 1'b1;
                     end
                  end

                  8'h15, 8'h16: begin // SeekL/SeekP
                     //todo: if seeking, update position?
                     cmdAck        <= 1'b1;
                     cmdPending    <= 1'b0;
                     seekOnDiskCmd <= 1'b1;
                     setLocActive  <= 1'b0;
                     cmdResetXa    <= 1'b1;
                  end

                  8'h17, 8'h18: begin // SetClock/GetClock
                     cmdPending <= 1'b0;
                     errorResponseCmd_new    <= 1'b1;
                     errorResponseCmd_error  <= 8'h01;
                     errorResponseCmd_reason <= 8'h40;
                  end

                  8'h19: begin // test
                     cmdPending <= 1'b0;
                     if (FifoParam_Dout == 8'h04 || FifoParam_Dout == 8'h05 || FifoParam_Dout == 8'h20 || FifoParam_Dout == 8'h22) begin
                        cmdIRQ <= 1'b1;
                     end else begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h40;
                     end
                  end

                  8'h1A: begin // getID
                     cmdPending <= 1'b0;
                     if (!hasCD) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h80;
                     end else begin
                        cmdAck      <= 1'b1;
                        working     <= 1'b1;
                        workDelay   <= 25'(33867 - 2);
                        workCommand <= nextCmd;
                        // if (driveState == DRIVESTATE::SPINNINGUP && driveBusy) workDelay += driveDelay; -- todo: required?
                     end
                  end

                  8'h06, 8'h1B: begin // ReadN/ReadS
                     cmdPending <= 1'b0;
                     if (!hasCD) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h80;
                     end else if (isAudioCD && !modeReg[0]) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h40;
                     end else begin
                        // todo: missing checks
                        cmdAck <= 1'b1;

                        if ((!setLocActive || seekLBA == lastReadSector) && (driveState == DRIVE_READING || ((driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL || driveState == DRIVE_SEEKIMPLICIT) && readAfterSeek)))
                           setLocActive <= 1'b0;
                        else
                           readSN <= 1'b1;
                     end
                  end

                  8'h1C: begin // Init
                     cmdPending <= 1'b0;
                     errorResponseCmd_new    <= 1'b1;
                     errorResponseCmd_error  <= 8'h01;
                     errorResponseCmd_reason <= 8'h40;
                  end

                  8'h1D: begin // GetQ
                     cmdPending <= 1'b0;
                     errorResponseCmd_new    <= 1'b1;
                     errorResponseCmd_error  <= 8'h01;
                     errorResponseCmd_reason <= 8'h40;
                  end

                  8'h1E: begin // ReadTOC
                     cmdPending <= 1'b0;
                     if (!hasCD) begin
                        errorResponseCmd_new    <= 1'b1;
                        errorResponseCmd_error  <= 8'h01;
                        errorResponseCmd_reason <= 8'h80;
                     end else begin
                        cmdAck      <= 1'b1;
                        working     <= 1'b1;
                        workDelay   <= 25'(16934400 - 2);
                        workCommand <= nextCmd;
                     end
                  end

                  8'h1F: begin // VideoCD
                     cmdPending <= 1'b0;
                     errorResponseCmd_new    <= 1'b1;
                     errorResponseCmd_error  <= 8'h01;
                     errorResponseCmd_reason <= 8'h40;
                  end

                  default: begin
                     errorResponseCmd_new    <= 1'b1;
                     errorResponseCmd_error  <= 8'h01;
                     errorResponseCmd_reason <= 8'h40;
                     cmdPending <= 1'b0;
                  end

               endcase

            end
         end else if (working) begin // second processing of recurring commands
            if (workDelay > 25'd0) begin
               if (workCommand != 8'h07 || driveState != DRIVE_SPINNINGUP || workDelay > 25'd200) // MotorOn completes when the spin-up does
                  workDelay <= workDelay - 25'd1;
               if (workCommand == 8'h1A) begin // GetID
                  // todo: do region check here...but why?
                  if (workDelay == 25'd10) FifoResponse_reset <= 1'b1;
                  if (workDelay == 25'd9) begin
                     FifoResponse_Wr  <= 1'b1;
                     FifoResponse_Din <= internalStatus;
                     if (!hasCD)    FifoResponse_Din[3] <= 1'b1;
                     if (hasCD)     FifoResponse_Din[1] <= 1'b1; // from start motor
                     if (isAudioCD) FifoResponse_Din[3] <= 1'b1;
                  end
                  if (workDelay == 25'd8) begin
                     FifoResponse_Wr  <= 1'b1;
                     FifoResponse_Din <= 8'h00;
                     if (!hasCD)    FifoResponse_Din[6] <= 1'b1;
                     if (isAudioCD) begin FifoResponse_Din[7] <= 1'b1; FifoResponse_Din[4] <= 1'b1; end
                  end
                  if (workDelay == 25'd7) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= 8'h20; end // ?
                  if (workDelay == 25'd6) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= 8'h00; end // ?
                  if (workDelay == 25'd5) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "S";   end
                  if (workDelay == 25'd4) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "C";   end
                  if (workDelay == 25'd3) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "E";   end
                  if (region == 2'b00) begin // ntsc-u
                     if (workDelay == 25'd2) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "A"; end
                  end else if (region == 2'b01) begin // ntsc-j
                     if (workDelay == 25'd2) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "I"; end
                  end else if (region == 2'b10) begin // pal
                     if (workDelay == 25'd2) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "E"; end
                  end
               end
            end else begin
               working <= 1'b0;
               if (workCommand == 8'h1A) begin // GetID
                  if (hasCD)
                     startMotorCMD <= 1'b1;
                  getIDAck <= 1'b1;
               end else begin
                  driveAck <= 1'b1;
               end
            end
         end else if (workDelay > 25'd0) begin
            workDelay <= workDelay - 25'd1;
         end

         // don't end work command if last command isn't processed
         if (workDelay == 25'd11 && CDROM_IRQFLAG != 5'b00000) workDelay <= 25'd11;

         if (seekOnDiskCmd || seekOnDiskDrive)
            setLocActive <= 1'b0;

         // processing of commands that take several parameters

         // setLoc
         if (setLocReadStep > 3'd0) begin
            setLocReadStep <= setLocReadStep - 3'd1;
            case (setLocReadStep)
               3'd5: begin
                  setLocMinute <= 8'(FifoParam_Dout[7:4]) * 8'd10 + 8'(FifoParam_Dout[3:0]);
                  FifoParam_Rd <= 1'b1;
               end
               3'd3: begin
                  setLocSecond <= 8'(FifoParam_Dout[7:4]) * 8'd10 + 8'(FifoParam_Dout[3:0]);
                  FifoParam_Rd <= 1'b1;
               end
               3'd1: begin
                  setLocFrame     <= 8'(FifoParam_Dout[7:4]) * 8'd10 + 8'(FifoParam_Dout[3:0]);
                  FifoParam_reset <= 1'b1;
               end
               default: ;
            endcase
         end

         // setFilter
         if (setFilterReadStep > 2'd0) begin
            setFilterReadStep <= setFilterReadStep - 2'd1;
            case (setFilterReadStep)
               2'd3: begin
                  XaFilterFile <= FifoParam_Dout;
                  FifoParam_Rd <= 1'b1;
               end
               2'd1: begin
                  XaFilterChannel <= FifoParam_Dout;
                  FifoParam_reset <= 1'b1;
               end
               default: ;
            endcase
         end

         // responses
         if (cmdAck || ackRead_valid) begin
            FifoResponse_Din <= internalStatus;
            FifoResponse_Wr  <= 1'b1;
         end

         if (driveAck || ackDrive || ackDriveEnd) begin
            if (CDROM_IRQFLAG == 5'b00000) begin
               if (ackDriveEnd)
                  FifoResponse_Din <= internalStatus_1;
               else
                  FifoResponse_Din <= internalStatus;
               FifoResponse_Wr <= 1'b1;
            end
         end

         if (errorResponseCmd_new) begin
            FifoResponse_Din         <= internalStatus | errorResponseCmd_error;
            FifoResponse_Wr          <= 1'b1;
            errorResponseNext_new    <= 1'b1;
            errorResponseNext_reason <= errorResponseCmd_reason;
         end
         if (errorResponseDrive_new) begin
            FifoResponse_Din         <= internalStatus | errorResponseDrive_error;
            FifoResponse_Wr          <= 1'b1;
            errorResponseNext_new    <= 1'b1;
            errorResponseNext_reason <= errorResponseDrive_reason;
         end
         if (errorResponseNext_new) begin
            FifoResponse_Din <= errorResponseNext_reason;
            FifoResponse_Wr  <= 1'b1;
         end

         ackPendingIRQNext <= ackPendingIRQ;
         if (ackPendingIRQ)
            FifoResponse_reset <= 1'b1;
         if (ackPendingIRQNext) begin
            FifoResponse_Din <= pendingDriveResponse;
            FifoResponse_Wr  <= 1'b1;
         end

         // long getparam response
         if (nextCmd == 8'h0F) begin
            if (cmd_delay == 17'd6 && !FifoResponse_Empty)
               FifoResponse_reset <= 1'b1;
            if (cmd_delay == 17'd5) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= internalStatus;  end
            if (cmd_delay == 17'd4) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= modeReg;         end
            if (cmd_delay == 17'd3) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= 8'h00;           end
            if (cmd_delay == 17'd2) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= XaFilterFile;    end
            if (cmd_delay == 17'd1) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= XaFilterChannel; end
         end

         // long GetLocL response
         if (nextCmd == 8'h10) begin
            if (cmd_delay == 17'd9 && !FifoResponse_Empty)
               FifoResponse_reset <= 1'b1;
            if (cmd_delay == 17'd8 && lastSectorHeaderValid) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= header[7:0];      end
            if (cmd_delay == 17'd7 && lastSectorHeaderValid) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= header[15:8];     end
            if (cmd_delay == 17'd6 && lastSectorHeaderValid) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= header[23:16];    end
            if (cmd_delay == 17'd5 && lastSectorHeaderValid) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= header[31:24];    end
            if (cmd_delay == 17'd4 && lastSectorHeaderValid) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subheader[7:0];   end
            if (cmd_delay == 17'd3 && lastSectorHeaderValid) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subheader[15:8];  end
            if (cmd_delay == 17'd2 && lastSectorHeaderValid) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subheader[23:16]; end
            if (cmd_delay == 17'd1 && lastSectorHeaderValid) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subheader[31:24]; end
         end

         // long GetLocP response
         if (nextCmd == 8'h11) begin
            if (cmd_delay == 17'd9 && !FifoResponse_Empty)
               FifoResponse_reset <= 1'b1;
            if (cmd_delay == 17'd8 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subdata[1]; end
            if (cmd_delay == 17'd7 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subdata[2]; end
            if (cmd_delay == 17'd6 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subdata[3]; end
            if (cmd_delay == 17'd5 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subdata[4]; end
            if (cmd_delay == 17'd4 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subdata[5]; end
            if (cmd_delay == 17'd3 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subdata[7]; end
            if (cmd_delay == 17'd2 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subdata[8]; end
            if (cmd_delay == 17'd1 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= subdata[9]; end
         end

         // long GetTN response
         if (nextCmd == 8'h13) begin
            if (cmd_delay == 17'd4 && !FifoResponse_Empty)
               FifoResponse_reset <= 1'b1;
            if (cmd_delay == 17'd3 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= internalStatus; end
            if (cmd_delay == 17'd2 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= 8'h01;          end // todo:  first track number always 1?
            if (cmd_delay == 17'd1 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= trackcountBCD;  end
         end

         // long GetTD response

         if (nextCmd == 8'h14) begin
            if (cmd_delay == 17'd4 && !FifoResponse_Empty)
               FifoResponse_reset <= 1'b1;
            if (FifoParam_Dout == 8'h00) begin // track 0 -> total size of CD
               if (cmd_delay == 17'd3 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= internalStatus;  end
               if (cmd_delay == 17'd2 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= totalMinutesBCD; end
               if (cmd_delay == 17'd1 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= totalSecondsBCD; end
            end else if (FifoParam_Dout <= trackcountBCD) begin
               if (cmd_delay == 17'd3 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= internalStatus; end
               if (cmd_delay == 17'd2 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= minutesBCD;     end
               if (cmd_delay == 17'd1 && hasCD) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= secondsBCD;     end
            end
         end

         // long test response
         if (nextCmd == 8'h19) begin
            if (cmd_delay == 17'd11 && !FifoResponse_Empty)
               FifoResponse_reset <= 1'b1;

            case (FifoParam_Dout)
               8'h04: begin // Reset SCEx counters
                  if (cmd_delay == 17'd1) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= internalStatus; startMotorCMD <= 1'b1; end
               end

               8'h05: begin // Read SCEx counters
                  if (cmd_delay == 17'd3) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= internalStatus; end
                  if (cmd_delay == 17'd2) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= 8'h00;          end // ?
                  if (cmd_delay == 17'd1) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= 8'h00;          end // ?
               end

               8'h20: begin // Get CDROM BIOS Date/Version
                  if (cmd_delay == 17'd4) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= 8'h95; end
                  if (cmd_delay == 17'd3) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= 8'h05; end
                  if (cmd_delay == 17'd2) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= 8'h16; end
                  if (cmd_delay == 17'd1) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= 8'hC1; end
               end

               8'h22: begin // region
                  if (region == 2'b00) begin // ntsc-u
                     if (cmd_delay == 17'd7)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "f"; end
                     if (cmd_delay == 17'd6)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "o"; end
                     if (cmd_delay == 17'd5)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "r"; end
                     if (cmd_delay == 17'd4)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= " "; end
                     if (cmd_delay == 17'd3)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "U"; end
                     if (cmd_delay == 17'd2)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "/"; end
                     if (cmd_delay == 17'd1)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "C"; end
                  end else if (region == 2'b01) begin // ntsc-j
                     if (cmd_delay == 17'd9)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "f"; end
                     if (cmd_delay == 17'd8)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "o"; end
                     if (cmd_delay == 17'd7)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "r"; end
                     if (cmd_delay == 17'd6)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= " "; end
                     if (cmd_delay == 17'd5)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "J"; end
                     if (cmd_delay == 17'd4)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "a"; end
                     if (cmd_delay == 17'd3)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "p"; end
                     if (cmd_delay == 17'd2)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "a"; end
                     if (cmd_delay == 17'd1)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "n"; end
                  end else if (region == 2'b10) begin // pal
                     if (cmd_delay == 17'd10) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "f"; end
                     if (cmd_delay == 17'd9)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "o"; end
                     if (cmd_delay == 17'd8)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "r"; end
                     if (cmd_delay == 17'd7)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= " "; end
                     if (cmd_delay == 17'd6)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "E"; end
                     if (cmd_delay == 17'd5)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "u"; end
                     if (cmd_delay == 17'd4)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "r"; end
                     if (cmd_delay == 17'd3)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "o"; end
                     if (cmd_delay == 17'd2)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "p"; end
                     if (cmd_delay == 17'd1)  begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= "e"; end
                  end
               end

               default: ;
            endcase
         end

         // CDDA reporting
         if (processCDDASector && driveState == DRIVE_PLAYING && modeReg[2] && lastreportCDDA != {1'b0, nextSubdata[9][7:4]}) begin
            lastreportCDDA <= {1'b0, nextSubdata[9][7:4]};
            // don't return CDDA response if a command is currently in process or response is still pending
            // latching it and respond later when irq and response have been processed is not possible or too late, so rather drop it
            if (CDDA_outcnt == 4'd0 && CDROM_IRQFLAG == 5'b00000 && FifoResponse_Empty && !handleCommand && !cmd_busy) begin
               CDDA_outcnt        <= 4'd8;
               FifoResponse_reset <= 1'b1;
            end
         end

         if (CDDA_outcnt > 4'd0) begin
            CDDA_outcnt <= CDDA_outcnt - 4'd1;
            if (CDDA_outcnt == 4'd8) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= internalStatus; end
            if (CDDA_outcnt == 4'd7) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= nextSubdata[1]; end
            if (CDDA_outcnt == 4'd6) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= nextSubdata[2]; end
            if (nextSubdata[9][4]) begin
               if (CDDA_outcnt == 4'd5) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= nextSubdata[3];         end
               if (CDDA_outcnt == 4'd4) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= 8'h80 | nextSubdata[4]; end
               if (CDDA_outcnt == 4'd3) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= nextSubdata[5];         end
            end else begin
               if (CDDA_outcnt == 4'd5) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= nextSubdata[7]; end
               if (CDDA_outcnt == 4'd4) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= nextSubdata[8]; end
               if (CDDA_outcnt == 4'd3) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= nextSubdata[9]; end
            end
            if (nextSubdata[8][0]) begin
               if (CDDA_outcnt == 4'd2) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= peakvolumeR[7:0];          end
               if (CDDA_outcnt == 4'd1) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= {1'b1, peakvolumeR[14:8]}; end
            end else begin
               if (CDDA_outcnt == 4'd2) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= peakvolumeL[7:0];          end
               if (CDDA_outcnt == 4'd1) begin FifoResponse_Wr <= 1'b1; FifoResponse_Din <= {1'b0, peakvolumeL[14:8]}; end
            end
         end

         if (newCD && !newCD_1) begin
            FifoResponse_reset <= 1'b1;
            cmdPending         <= 1'b0;
            cmd_busy           <= 1'b0;
            cmd_delay          <= '0;
         end

         if (softReset)
            FifoParam_reset <= 1'b1;

      end // ce

      if (FifoParam_reset)
         fifoParamCount <= '0;
      else if (FifoParam_Wr)
         fifoParamCount <= fifoParamCount + 5'd1;
      else if (FifoParam_Rd)
         fifoParamCount <= fifoParamCount - 5'd1;

   end

   SyncFifoFallThrough #(
      .SIZE              (32),
      .DATAWIDTH         (8),
      .NEARFULLDISTANCE  (16),
      .NEAREMPTYDISTANCE (0)
   ) ififoResponse (
      .clk       (clk1x),
      .reset     (FifoResponse_reset),

      .Din       (FifoResponse_Din),
      .Wr        (FifoResponse_Wr),
      .Full      (),
      .NearFull  (),

      .Dout      (FifoResponse_Dout),
      .Rd        (FifoResponse_Rd),
      .Empty     (FifoResponse_Empty),
      .NearEmpty ()
   );

   always_comb begin
      if (FORCECDSPEED == 3'b000 || !allow_speedhack) begin
         if (modeReg[7])
            driveREADSPEED = 27'(READSPEED2X);
         else
            driveREADSPEED = 27'(READSPEED1X);
      end else begin
         case (FORCECDSPEED)
            3'b010:  driveREADSPEED = 27'(READSPEED2X);
            3'b011:  driveREADSPEED = 27'(READSPEED4X);
            3'b100:  driveREADSPEED = 27'(READSPEED6X);
            3'b101:  driveREADSPEED = 27'(READSPEED8X);
            default: driveREADSPEED = 27'(READSPEED1X);
         endcase
      end
   end

   // drive
   logic        skipreading;
   logic [18:0] physicalLBANew;
   logic [18:0] head_base_v;
   logic [18:0] seek_start_v;
   logic  [4:0] phy_spt_v;
   logic  [4:0] seekSpt_v;

   always @(posedge clk1x) begin

      // registered, keeps the SPT table and the multiply off the command path
      pause_rotation_ticks <= 24'(getSectorsPerTrack(int'(currentLBA)) * int'(driveREADSPEED));

      if (SS_reset) begin
         startMotorReset <= 1'b1;
      end else if (SS_wren) begin
         startMotorReset <= 1'b0;
         startMotor      <= 1'b0;
      end

      if (reset) begin

         driveBusy             <= ss_in[18][4];     // 0
         driveState            <= ss_in[15][27:24]; // DRIVE_IDLE;

         driveDelay            <= ss_in[4][26:0];   // 0
         driveDelayNext        <= ss_in[5][26:0];   // 0

         internalStatus        <= ss_in[13][7:0];   // x"10"; -- shell open
         modeReg               <= ss_in[13][15:8];  // x"20"; -- read_raw_sector set

         currentLBA            <= 19'(ss_in[3][19:0]); // 0
         physicalLBA           <= 19'(ss_in[7][19:0]); // 0

         readAfterSeek         <= ss_in[18][5];     // '0'
         playAfterSeek         <= ss_in[18][6];     // '0';
         lastSectorHeaderValid <= ss_in[18][8];     // '0';

         writeSectorPointer    <= ss_in[16][2:0];   // 0
         readSectorPointer     <= ss_in[16][10:8];  // 0

         currentTrackBCD       <= ss_in[25][7:0];   // 0

         for (int i = 0; i < 12; i++)
            subdata[i] <= ss_in[i + 76][7:0];

         startMotorReset <= 1'b0;
         if (startMotorReset)
            startMotor <= 1'b1;

         calcSeekTime    <= 1'b0;
         addSeekTime     <= 1'b0;
         seekOverlap     <= 1'b0;

         allow_speedhack <= 1'b0;
         Xa_playing      <= 1'b0;

      end else if (softReset) begin

         modeReg        <= 8'h20; // read_raw_sector set
         internalStatus <= 8'h00;
         if (hasCD) begin
            internalStatus[1] <= 1'b1;

            if (currentLBA != 19'd0) begin
               driveState <= DRIVE_SEEKIMPLICIT;
               //seekStartLBA = currentLBA; -- todo
               //seekEndLBA = 0;
               readOnDisk <= 1'b1;
               readLBA    <= '0;
            end else begin
               driveState <= DRIVE_SPEEDCHANGEORTOCREAD;
            end

            driveBusy <= 1'b1;
            if (modeReg[7]) // double speed
               driveDelay <= 27'(16934400 + 33868800 + 19999);
            else
               driveDelay <= 27'(16934400 + 19999);

            if (!INSTANTSEEK) begin
               calcSeekTime   <= 1'b1;
               limitDelayTime <= 1'b0;
            end
            diffLBA <= currentLBA;
            seekStartLBA <= currentLBA;

         end else begin
            driveBusy  <= 1'b0;
            driveState <= DRIVE_IDLE;
            driveDelay <= '0;
         end

      end else if (ce) begin

         handleDrive             <= 1'b0;
         readOnDisk              <= 1'b0;
         ackDrive                <= 1'b0;
         ackDriveEnd             <= 1'b0;
         seekOnDiskDrive         <= 1'b0;
         seekOnDiskPlay          <= 1'b0;
         errorResponseDrive_new  <= 1'b0;
         startReading            <= 1'b0;
         startPlaying            <= 1'b0;
         ackRead                 <= 1'b0;
         processDataSector       <= 1'b0;
         processCDDASector       <= 1'b0;
         processSeekHeader       <= 1'b0;
         clearSectorBuffers      <= 1'b0;
         triggerUpdateSubchannel <= 1'b0;
         calcSeekTime            <= 1'b0;
         addSeekTime             <= 1'b0;

         startMotor <= 1'b0;

         internalStatus_1 <= internalStatus;

         // head position moves with the disc while the motor runs and the drive is idle
         head_spt_q <= sptOfLBA(currentLBA);
         if (internalStatus[1] && driveState == DRIVE_IDLE) begin
            if (headTick >= driveREADSPEED - 27'd1) begin
               headTick <= '0;
               head_base_v = (currentLBA < 19'(head_spt_q)) ? currentLBA : currentLBA - (19'(head_spt_q) - 19'd1);
               if (headLBA < head_base_v || headLBA >= head_base_v + 19'(head_spt_q) - 19'd1)
                  headLBA <= head_base_v;            // into the window / wrap to its start
               else
                  headLBA <= headLBA + 19'd1;
            end else
               headTick <= headTick + 27'd1;
         end else
            headTick <= '0;

         if ((driveState != DRIVE_READING && !startReading) || XA_write || !mdec_idle)
            allow_speedhack <= 1'b0;

         if (XA_reset)
            Xa_playing <= 1'b0;
         else if (XA_start)
            Xa_playing <= 1'b1;

         sectorBufferFilled <= 1'b0;
         if (driveState == DRIVE_READING && sectorBufferSizes[3'(writeSectorPointer + 3'd4)] != 10'd0) // allow up to 4 buffers to be filled
            sectorBufferFilled <= ~Xa_playing;

         if (driveBusy) begin
            if (driveDelay > 27'd0) begin
               if ((!sectorBufferFilled && !LIMITREADSPEED) || CDROM_IRQFLAG == 5'b00000 || driveDelay > 27'd8191) begin
                  if (sectorFetchState == SFETCH_IDLE || driveDelay > 27'd127) // make sure to stop drive countdown if data isn't ready early enough so commands are still possible
                     driveDelay <= driveDelay - 27'd1;
               end
            end else if (sectorFetchState == SFETCH_IDLE && !readOnDisk && !readOnDisk_buffer && sectorProcessState == SPROC_IDLE && copyState == COPY_IDLE) begin
               handleDrive <= 1'b1;
               driveBusy   <= 1'b0;

               // completeSeek
               if (driveState == DRIVE_SEEKIMPLICIT || driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL) begin

                  seekOK <= 1'b1;

                  for (int i = 0; i < 12; i++)
                     subdata[i] <= nextSubdata[i];

                  // todo: check subdata against current frame/second/minute?

                  if (nextSubdata[0][6]) begin //isData
                     if (driveState == DRIVE_SEEKLOGICAL) begin
                        processSeekHeader     <= 1'b1;
                        lastSectorHeaderValid <= 1'b1;
                     end
                  end else begin
                     if (driveState == DRIVE_SEEKLOGICAL)
                        seekOK <= modeReg[0]; // cdda
                  end
                  if (nextSubdata[1] == LEAD_OUT_TRACK_NUMBER)
                     seekOK <= 1'b0;

                  currentLBA  <= lastReadSector;
                  physicalLBA <= lastReadSector;
                  headLBA     <= lastReadSector;

               end

            end
         end

         if (handleDrive) begin
            case (driveState)

               DRIVE_SEEKIMPLICIT: begin
                  //todo
               end

               DRIVE_SEEKLOGICAL, DRIVE_SEEKPHYSICAL: begin
                  driveState          <= DRIVE_IDLE;
                  internalStatus[7:5] <= 3'b000; // ClearActiveBits
                  if (seekOK) begin
                     if (readAfterSeek) begin
                        startReading      <= 1'b1;
                        allow_speedhack   <= 1'b1;
                        afterSeek         <= 1'b1;
                        readAfterSeek     <= 1'b0;
                        internalStatus[6] <= 1'b1; // keep seek on until read is active
                     end else if (playAfterSeek) begin
                        startPlaying  <= 1'b1;
                        afterSeek     <= 1'b1;
                        playAfterSeek <= 1'b0;
                     end else begin
                        ackDrive <= 1'b1;
                     end
                  end else begin
                     lastSectorHeaderValid     <= 1'b0;
                     errorResponseDrive_new    <= 1'b1;
                     errorResponseDrive_error  <= 8'h04;
                     errorResponseDrive_reason <= 8'h04;
                  end
               end


               DRIVE_READING, DRIVE_PLAYING: begin
                  if (nextSubdata[1] == LEAD_OUT_TRACK_NUMBER) begin
                     internalStatus[7:5] <= 3'b000; // ClearActiveBits
                     // The motor should remain ON during normal CD audio playback. End-of-track detection should NOT stop the motor.
                     // always signal end of playback with interrupt
                     // internalStatus(1)          <= '0'; -- motor off
                     driveState  <= DRIVE_IDLE;
                     ackDriveEnd <= 1'b1;
                  end else begin
                     skipreading = 1'b0;
                     if (isAudio) begin
                        if (currentTrackBCD == 8'h00) begin // auto find track number from subheader
                           currentTrackBCD <= nextSubdata[1];
                        end else if (nextSubdata[1] != currentTrackBCD && modeReg[1]) begin //auto pause when track switches
                           skipreading = 1'b1;
                           ackDriveEnd         <= 1'b1;
                           internalStatus[7:5] <= 3'b000; // ClearActiveBits
                           driveState          <= DRIVE_IDLE;
                        end
                     end

                     if (!skipreading) begin
                        readLBA <= lastReadSector + 19'd1;
                        if (!isAudio && driveState == DRIVE_READING) begin
                           processDataSector     <= 1'b1;
                           lastSectorHeaderValid <= 1'b1;
                           internalStatus[5]     <= 1'b1; // reading
                           internalStatus[6]     <= 1'b0; // seek off
                           if ((!modeReg[6] || headerIsData) && (modeReg[5] || headerDataSector)) begin
                              writeSectorPointer <= writeSectorPointer + 3'd1;
                              ackRead            <= 1'b1;
                           end
                        end else if (isAudio && (driveState == DRIVE_PLAYING || (driveState == DRIVE_READING && modeReg[0]))) begin
                           processCDDASector <= 1'b1;
                           if (fastForwardRate != 0)
                              readLBA <= 19'(int'(lastReadSector) + int'(fastForwardRate));
                        end

                        if (fastCD)
                           driveDelay <= 27'(9999 - 2);
                        else
                           driveDelay <= driveREADSPEED - 27'd2;

                        driveBusy   <= 1'b1;
                        currentLBA  <= lastReadSector;
                        physicalLBA <= lastReadSector;
                        headLBA     <= lastReadSector;
                        for (int i = 0; i < 12; i++)
                           subdata[i] <= nextSubdata[i];
                        readOnDisk  <= 1'b1;
                     end
                  end
               end

               DRIVE_SPEEDCHANGEORTOCREAD: begin
                  driveState <= DRIVE_IDLE;
               end

               DRIVE_SPINNINGUP: begin
                  driveState          <= DRIVE_IDLE;
                  internalStatus[7:5] <= 3'b000; // ClearActiveBits
                  if (hasCD)
                     internalStatus[1] <= 1'b1;
               end

               DRIVE_CHANGESESSION: begin
                  driveState          <= DRIVE_IDLE;
                  internalStatus[7:5] <= 3'b000; // ClearActiveBits
                  if (hasCD)
                     internalStatus[1] <= 1'b1;
                  if (session == 8'h01) //todo: multisession
                     ackDrive <= 1'b1;
               end

               DRIVE_OPENING: begin
                  startMotor <= 1'b1;
               end

               default: ;
            endcase
         end

         seekLBA <= 19'(int'(setLocMinute) * FRAMES_PER_MINUTE + int'(setLocSecond) * FRAMES_PER_SECOND + int'(setLocFrame));

         if (seekOnDiskCmd || seekOnDiskDrive || seekOnDiskPlay) begin
            // seek start: the target of a seek that is still running, else the head position
            if (driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL || driveState == DRIVE_SEEKIMPLICIT)
               seek_start_v = readLBA;
            else
               seek_start_v = headLBA;
            seekStartLBA <= seek_start_v;
            if (seekOnDiskPlay) begin
               readLBA <= playLBA;
               if (playLBA > seek_start_v) diffLBA <= playLBA - seek_start_v; else diffLBA <= seek_start_v - playLBA;
            end else begin
               readLBA <= seekLBA;
               if (seekLBA > seek_start_v) diffLBA <= seekLBA - seek_start_v; else diffLBA <= seek_start_v - seekLBA;
            end
            readOnDisk <= 1'b1;
            if (seekOnDiskCmd) begin
               readAfterSeek <= 1'b0;
               playAfterSeek <= 1'b0;
            end
            lastSectorHeaderValid <= 1'b0;
            internalStatus[7:5]   <= 3'b000; // ClearActiveBits
            internalStatus[1]     <= 1'b1;   // motor on
            internalStatus[6]     <= 1'b1;   // seeking
            driveDelay            <= driveREADSPEED - 27'd2;
            driveDelayNext        <= driveREADSPEED - 27'd2;

            limitDelayTime        <= 1'b0;

            if (!INSTANTSEEK) begin
               calcSeekTime <= 1'b1;
               if (driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL || driveState == DRIVE_SEEKIMPLICIT) begin
                  driveDelay     <= driveREADSPEED - 27'd2 + driveDelay;
                  limitDelayTime <= 1'b1;
               end else if (driveState == DRIVE_SPEEDCHANGEORTOCREAD && (!seekOnDiskPlay && !playAfterSeek)) begin
                  if (internalStatus[1]) begin
                     // with the motor on, the seek overlaps with the speed change or TOC read, the longer one counts (as in DuckStation, verified on hardware)
                     driveDelay  <= driveDelay;
                     seekOverlap <= 1'b1;
                  end else begin
                     driveDelay <= driveREADSPEED - 27'd2 + driveDelay;
                  end
               end
            end

            driveBusy <= 1'b1;
            if (nextCmd == 8'h15)
               driveState <= DRIVE_SEEKLOGICAL;
            else
               driveState <= DRIVE_SEEKPHYSICAL;
         end

         if (calcSeekTime) begin

            addSeekTime <= 1'b1;

            // seek from the head position (one track back after a Pause, moving with the disc while
            // idle; the target of a running seek), as DuckStation
            seekSpt_v = sptOfLBA(seekStartLBA);
            if (diffLBA <= 19'(seekSpt_v)) begin
               if (readLBA > seekStartLBA) seekTimeMul <= (diffLBA < 19'd2) ? 8'd1 : 8'(diffLBA - 19'd1);
               else                      seekTimeMul <= (diffLBA >= 19'(seekSpt_v - 5'd1)) ? 8'd0 : 8'(19'(seekSpt_v) - diffLBA - 19'd1);
            end
            // extreme sled seek only when starting from inner position after Stop
            else if (diffLBA >= 19'd250000 && currentLBA == 19'd0)
               seekTimeMul <= 8'd137;
            else
               seekTimeMul <= getMeasuredSeekTimeMul(diffLBA, modeReg[7]);

         end

         if (addSeekTime) begin
            seekOverlap <= 1'b0;
            if (seekOverlap) begin
               if (int'(driveDelay) < int'(driveREADSPEED) * int'(seekTimeMul))
                  driveDelay <= 27'(int'(driveREADSPEED) * int'(seekTimeMul));
            end
            else if (limitDelayTime && (int'(driveDelay) + int'(driveREADSPEED) * int'(seekTimeMul)) > 22880000) // max seek time
               driveDelay <= 27'd22880000;
            else
               driveDelay <= 27'(int'(driveDelay) + int'(driveREADSPEED) * int'(seekTimeMul));
         end

         if (readSN) begin
            if (driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL || driveState == DRIVE_SEEKIMPLICIT) begin
               // todo: updatePositionWhileSeeking();
            end
            if (setLocActive) begin
               seekOnDiskDrive <= 1'b1;
               readAfterSeek   <= 1'b1;
               playAfterSeek   <= 1'b0;
            end else begin
               internalStatus[7:5] <= 3'b000; // ClearActiveBits
               startReading        <= 1'b1;
               allow_speedhack     <= 1'b1;
               afterSeek           <= 1'b0;
            end
         end

         if (play) begin
            if (driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL || driveState == DRIVE_SEEKIMPLICIT) begin
               // todo: updatePositionWhileSeeking();
            end
            currentTrackBCD <= nextTrack;
            if (playTrack) begin
               seekOnDiskPlay <= 1'b1;
               readAfterSeek  <= 1'b0;
               playAfterSeek  <= 1'b1;
            end else if (setLocActive) begin
               seekOnDiskDrive <= 1'b1;
               readAfterSeek   <= 1'b0;
               playAfterSeek   <= 1'b1;
            end else begin
               startPlaying <= 1'b1;
               afterSeek    <= 1'b0;
            end
         end

         if (setSession) begin
            driveState <= DRIVE_CHANGESESSION;
            driveBusy  <= 1'b1;
            driveDelay <= 27'(33868800 / 2);
         end

         if (startReading) begin
            clearSectorBuffers <= 1'b1;

            if (!afterSeek)
               internalStatus[6] <= 1'b1;  // seeking until first sector arrives

            //todo: check for setLocActive needed when coming from readSN?
            if (driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL || driveState == DRIVE_SEEKIMPLICIT) begin
               readAfterSeek <= 1'b1;
               playAfterSeek <= 1'b0;
            end else begin
               internalStatus[1] <= 1'b1; // motor on
               if (fastCD) begin
                  driveDelay     <= 27'(9999 - 2);
                  driveDelayNext <= 27'(9999 - 2);
               end else begin
                  driveDelay     <= driveREADSPEED - 27'd2;
                  driveDelayNext <= driveREADSPEED - 27'd2;
               end
               driveBusy          <= 1'b1;
               driveState         <= DRIVE_READING;
               writeSectorPointer <= '0;
               readSectorPointer  <= '0;
               readOnDisk         <= 1'b1;
               readLBA            <= currentLBA;
               seekTimeMul        <= 8'd1;
               if (!INSTANTSEEK && !afterSeek) begin
                  if (driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL || driveState == DRIVE_SEEKIMPLICIT)
                     driveDelay <= driveREADSPEED - 27'd2 + driveDelay;
                  else if (driveState == DRIVE_SPEEDCHANGEORTOCREAD)
                     driveDelay <= driveREADSPEED - 27'd2 + driveDelay;
                  addSeekTime    <= 1'b1;
                  limitDelayTime <= 1'b0;
               end
            end
         end

         if (startPlaying) begin
            clearSectorBuffers <= 1'b1;
            //todo: check for setLocActive needed when coming from readSN?
            if (driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL || driveState == DRIVE_SEEKIMPLICIT) begin
               readAfterSeek <= 1'b0;
               playAfterSeek <= 1'b1;
            end else begin
               internalStatus[7:5] <= 3'b000; // ClearActiveBits
               internalStatus[1]   <= 1'b1;   // motor on
               internalStatus[7]   <= 1'b1;   // playing_cdda
               if (fastCD) begin
                  driveDelay     <= 27'(9999 - 2);
                  driveDelayNext <= 27'(9999 - 2);
               end else begin
                  driveDelay     <= driveREADSPEED - 27'd2;
                  driveDelayNext <= driveREADSPEED - 27'd2;
               end
               driveBusy          <= 1'b1;
               driveState         <= DRIVE_PLAYING;
               writeSectorPointer <= '0;
               readSectorPointer  <= '0;
               readOnDisk         <= 1'b1;
               readLBA            <= currentLBA;
               seekTimeMul        <= 8'd1;
               if (!INSTANTSEEK && !afterSeek) begin
                  if (driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL || driveState == DRIVE_SEEKIMPLICIT)
                     driveDelay <= driveREADSPEED - 27'd2 + driveDelay;
                  addSeekTime    <= 1'b1;
                  limitDelayTime <= 1'b0;
               end
            end
         end

         if (cmdStop) begin
            lastSectorHeaderValid <= 1'b0;
            driveState            <= DRIVE_IDLE;
            driveBusy             <= 1'b0;
            internalStatus[7:5]   <= 3'b000; // ClearActiveBits
            internalStatus[1]     <= 1'b0;   //motor off
            currentLBA            <= '0;
            physicalLBA           <= '0;
            headLBA               <= '0;
         end

         if (drive_stop) begin
            // Pause on data: logical LBA stays, subq position drops back one track
            if (driveState == DRIVE_READING && !isAudio) begin
               // phy_spt is owned by the physical position FSM, not set here
               phy_spt_v = 5'(getSectorsPerTrack(int'(currentLBA)));
               if (currentLBA >= 19'(phy_spt_v)) begin
                  physicalLBA <= currentLBA - 19'(phy_spt_v);
                  headLBA     <= currentLBA - 19'(phy_spt_v);
               end else begin
                  physicalLBA <= '0;
                  headLBA     <= '0;
               end
            end

            driveState          <= DRIVE_IDLE;
            driveBusy           <= 1'b0;
            internalStatus[7:5] <= 3'b000; // ClearActiveBits
         end

         if (startMotor || cmdStartMotor) begin
            if (driveState != DRIVE_SPINNINGUP) begin
               driveState     <= DRIVE_SPINNINGUP;
               driveDelay     <= 27'd75270999; // spin-up from stop, ~2.2 s measured on a real SCPH-5501 (MotorOn after Stop)
               driveDelayNext <= 27'd75270999;
               driveBusy      <= 1'b1;
            end
         end

         if (LIDopen)
            internalStatus[4] <= 1'b1;
         else if (shell_close)
            internalStatus[4] <= 1'b0;

         if (ackRead_valid || ackPendingSector)
            readSectorPointer <= readSectorPointer + 3'd1;

         if (startMotorCMD)
            internalStatus[1] <= 1'b1; // motor on

         if (setMode) begin
            modeReg <= newMode;
            if (modeReg[7] != newMode[7]) begin // speedchange
               if (driveState == DRIVE_SPEEDCHANGEORTOCREAD) begin
                  // todo: need to early finish here?
               end else if (driveState != DRIVE_SEEKIMPLICIT) begin
                  // todo: add time? for now just set new time, it's very long anyway
                  if (newMode[7])
                     driveDelay <= 27'd22353408; // 0.66 s to double speed (SCPH-5501: SeekL right after the change 603-726 ms)
                  else
                     driveDelay <= 27'd19982592; // 0.59 s to single speed (SCPH-5501: SeekL right after the change 517-659 ms)
                  if (driveState == DRIVE_IDLE) begin
                     driveState <= DRIVE_SPEEDCHANGEORTOCREAD;
                     driveBusy  <= 1'b1;
                  end
               end
            end
         end

         // updatePhysicalPosition triggered from GetLocP only - todo: trigger constantly when motor on and not seeking/reading?
         case (physicalUpdateState)

            PHYSICALUPDATE_IDLE: begin
               if (updatePhysicalPosition)
                  physicalUpdateState <= PHYSICALUPDATE_START;
            end

            PHYSICALUPDATE_START: begin
               physicalUpdateState <= PHYSICALUPDATE_CHECK;

               // rama PSX mech SPT table
               phy_spt_v = 5'(getSectorsPerTrack(int'(currentLBA)));
               phy_spt   <= phy_spt_v;

               if (currentLBA < 19'(phy_spt_v))
                  phy_base <= currentLBA;
               else
                  phy_base <= currentLBA - (19'(phy_spt_v) - 19'd1);
            end

            PHYSICALUPDATE_CHECK: begin
               physicalUpdateState <= PHYSICALUPDATE_CALC1;
               if (physicalLBA < phy_base)
                  physicalLBA <= phy_base;
            end

            PHYSICALUPDATE_CALC1: begin
               physicalUpdateState <= PHYSICALUPDATE_CALC2;
               phy_oldOffset <= 5'(physicalLBA - phy_base);
            end

            PHYSICALUPDATE_CALC2: begin
               physicalUpdateState <= PHYSICALUPDATE_CALCDONE;
               phy_newOffset <= 5'((int'(phy_oldOffset) + 1) % int'(phy_spt));
            end

            PHYSICALUPDATE_CALCDONE: begin
               physicalLBANew = phy_base + 19'(phy_newOffset);
               physicalLBA    <= physicalLBANew;
               if (physicalLBA != physicalLBANew) begin
                  physicalUpdateState     <= PHYSICALUPDATE_READSUBCHANNEL;
                  triggerUpdateSubchannel <= 1'b1;
               end else begin
                  physicalUpdateState     <= PHYSICALUPDATE_IDLE;
               end
            end

            PHYSICALUPDATE_READSUBCHANNEL: begin
               if (UpdateSubchannelDone) begin
                  physicalUpdateState <= PHYSICALUPDATE_IDLE;
                  for (int i = 0; i < 12; i++)
                     subdata[i] <= nextSubdata[i];
               end
            end

            default: ;

         endcase

         newCD_1 <= newCD;
         if (newCD && !newCD_1) begin
            driveState <= DRIVE_OPENING;
            driveBusy  <= 1'b1;
            if (modeReg[7])
               driveDelay <= 27'd25000000;
            else
               driveDelay <= 27'd13000000;
            internalStatus[7:5]       <= 3'b000; // ClearActiveBits
            internalStatus[1]         <= 1'b0;   // motor off
            internalStatus[4]         <= 1'b1;   // open LID
            errorResponseDrive_new    <= 1'b1;
            errorResponseDrive_error  <= 8'h01;
            errorResponseDrive_reason <= 8'h08;
         end

         //modeReg(1) <= '0'; -- debug autopause

      end // ce
   end

   dpram #(
      .addr_width (10),
      .data_width (32)
   ) iramSectorBuffer (
      .clock_a   (clk1x),
      .clken_a   (1'b1),
      .address_a (sectorBuffer_addrA),
      .data_a    (sectorBuffer_DataA),
      .wren_a    (sectorBuffer_wrenA),
      .q_a       (),

      .clock_b   (clk1x),
      .clken_b   (1'b1),
      .address_b (sectorBuffer_addrB),
      .data_b    (32'h00000000),
      .wren_b    (1'b0),
      .q_b       (sectorBuffer_DataB)
   );

   assign sectorBuffer_addrB  = SS_rden ? SS_Adr[9:0] : procReadAddr;

   assign sectorBuffers_addrB = (SS_rden && SS_Adr >= 14'd2048 && SS_Adr < 14'(2048 + (1024 * 8))) ? 13'(SS_Adr - 14'd2048) :
                                {copySectorPointer, copyReadAddr};

   dpram #(
      .addr_width (13),
      .data_width (32)
   ) iramSectorBuffers (
      .clock_a   (clk1x),
      .clken_a   (1'b1),
      .address_a (sectorBuffers_addrA),
      .data_a    (sectorBuffers_DataA),
      .wren_a    (sectorBuffers_wrenA),
      .q_a       (),

      .clock_b   (clk1x),
      .clken_b   (1'b1),
      .address_b (sectorBuffers_addrB),
      .data_b    (32'h00000000),
      .wren_b    (1'b0),
      .q_b       (sectorBuffers_DataB)
   );

   always_comb begin
      for (int i = 0; i < 128; i++) ss_out[i] = '0;

      ss_out[21][7:0]   = CDROM_STATUS;
      ss_out[21][12:8]  = CDROM_IRQENA;
      ss_out[21][20:16] = CDROM_IRQFLAG;
      ss_out[13][28:24] = pendingDriveIRQ;
      ss_out[22][17]    = xa_muted;
      ss_out[23][7:0]   = cdvol_next00;
      ss_out[23][15:8]  = cdvol_next01;
      ss_out[23][23:16] = cdvol_next10;
      ss_out[23][31:24] = cdvol_next11;
      ss_out[24][7:0]   = cdvol_00;
      ss_out[24][15:8]  = cdvol_01;
      ss_out[24][23:16] = cdvol_10;
      ss_out[24][31:24] = cdvol_11;

      ss_out[18][1]     = cmdPending;
      ss_out[18][0]     = cmd_busy;
      ss_out[12][16:0]  = cmd_delay;
      ss_out[13][23:16] = nextCmd;
      ss_out[18][2]     = working;
      ss_out[0]         = 32'(workDelay);
      ss_out[14][15:8]  = workCommand;
      ss_out[18][7]     = muted;
      ss_out[18][3]     = setLocActive;
      ss_out[14][23:16] = setLocMinute;
      ss_out[14][31:24] = setLocSecond;
      ss_out[15][7:0]   = setLocFrame;
      ss_out[17][7:0]   = session;
      ss_out[15][23:16] = fastForwardRate;
      ss_out[16][23:16] = XaFilterFile;
      ss_out[16][31:24] = XaFilterChannel;
      ss_out[25][20:16] = lastreportCDDA;

      ss_out[18][4]     = driveBusy;
      ss_out[15][27:24] = driveState;
      ss_out[4][26:0]   = driveDelay;
      ss_out[5][26:0]   = driveDelayNext;
      ss_out[13][7:0]   = internalStatus;
      ss_out[13][15:8]  = modeReg;
      ss_out[3][19:0]   = 20'(currentLBA);
      ss_out[7][19:0]   = 20'(physicalLBA);
      ss_out[18][5]     = readAfterSeek;
      ss_out[18][6]     = playAfterSeek;
      ss_out[18][8]     = lastSectorHeaderValid;
      ss_out[16][2:0]   = writeSectorPointer;
      ss_out[16][10:8]  = readSectorPointer;
      ss_out[25][7:0]   = currentTrackBCD;

      for (int i = 0; i < 12; i++)
         ss_out[i + 76][7:0] = subdata[i];

      ss_out[19]        = header;
      ss_out[20]        = subheader;
      ss_out[6][19:0]   = 20'(lastReadSector);
      ss_out[11][19:0]  = positionInIndex;

      ss_out[22][7:0]   = XaCurrentFile;
      ss_out[22][15:8]  = XaCurrentChannel;
      ss_out[22][16]    = XaCurrentSet;

      for (int i = 0; i < 12; i++)
         ss_out[i + 64][7:0] = nextSubdata[i];

      for (int i = 0; i < 8; i++)
         ss_out[i + 96][11:0] = {sectorBufferSizes[i], 2'b00};

      ss_out[15][15:8]  = trackNumberBCD;
      ss_out[25][14:8]  = trackNumber;
   end

   // data processing
   logic [31:0] checkData;
   logic  [6:0] frameLeft;

   always @(posedge clk1x) begin

      FifoData_Wr         <= 1'b0;

      sectorBuffer_wrenA  <= 1'b0;
      sectorBuffers_wrenA <= 1'b0;

      error               <= 1'b0;

      pauseCD <= 1'b0;
      if (pauseOnCDSlow) begin
         if (sectorFetchState != SFETCH_IDLE && driveDelay < 27'd32768)
            pauseCD <= 1'b1;
      end

      if (!testSeek && (driveState == DRIVE_SEEKLOGICAL || driveState == DRIVE_SEEKPHYSICAL || driveState == DRIVE_SEEKIMPLICIT))
         slow_block <= 1'b1;
      else if (handleDrive && (driveState == DRIVE_READING || driveState == DRIVE_PLAYING))
         slow_block <= 1'b0;

      if (sectorFetchState != SFETCH_IDLE && driveDelay < 27'd128 && !slow_block) begin
         cdSlow       <= 1'b1;
         slow_timeout <= 24'd16777215;
      end else if (slow_timeout > 24'd0) begin
         slow_timeout <= slow_timeout - 24'd1;
      end else begin
         cdSlow <= 1'b0;
      end

      XA_write   <= 1'b0;
      XA_start   <= 1'b0;
      CDDA_write <= 1'b0;

      if (reset) begin

         cd_hps_req         <= 1'b0;

         sectorFetchState   <= SFETCH_IDLE;
         sectorProcessState <= SPROC_IDLE;
         copyState          <= COPY_IDLE;
         header             <= ss_in[19];
         subheader          <= ss_in[20];
         lastReadSector     <= 19'(ss_in[6][19:0]); // 0

         XaCurrentFile      <= ss_in[22][7:0];
         XaCurrentChannel   <= ss_in[22][15:8];
         XaCurrentSet       <= ss_in[22][16];

         positionInIndex    <= ss_in[11][19:0];     // 0

         for (int i = 0; i < 12; i++)
            nextSubdata[i] <= ss_in[i + 64][7:0];

         for (int i = 0; i < 8; i++)
            sectorBufferSizes[i] <= ss_in[i + 96][11:2];

         cd_hps_lba <= '1;

      end else if (SS_wren) begin

         if (SS_Adr >= 14'd1024 && SS_Adr < 14'(1024 + (RAW_SECTOR_SIZE / 4))) begin
            sectorBuffer_addrA <= SS_Adr[9:0];
            sectorBuffer_DataA <= SS_DataWrite;
            sectorBuffer_wrenA <= 1'b1;
         end

         if (SS_Adr >= 14'd2048 && SS_Adr < 14'(2048 + (1024 * 8))) begin
            sectorBuffers_addrA <= 13'(SS_Adr - 14'd2048);
            sectorBuffers_DataA <= SS_DataWrite;
            sectorBuffers_wrenA <= 1'b1;
         end

         if (SS_Adr == 14'd1024) begin headerIsData <= 1'b1; headerDataSector <= 1'b1; headerDataCheck <= 1'b1; end
         if (SS_Adr == 14'd1027 && SS_DataWrite[31:24] != 8'h02) begin headerDataCheck <= 1'b0; headerDataSector <= 1'b0; end
         if (SS_Adr == 14'd1028 && SS_DataWrite[22] && SS_DataWrite[18] && headerDataCheck) headerIsData <= 1'b0;

      end else begin

         if (ce) begin
            ackRead_data         <= 1'b0;
            UpdateSubchannelDone <= 1'b0;
         end

         readSubchannel <= 1'b0;

         if (readOnDisk) begin
            readOnDisk_buffer <= 1'b1;
            readLBA_buffer    <= readLBA;
         end

         case (sectorFetchState)

            SFETCH_IDLE: begin
               if (readOnDisk_buffer && ce) begin
                  lastReadSector    <= readLBA_buffer;
                  sectorFetchState  <= SFETCH_DELAY;
                  fetchCount        <= '0;
                  fetchDelay        <= 4'd15;
                  readOnDisk_buffer <= 1'b0;
               end
            end

            SFETCH_DELAY: begin // delay to give processing a head start with copy and wait for HPS ack before new request
               if (!cd_hps_ack) begin
                  if (fetchDelay > 4'd0) begin
                     fetchDelay <= fetchDelay - 4'd1;
                  end else if (trackSearchState == TRACKSEARCH_IDLE) begin
                     sectorFetchState <= SFETCH_START;
                     if (trackNumberBCD == 8'h01 && !isAudio)
                        positionInIndex <= 20'(int'(lastReadSector) - int'(startLBA) - PREGAPSIZE);
                     else
                        positionInIndex <= 20'(int'(lastReadSector) - int'(startLBA));
                  end
               end
            end

            SFETCH_START: begin
               if (cd_hps_lba != 32'(lastReadSector)) begin
                  sectorFetchState <= SFETCH_HPSACK;
                  cd_hps_req       <= 1'b1;
               end else begin
                  sectorFetchState <= SFETCH_IDLE;
               end

               cd_hps_lba     <= 32'(lastReadSector);
               cd_hps_lba_sim <= '0;

               readSubchannel <= 1'b1;

               if (
                   (libcryptKey[15] && ((lastReadSector + 2) == 14105 || (lastReadSector + 2) == 14110)) ||
                   (libcryptKey[14] && ((lastReadSector + 2) == 14231 || (lastReadSector + 2) == 14236)) ||
                   (libcryptKey[13] && ((lastReadSector + 2) == 14485 || (lastReadSector + 2) == 14490)) ||
                   (libcryptKey[12] && ((lastReadSector + 2) == 14579 || (lastReadSector + 2) == 14584)) ||
                   (libcryptKey[11] && ((lastReadSector + 2) == 14649 || (lastReadSector + 2) == 14654)) ||
                   (libcryptKey[10] && ((lastReadSector + 2) == 14899 || (lastReadSector + 2) == 14904)) ||
                   (libcryptKey[9]  && ((lastReadSector + 2) == 15056 || (lastReadSector + 2) == 15061)) ||
                   (libcryptKey[8]  && ((lastReadSector + 2) == 15130 || (lastReadSector + 2) == 15135)) ||
                   (libcryptKey[7]  && ((lastReadSector + 2) == 15242 || (lastReadSector + 2) == 15247)) ||
                   (libcryptKey[6]  && ((lastReadSector + 2) == 15312 || (lastReadSector + 2) == 15317)) ||
                   (libcryptKey[5]  && ((lastReadSector + 2) == 15378 || (lastReadSector + 2) == 15383)) ||
                   (libcryptKey[4]  && ((lastReadSector + 2) == 15628 || (lastReadSector + 2) == 15633)) ||
                   (libcryptKey[3]  && ((lastReadSector + 2) == 15919 || (lastReadSector + 2) == 15924)) ||
                   (libcryptKey[2]  && ((lastReadSector + 2) == 16031 || (lastReadSector + 2) == 16036)) ||
                   (libcryptKey[1]  && ((lastReadSector + 2) == 16101 || (lastReadSector + 2) == 16106)) ||
                   (libcryptKey[0]  && ((lastReadSector + 2) == 16167 || (lastReadSector + 2) == 16172))
               ) begin
                  readSubchannel <= 1'b0;
               end

               if (!hasCD) begin
                  cd_hps_req       <= 1'b0;
                  sectorFetchState <= SFETCH_IDLE;
               end
            end

            SFETCH_HPSACK: begin
               if (cd_hps_ack) begin
                  sectorFetchState <= SFETCH_HPSWORD;
                  cd_hps_req       <= 1'b0;
                  peakvolumeL      <= '0;
                  peakvolumeR      <= '0;
               end
            end

            SFETCH_HPSWORD: begin
               if (cd_hps_write) begin
                  sectorFetchState <= SFETCH_HPSDATA;
                  if (positionInIndex >= 0) begin
                     sectorBuffer_DataA[15:0] <= cd_hps_data;
                     if ($signed(cd_hps_data) > peakvolumeL)
                        peakvolumeL <= cd_hps_data;
                  end else begin
                     sectorBuffer_DataA[15:0] <= '0;
                  end
               end
            end

            SFETCH_HPSDATA: begin
               if (cd_hps_write) begin
                  sectorBuffer_addrA <= fetchCount;
                  sectorBuffer_wrenA <= 1'b1;
                  checkData = sectorBuffer_DataA;
                  if (positionInIndex >= 0) begin
                     checkData[31:16] = cd_hps_data;
                     if ($signed(cd_hps_data) > peakvolumeR)
                        peakvolumeR <= cd_hps_data;
                  end else begin
                     checkData[31:16] = '0;
                  end
                  sectorBuffer_DataA <= checkData;

                  if (fetchCount == 10'd587) begin
                     sectorFetchState <= SFETCH_IDLE;
                  end else begin
                     fetchCount       <= fetchCount + 10'd1;
                     sectorFetchState <= SFETCH_HPSWORD;
                  end

                  if (fetchCount == 10'd0) begin headerIsData <= 1'b1; headerDataSector <= 1'b1; headerDataCheck <= 1'b1; end
                  if (fetchCount == 10'd3 && checkData[31:24] != 8'h02) begin headerDataCheck <= 1'b0; headerDataSector <= 1'b0; end
                  if (fetchCount == 10'd4 && checkData[22] && checkData[18] && headerDataCheck) headerIsData <= 1'b0;
               end
            end

            default: ;

         endcase

         // reset cached sector on CD switch
         if (newCD && !newCD_1)
            cd_hps_lba <= '1;

         case (readSubchannelState)

            SSUB_IDLE: ;

            SSUB_START: begin
               nextSubdata[0] <= {1'b0, ~isAudio, 6'b000000}; // index control bits
               nextSubdata[1] <= trackNumberBCD;

               if ((int'(subchannelSector) - int'(startLBA)) >= PREGAPSIZE) begin
                  nextSubdata[2] <= 8'h01; // index number
                  if (!isAudio)
                     subchannelLBAwork <= subchannelSector - startLBA;
                  else
                     subchannelLBAwork <= 19'(int'(subchannelSector) - int'(startLBA) - PREGAPSIZE);
               end else begin
                  nextSubdata[2] <= 8'h00; // index number
                  subchannelLBAwork <= 19'(PREGAPSIZE - (int'(subchannelSector) - int'(startLBA)) - 1);
               end
               readSubchannelState <= SSUB_CALCPOS;
               sub_SecondsHigh     <= '0;
               sub_SecondsLow      <= '0;
               sub_MinutesHigh     <= '0;
               sub_MinutesLow      <= '0;
            end


            SSUB_CALCPOS, SSUB_CALCSECTOR: begin
               if (subchannelLBAwork >= 19'(FRAMES_PER_SECOND)) begin
                  subchannelLBAwork <= subchannelLBAwork - 19'(FRAMES_PER_SECOND);

                  if (sub_SecondsLow < 4'd9) begin
                     sub_SecondsLow <= sub_SecondsLow + 4'd1;
                  end else begin
                     sub_SecondsLow <= '0;
                     if (sub_SecondsHigh < 4'd5) begin
                        sub_SecondsHigh <= sub_SecondsHigh + 4'd1;
                     end else begin
                        sub_SecondsHigh <= '0;
                        if (sub_MinutesLow < 4'd9) begin
                           sub_MinutesLow <= sub_MinutesLow + 4'd1;
                        end else begin
                           sub_MinutesLow  <= '0;
                           sub_MinutesHigh <= sub_MinutesHigh + 4'd1;
                        end
                     end
                  end
               end else begin
                  frameLeft = subchannelLBAwork[6:0];
                  subchannelLBAwork <= '0;
                  if (readSubchannelState == SSUB_CALCPOS) begin
                     readSubchannelState  <= SSUB_CALCSECTOR;
                     subchannelLBAwork    <= subchannelSector;
                     nextSubdata[3]       <= {sub_MinutesHigh, sub_MinutesLow};
                     nextSubdata[4]       <= {sub_SecondsHigh, sub_SecondsLow};
                     nextSubdata[5][7:4]  <= 4'(frameLeft / 7'd10);
                     nextSubdata[5][3:0]  <= 4'(frameLeft % 7'd10);
                     sub_SecondsHigh      <= '0;
                     sub_SecondsLow       <= '0;
                     sub_MinutesHigh      <= '0;
                     sub_MinutesLow       <= '0;
                  end else begin
                     readSubchannelState  <= SSUB_IDLE;
                     UpdateSubchannelDone <= UpdateSubchannel;
                     UpdateSubchannel     <= 1'b0;
                     nextSubdata[7]       <= {sub_MinutesHigh, sub_MinutesLow};
                     nextSubdata[8]       <= {sub_SecondsHigh, sub_SecondsLow};
                     nextSubdata[9][7:4]  <= 4'(frameLeft / 7'd10);
                     nextSubdata[9][3:0]  <= 4'(frameLeft % 7'd10);
                  end
               end
            end

         endcase

         if (readSubchannel || triggerUpdateSubchannel) begin
            readSubchannelState <= SSUB_START;
            if (triggerUpdateSubchannel) begin
               subchannelSector <= physicalLBA;
               UpdateSubchannel <= 1'b1;
            end else begin
               subchannelSector <= lastReadSector + 19'd2;
            end
         end

         case (sectorProcessState)

            SPROC_IDLE: begin
               procReadAddr <= 10'(SECTOR_SYNC_SIZE / 4);
               if (processDataSector && ce) begin
                  sectorProcessState <= SPROC_READHEADER;
                  procReadAddr       <= procReadAddr + 10'd1;
                  procCount          <= '0;
               end else if (processCDDASector && ce) begin
                  procReadAddr       <= '0;
                  procCount          <= '0;
                  sectorProcessState <= SPROC_CDDAFIRST;
               end else if (processSeekHeader && ce) begin
                  sectorProcessState <= SPROC_SEEKREADHEADER;
                  procReadAddr       <= procReadAddr + 10'd1;
               end
            end

            SPROC_SEEKREADHEADER:    begin sectorProcessState <= SPROC_SEEKREADSUBHEADER; header    <= sectorBuffer_DataB; end
            SPROC_SEEKREADSUBHEADER: begin sectorProcessState <= SPROC_IDLE;              subheader <= sectorBuffer_DataB; end

            SPROC_READHEADER: begin
               sectorProcessState <= SPROC_READSUBHEADER;
               header <= sectorBuffer_DataB;
            end

            SPROC_READSUBHEADER: begin
               subheader <= sectorBuffer_DataB;
               sectorProcessState <= SPROC_START;
               if (modeReg[6]) begin // xa_enable
                  if (header[31:24] == 8'h02) begin
                     if (sectorBuffer_DataB[22]) begin // realtime
                        if (sectorBuffer_DataB[18]) begin // audio
                           procReadAddr       <= '0;
                           sectorProcessState <= SPROC_XA_FIRST;
                        end
                     end
                  end
               end
            end

            SPROC_START: begin
               sectorProcessState <= SPROC_FIRST;
               if (modeReg[5]) begin // raw sector read
                  procReadAddr <= 10'(SECTOR_SYNC_SIZE / 4);
                  procSize     <= 10'(RAW_SECTOR_OUTPUT_SIZE / 4);
               end else begin
                  procReadAddr <= 10'((SECTOR_SYNC_SIZE + 12) / 4);
                  procSize     <= 10'(DATA_SECTOR_SIZE / 4);
                  if (header[31:24] != 8'h02)
                     sectorProcessState <= SPROC_IDLE;
               end
            end

            SPROC_FIRST: begin
               sectorProcessState <= SPROC_DATA;
               procReadAddr <= procReadAddr + 10'd1;
               if (sectorBufferSizes[writeSectorPointer] != 10'd0) begin
                  //error <= '1';
               end
               sectorBufferSizes[writeSectorPointer] <= procSize;
               firstSectorPending <= 1'b0;
            end

            SPROC_DATA: begin
               procCount <= procCount + 10'd1;
               if (procReadAddr < 10'd587)
                  procReadAddr <= procReadAddr + 10'd1;
               sectorBuffers_addrA <= {writeSectorPointer, procCount};
               sectorBuffers_DataA <= sectorBuffer_DataB;
               sectorBuffers_wrenA <= 1'b1;
               if (int'(procCount) == int'(procSize) - 1)
                  sectorProcessState <= SPROC_IDLE;
            end

            SPROC_XA_FIRST: begin
               sectorProcessState <= SPROC_XA;
               procReadAddr       <= procReadAddr + 10'd1;
               if (modeReg[3] && ((XaFilterChannel != subheader[15:8]) || XaFilterFile != subheader[7:0])) begin
                  sectorProcessState <= SPROC_IDLE;
               end else begin
                  if (!XaCurrentSet) begin
                     if (subheader[15:8] == 8'hFF && (!modeReg[3] || XaFilterChannel != 8'hFF)) begin
                        sectorProcessState <= SPROC_IDLE;
                     end else begin
                        XaCurrentFile    <= subheader[7:0];
                        XaCurrentChannel <= subheader[15:8];
                        XaCurrentSet     <= 1'b1;
                     end
                  end else if (XaCurrentSet && ((XaCurrentChannel != subheader[15:8]) || XaCurrentFile != subheader[7:0])) begin
                     sectorProcessState <= SPROC_IDLE;
                  end
               end
            end

            SPROC_XA: begin
               procCount <= procCount + 10'd1;
               if (procReadAddr < 10'd587)
                  procReadAddr <= procReadAddr + 10'd1;
               if (procCount == 10'd587) begin
                  sectorProcessState <= SPROC_IDLE;
                  XA_start           <= 1'b1;
               end
               XA_write <= 1'b1;
               XA_data  <= sectorBuffer_DataB;
               XA_addr  <= procCount;
            end

            SPROC_CDDAFIRST: begin
               sectorProcessState <= SPROC_CDDA;
               procReadAddr       <= procReadAddr + 10'd1;
            end

            SPROC_CDDA: begin
               procCount <= procCount + 10'd1;
               if (procReadAddr < 10'd587)
                  procReadAddr <= procReadAddr + 10'd1;
               if (procCount == 10'd587)
                  sectorProcessState <= SPROC_IDLE;
               CDDA_write <= 1'b1;
               CDDA_data  <= sectorBuffer_DataB;
            end

            default: ;

         endcase


         case (copyState)

            COPY_IDLE: begin
               if (copyData && ce) begin
                  copyState         <= COPY_FIRST;
                  copyCount         <= '0;
                  copyReadAddr      <= '0;
                  copyByteCnt       <= 2'd0;
                  copySectorPointer <= readSectorPointer;
                  sectorBufferSizes[readSectorPointer] <= '0;
                  if (sectorBufferSizes[readSectorPointer] == 10'd0)
                     copySize <= 10'(RAW_SECTOR_OUTPUT_SIZE / 4);
                  else
                     copySize <= sectorBufferSizes[readSectorPointer];
               end
            end

            COPY_FIRST: begin
               copyState <= COPY_DATA;
               if (sectorBufferSizes[writeSectorPointer] != 10'd0) // additional irq for missed sector
                  ackRead_data <= 1'b1;
            end

            COPY_DATA: begin
               FifoData_Wr <= 1'b1;
               case (copyByteCnt)
                  2'd0: begin
                     copyByteCnt  <= 2'd1;
                     FifoData_Din <= sectorBuffers_DataB[7:0];
                  end

                  2'd1: begin
                     copyByteCnt  <= 2'd2;
                     FifoData_Din <= sectorBuffers_DataB[15:8];
                  end

                  2'd2: begin
                     copyByteCnt  <= 2'd3;
                     FifoData_Din <= sectorBuffers_DataB[23:16];
                     copyReadAddr <= copyReadAddr + 10'd1;
                  end

                  2'd3: begin
                     copyByteCnt  <= 2'd0;
                     FifoData_Din <= sectorBuffers_DataB[31:24];
                     copyCount    <= copyCount + 10'd1;
                     if (int'(copyCount) == int'(copySize) - 1)
                        copyState <= COPY_IDLE;
                  end
               endcase
            end

            default: ;

         endcase

         // if data fifo is reset while copy is still ongoing, stop copy immidiatly so fifo stays empty
         if (FifoData_reset) begin
            firstSectorPending <= 1'b0;
            if (copyState != COPY_IDLE) begin
               copyState   <= COPY_IDLE;
               FifoData_Wr <= 1'b0;
            end
         end

         if (clearSectorBuffers) begin
            for (int i = 0; i < 8; i++) sectorBufferSizes[i] <= '0;
            firstSectorPending <= 1'b1;
         end

      end

      if (XA_EOF) begin
         XaCurrentFile    <= '0;
         XaCurrentChannel <= '0;
         XaCurrentSet     <= 1'b0;
      end

      if (ClearXACurrentSet)
         XaCurrentSet <= 1'b0;

   end

//##############################################################
//############################### Audio
//##############################################################

   assign XA_reset = reset | softReset | startReading | startPlaying | cmdResetXa | seekOnDiskDrive;

   cd_xa icd_xa (
      .clk1x         (clk1x),
      .reset         (reset),

      .spu_tick      (spu_tick),

      .CDDA_write    (CDDA_write),
      .CDDA_data     (CDDA_data),

      .XA_addr       (XA_addr),
      .XA_data       (XA_data),
      .XA_write      (XA_write),
      .XA_start      (XA_start),
      .XA_reset      (XA_reset),

      .XA_eof        (XA_EOF),

      .cdaudio_left  (cdaudio_left),
      .cdaudio_right (cdaudio_right)
   );

   logic signed [24:0] soundmulfull;
   assign soundmulfull = (soundmul1 * $signed({1'b0, soundmul2})) >>> 7;

   always_ff @(posedge clk1x) begin

      if (spu_tick) begin
         if ((driveState == DRIVE_PLAYING || (driveState == DRIVE_READING && modeReg[0]) || (modeReg[6] && !xa_muted)) && !muted) begin
            cd_volume_step <= 3'd0;
         end else begin
            cd_left  <= '0;
            cd_right <= '0;
         end
      end

      case (cd_volume_step)
         3'd0: begin
            soundmul1 <= cdaudio_left;
            soundmul2 <= cdvol_00;
         end

         3'd1: begin
            soundmul1 <= cdaudio_right;
            soundmul2 <= cdvol_10;
         end

         3'd2: begin
            soundmul1 <= cdaudio_left;
            soundmul2 <= cdvol_01;

            soundsum <= 18'(soundmulresult);
         end

         3'd3: begin
            soundmul1 <= cdaudio_right;
            soundmul2 <= cdvol_11;

            soundsum <= soundsum + 18'(soundmulresult);
         end

         3'd4: begin
            if (soundsum < -18'sd32768)     cd_left <= 16'h8000;
            else if (soundsum > 18'sd32767) cd_left <= 16'h7FFF;
            else                            cd_left <= soundsum[15:0];

            soundsum <= 18'(soundmulresult);
         end

         3'd5: begin
            soundsum <= soundsum + 18'(soundmulresult);
         end

         3'd6: begin
            if (soundsum < -18'sd32768)     cd_right <= 16'h8000;
            else if (soundsum > 18'sd32767) cd_right <= 16'h7FFF;
            else                            cd_right <= soundsum[15:0];
         end

         default: ;
      endcase
      if (cd_volume_step < 3'd7)
         cd_volume_step <= cd_volume_step + 3'd1;

      soundmulresult <= $signed({soundmulfull[24], soundmulfull[15:0]});

   end

//##############################################################
//############################### track infos
//##############################################################

   always_ff @(posedge clk1x) begin

      trackInfo_wrenA <= 1'b0;

      if (reset) begin

         trackSearchState <= TRACKSEARCH_IDLE;

         trackNumberBCD   <= ss_in[15][15:8]; //  x"00";
         trackInfo_addrB  <= ss_in[25][14:8]; // x"00";
         trackNumber      <= ss_in[25][14:8]; // x"00";

         newCD            <= 1'b0;
         newCDCounter     <= '0;

      end else begin

         newCD <= 1'b0;
         if (ce) begin
            if (newCDCounter > 26'd0) begin
               newCDCounter <= newCDCounter - 26'd1;
               newCD        <= 1'b1;
            end
         end

         case (trackSearchState)

            TRACKSEARCH_IDLE: begin
               if (sectorFetchState == SFETCH_IDLE && readOnDisk_buffer && ce) begin
                  trackSearchState <= TRACKSEARCH_READ;
                  trackInfo_addrB  <= 7'd1;
                  trackNumberBCD   <= 8'h01;
               end
            end

            TRACKSEARCH_READ: begin
               trackSearchState <= TRACKSEARCH_CHECK;
            end

            TRACKSEARCH_CHECK: begin
               if (lastReadSector >= startLBA && lastReadSector <= endLBA) begin
                  trackSearchState <= TRACKSEARCH_IDLE;
                  trackNumber      <= trackInfo_addrB;
               end else if (trackNumberBCD == 8'h99) begin
                  trackSearchState <= TRACKSEARCH_IDLE;
                  trackNumberBCD   <= 8'hAA;
                  trackNumber      <= 7'd0;
               end else begin
                  trackSearchState <= TRACKSEARCH_READ;
                  trackInfo_addrB  <= trackInfo_addrB + 7'd1;
                  if (trackNumberBCD[3:0] == 4'h9) begin
                     trackNumberBCD[3:0] <= 4'h0;
                     trackNumberBCD[7:4] <= trackNumberBCD[7:4] + 4'd1;
                  end else begin
                     trackNumberBCD[3:0] <= trackNumberBCD[3:0] + 4'd1;
                  end
               end
            end

            default: ;

         endcase

         if (!trackinfo_write && !FifoParam_Empty) begin

            trackInfo_addrA <= 7'(FifoParam_Dout[6:4] * 8 + FifoParam_Dout[6:4] * 2 + FifoParam_Dout[3:0]);

         end

      end

      // Track info (the TOC of the inserted disc) from the HPS. Taken also while the console is
      // in reset: the HPS sends it when a disc is mounted, which can be during a core reset (BIOS
      // load, main RAM clear after reset); a dropped TOC leaves the old / empty track table.
      if (trackinfo_write) begin

            newCDCounter <= '1;

            // header
            if (trackinfo_addr == 9'd0) begin
               //trackcount    <= trackinfo_data(7 downto 0);
               trackcountBCD <= trackinfo_data[15:8];
            end

            //if (to_integer(unsigned(trackinfo_addr)) = 1) then
            //   totalLBAs <= to_integer(unsigned(trackinfo_data(18 downto 0)));
            //end if;

            if (trackinfo_addr == 9'd2) begin
               totalSecondsBCD <= trackinfo_data[7:0];
               totalMinutesBCD <= trackinfo_data[15:8];
            end

            if (trackinfo_addr == 9'd3) begin
               libcryptKey <= trackinfo_data[15:0];
               region_out  <= trackinfo_data[17:16];
               resetFromCD <= trackinfo_data[18] & ~LIDopen;
            end

            // tracks
            if (trackinfo_addr[1:0] == 2'b00)
               trackInfo_DataA[18:0]  <= trackinfo_data[18:0]; // lbaStart
            if (trackinfo_addr[1:0] == 2'b01)
               trackInfo_DataA[37:19] <= trackinfo_data[18:0]; // lbaEnd
            if (trackinfo_addr[1:0] == 2'b10) begin
               trackInfo_DataA[45:38] <= trackinfo_data[7:0];  // secondsBCD
               trackInfo_DataA[53:46] <= trackinfo_data[15:8]; // minutesBCD
               trackInfo_DataA[54]    <= trackinfo_data[16];   // isAudio
               if (trackinfo_addr == 9'd6)
                  isAudioCD <= trackinfo_data[16];
            end
            if (trackinfo_addr[1:0] == 2'b11) begin
               trackInfo_addrA <= trackinfo_addr[8:2];
               trackInfo_wrenA <= 1'b1;
            end

      end

   end

   assign startLBA   = trackInfo_DataOutB[18:0];
   assign endLBA     = trackInfo_DataOutB[37:19];
   assign isAudio    = trackInfo_DataOutB[54];

   assign secondsBCD = trackInfo_DataOutA[45:38];
   assign minutesBCD = trackInfo_DataOutA[53:46];

   dpram #(
      .addr_width (7),
      .data_width (55)
   ) iramTrackInfos (
      .clock_a   (clk1x),
      .clken_a   (1'b1),
      .address_a (trackInfo_addrA),
      .data_a    (trackInfo_DataA),
      .wren_a    (trackInfo_wrenA),
      .q_a       (trackInfo_DataOutA),

      .clock_b   (clk1x),
      .clken_b   (1'b1),
      .address_b (trackInfo_addrB),
      .data_b    (55'd0),
      .wren_b    (1'b0),
      .q_b       (trackInfo_DataOutB)
   );

//##############################################################
//############################### savestates
//##############################################################

   always_ff @(posedge clk1x) begin

      if (SS_reset) begin

         ss_in     <= '0;

         ss_in[13] <= 32'h00002010; // pendingDriveIRQ & nextCmd & modeReg & internalStatus

         ss_in[21] <= 32'h00000018; // CDROM_IRQFLAG & CDROM_IRQENA & CDROM_STATUS;

         ss_in[23] <= 32'h80000080; //  CD Volume;
         ss_in[24] <= 32'h80000080; //  CD Volume;

         ss_in[25] <= 32'h001F0000; //  lastreportCDDA & trackNumber & currentTrackBCD;

      end else if (SS_wren && SS_Adr < 14'd128) begin
         ss_in[SS_Adr[6:0]] <= SS_DataWrite;
      end

      if (cmd_busy || working || (driveBusy && driveDelay < 27'd1024))
         ss_idle_timeout <= 3'd7;
      else if (ss_idle_timeout > 3'd0)
         ss_idle_timeout <= ss_idle_timeout - 3'd1;

      SS_idle <= 1'b0;
      if ((FifoParam_Empty || ss_timeout[23]) && (FifoResponse_Empty || ss_timeout[23]) && !cmd_busy && !working && ss_idle_timeout == 3'd0 &&
          sectorFetchState == SFETCH_IDLE && !readOnDisk && !readOnDisk_buffer && readSubchannelState == SSUB_IDLE && sectorProcessState == SPROC_IDLE && copyState == COPY_IDLE) begin
         SS_idle <= 1'b1;
         if (FifoParam_Empty && FifoResponse_Empty)
            ss_timeout <= '0;
      end

      Pause_idle_cd <= 1'b1;

      if (!ss_timeout[23])
         ss_timeout <= ss_timeout + 24'd1;

      SS_rden_sectorbuffer <= 1'b0;
      if (SS_rden && SS_Adr >= 14'd1024 && SS_Adr < 14'(1024 + (RAW_SECTOR_SIZE / 4)))
         SS_rden_sectorbuffer <= 1'b1;

      SS_rden_sectorbuffers <= 1'b0;
      if (SS_rden && SS_Adr >= 14'd2048 && SS_Adr < 14'(2048 + (1024 * 8)))
         SS_rden_sectorbuffers <= 1'b1;

      if (SS_rden_sectorbuffer)
         SS_DataRead <= sectorBuffer_DataB;
      else if (SS_rden_sectorbuffers)
         SS_DataRead <= sectorBuffers_DataB;
      else if (SS_rden && SS_Adr < 14'd128)
         SS_DataRead <= ss_out[SS_Adr[6:0]];

   end

endmodule
