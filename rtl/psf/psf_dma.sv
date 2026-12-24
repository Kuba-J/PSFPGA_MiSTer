// Based on PSX_MiSTer rtl/dma.vhd (Robert Peip, GPLv2), modified for PSFPGA.

module psf_dma (
   input  logic        clk1x,
   input  logic        clk3x,
   input  logic        clk3xIndex,
   input  logic        ce,
   input  logic        reset,

   output logic        errorCHOP,
   output logic        errorDMACPU,
   output logic        errorDMAFIFO,

   input  logic        TURBO,
   input  logic        TURBO_CACHE,
   input  logic        ram8mb,
   input  logic        ignoreCDTiming,

   input  logic        canDMA,
   input  logic        ram_write_idle,
   input  logic        cpuPaused,
   input  logic        cpuBusReleased,
   output logic        dmaRequest,
   output logic        dmaStallCPU,
   output logic        dmaOn,
   output logic        irqOut,

   output logic [22:0] ram_Adr = '0,
   output logic  [2:0] ram_cnt,
   input  logic  [2:0] pf_ch,          // channel for read-ahead
   output logic [23:0] pf_madr,
   output logic [31:0] pf_bcr,
   output logic        ram_ena = 1'b0,

   input  logic        dma_wr,
   input  logic        dma_reqprocessed,
   input  logic [31:0] dma_data,

   output logic [22:0] ram_dmafifo_adr,
   output logic [31:0] ram_dmafifo_data,
   output logic        ram_dmafifo_empty,
   input  logic        ram_dmafifo_read,

   output logic [20:0] dma_cache_Adr,
   output logic [31:0] dma_cache_data,
   output logic        dma_cache_write,

   input  logic        gpu_dmaRequest,
   input  logic        gpu_dmaDrawActive,
   input  logic        gpu_dmaCopy,
   output logic        DMA_GPU_waiting,
   output logic        DMA_GPU_writeEna = 1'b0,
   output logic        DMA_GPU_readEna,
   output logic [31:0] DMA_GPU_write,
   input  logic [31:0] DMA_GPU_read,

   input  logic        mdec_dmaWriteRequest,
   input  logic        mdec_dmaReadRequest,
   output logic        DMA_MDEC_writeEna = 1'b0,
   output logic        DMA_MDEC_readEna,
   output logic [31:0] DMA_MDEC_write,
   input  logic [31:0] DMA_MDEC_read,

   input  logic [13:0] cd_memctrl,
   input  logic  [3:0] com0_delay,
   output logic        DMA_CD_readEna,
   input  logic  [7:0] DMA_CD_read,

   input  logic        spu_timing_on,
   input  logic  [3:0] spu_timing_value,

   input  logic        spu_dmaRequest,
   output logic        DMA_SPU_writeEna = 1'b0,
   output logic        DMA_SPU_readEna,
   output logic [15:0] DMA_SPU_write,
   input  logic [15:0] DMA_SPU_read,

   input  logic  [6:0] bus_addr,
   input  logic [31:0] bus_dataWrite,
   input  logic        bus_read,
   input  logic        bus_write,
   output logic [31:0] bus_dataRead,

   input  logic        loading_savestate,
   input  logic        SS_reset,
   input  logic [31:0] SS_DataWrite,
   input  logic  [5:0] SS_Adr,
   input  logic        SS_wren,
   input  logic        SS_rden,
   output logic [31:0] SS_DataRead,
   output logic        SS_idle,

   input  logic        dev_stall_ch1,
   input  logic        dev_stall_ch2,
   input  logic        dev_stall_ch4,
   input  logic        spu_wr_stall,
   output logic  [2:0] st_activeChannel,
   output logic        st_toDevice,
   output logic        st_working,
   output logic [16:0] st_wordcount,
   output logic  [1:0] st_syncMode,        // CHCR sync mode of the active channel (0 = manual)
   output logic  [6:0] st_fifoInLevel,
   output logic        st_write_pipe_busy,
   output logic        st_write_near_empty,
   output logic [31:0] dbg_dicr,
   output logic [31:0] dbg_chcr1,
   output logic        dbg_dma1_complete = 1'b0
);

   localparam logic [2:0] OFF        = 3'd0;
   localparam logic [2:0] STARTING   = 3'd1;
   localparam logic [2:0] READHEADER = 3'd2;
   localparam logic [2:0] CHAINNEXT  = 3'd3;
   localparam logic [2:0] SLOWDOWN   = 3'd4;
   localparam logic [2:0] WORKING    = 3'd5;
   localparam logic [2:0] STOPPING   = 3'd6;
   localparam logic [2:0] PAUSING    = 3'd7;

   logic  [2:0] dmaState = OFF;

   // dmaArray(0 to 6): one array per record field
   logic [23:0] dmaArray_D_MADR          [0:6];
   logic [31:0] dmaArray_D_BCR           [0:6];
   logic [31:0] dmaArray_D_CHCR          [0:6];
   logic        dmaArray_request         [0:6];
   logic        dmaArray_timeupPending   [0:6];
   logic        dmaArray_requestsPending [0:6];
   logic        dmaArray_channelOn       [0:6];
   logic        dmaArray_chopwaiting     [0:6];
   logic  [7:0] dmaArray_chopwaitcount   [0:6];

   // dmaSettings (only the used fields)
   logic [23:0] dmaSettings_D_MADR;
   logic [31:0] dmaSettings_D_BCR;
   logic [31:0] dmaSettings_D_CHCR;

   logic [31:0] DPCR;
   logic [23:0] DICR;
   logic [31:0] DICR_readback;
   logic  [6:0] DICR_IRQs;

   logic  [6:0] triggerDMA;
   logic  [2:0] triggerchannel;      // 0..6

   logic        readStall;
   logic        dma1_word;
   logic        dma1_cancel;
   logic        dma1_done_pending = 1'b0;
   logic        fifoOut_Wr_prev   = 1'b0;

   logic  [1:0] wordAccu          = 2'd0;  // 0..3
   logic [23:0] DMA_CD_read_accu;
   logic [15:0] DMA_SPU_read_accu;
   logic  [4:0] slowcnt;                   // 0..24

   logic        isOn;
   logic  [2:0] activeChannel;             // 0..6
   logic        paused;
   logic        gpupaused;
   logic [16:0] wordcount;
   logic        toDevice;
   logic        directionNeg;
   logic [23:0] nextAddr;
   logic        linkedNodeSingle  = 1'b0;
   logic        gpuDrawMeta       = 1'b0;
   logic        gpuDrawSync       = 1'b0;
   logic  [1:0] linkedExtraWords  = 2'd0;  // 0..3
   logic [15:0] blocksleft;

   logic  [7:0] chopsize;
   logic  [7:0] chopwaittime;

   logic        autoread          = 1'b0;
   logic        useDataDirect     = 1'b0;

   logic [16:0] requestedDwords;           // 0..65536
   logic [16:0] requiredDwords;            // 0..65536
   logic  [2:0] ram_cnt_sent      = '0;

   logic        fifoIn_reset      = 1'b0;
   logic [31:0] fifoIn_Din;
   logic        fifoIn_Wr;
   logic        fifoIn_Full;
   logic [31:0] fifoIn_Dout;
   logic        fifoIn_Rd;
   logic        fifoIn_Empty;
   logic        fifoIn_Valid;
   logic        fifoIn_Valid_1;
   logic  [6:0] fifoIn_level      = '0;

   logic        fifoOut_reset     = 1'b0;
   logic [52:0] fifoOut_Din;
   logic        fifoOut_Wr;
   logic        fifoOut_Wr_3x;
   logic        fifoOut_Full;
   logic        fifoOut_NearFull_3x;
   logic        fifoOut_NearFull;
   logic [52:0] fifoOut_Dout;
   logic        fifoOut_Empty;
   logic        fifoOut_NearEmpty_3x;
   logic        fifoOut_NearEmpty;
   logic        fifoOut_done;
   logic        rep_done;

   // REPRODUCIBLEDMATIMING
   logic [19:0] REP_counter;               // 0..1048575
   logic [19:0] REP_target;                // 0..1048575
   logic  [6:0] REP_refresh;               // 0..127
   logic        REP_required;

   // savestates
   logic [31:0] ss_out [0:63];

   assign toDevice = dmaSettings_D_CHCR[0];
   assign pf_madr  = dmaArray_D_MADR[pf_ch];
   assign pf_bcr   = dmaArray_D_BCR[pf_ch];

   always_comb begin
      // up to 4 words per request
      if      ( directionNeg && ram_Adr[9:2] == 8'h01)          ram_cnt = 3'b000;
      else if ( directionNeg && ram_Adr[9:2] == 8'h02)          ram_cnt = 3'b001;
      else if ( directionNeg && ram_Adr[9:2] == 8'h03)          ram_cnt = 3'b010;
      else if (!directionNeg && ram_Adr[9:2] == 8'hFF)          ram_cnt = 3'b000;
      else if (!directionNeg && ram_Adr[9:2] == 8'hFE)          ram_cnt = 3'b001;
      else if (!directionNeg && ram_Adr[9:2] == 8'hFD)          ram_cnt = 3'b010;
      else                                                      ram_cnt = 3'b011;
   end

   // a block to RAM holds the bus until its data is written
   assign dmaOn = (((dmaState == PAUSING && (toDevice || dmaSettings_D_CHCR[10:9] != 2'b01)) || dmaState == STOPPING) &&
                   fifoOut_done && (TURBO || rep_done)) ? 1'b0 :
                  (dmaState != OFF);

   // To RAM: hold the bus until the last word leaves the FIFO.
   // The bridge keeps the CPU off RAM until it is written.
   assign fifoOut_done = toDevice ? fifoOut_NearEmpty : (!fifoOut_Wr && !fifoOut_Wr_prev);

   // device -> RAM takes one clock longer, OTC does not
   assign rep_done = (toDevice || activeChannel == 3'd6) ? (REP_counter >= REP_target)
                                                       : (REP_counter >  REP_target);

   assign DICR_readback[5:0]   = DICR[5:0];
   assign DICR_readback[14:6]  = 9'b000000000;
   assign DICR_readback[23:15] = DICR[23:15];
   assign DICR_readback[30:24] = DICR_IRQs;
   assign DICR_readback[31]    = DICR[15] || (DICR[23] && DICR_IRQs != 7'b0000000);

   assign irqOut    = DICR_readback[31];
   assign dbg_dicr  = DICR_readback;
   assign dbg_chcr1 = dmaArray_D_CHCR[1];

   assign dma1_cancel = (activeChannel == 3'd1 && !toDevice &&
      (dmaState == STARTING || dmaState == WORKING || dmaState == SLOWDOWN || dmaState == PAUSING) &&
      (!dmaArray_D_CHCR[1][24] ||
       (bus_write && bus_addr[6:4] == 3'b001 && bus_addr[3] && !bus_dataWrite[24])));
   assign dma1_word = (ce && dmaState == WORKING && activeChannel == 3'd1 &&
      !toDevice && !dma1_cancel && !fifoOut_NearFull &&
      !readStall && wordcount != 17'd0);
   assign DMA_MDEC_readEna = dma1_word;

   assign DMA_GPU_waiting = (dmaOn && activeChannel == 3'd2) || (DPCR[(2 * 4) + 3] && dmaArray_D_CHCR[2][24]);

   assign DMA_GPU_readEna = (dmaState == WORKING && !fifoOut_NearFull && activeChannel == 3'd2 && !toDevice && !readStall);

   assign DMA_CD_readEna  = (dmaState == WORKING && !fifoOut_NearFull && activeChannel == 3'd3 && !toDevice);

   assign DMA_SPU_readEna = (dmaState == WORKING && !fifoOut_NearFull && activeChannel == 3'd4 && !toDevice && !readStall);

   assign readStall = (activeChannel == 3'd1 && !toDevice && dev_stall_ch1) ||
                      (activeChannel == 3'd2 && !toDevice && dev_stall_ch2) ||
                      (activeChannel == 3'd4 && !toDevice && dev_stall_ch4);

   assign chopsize     = 8'd1 << dmaSettings_D_CHCR[18:16];
   assign chopwaittime = 8'd1 << dmaSettings_D_CHCR[22:20];

   always_comb begin
      for (int i = 0; i < 64; i++) ss_out[i] = '0;
      for (int i = 0; i < 7; i++) begin
         ss_out[28 + i][23:0] = dmaArray_D_MADR[i];
         ss_out[35 + i]       = dmaArray_D_BCR[i];
         ss_out[42 + i]       = dmaArray_D_CHCR[i];
         ss_out[19 + i][8]    = dmaArray_request[i];
         ss_out[19 + i][9]    = dmaArray_requestsPending[i];
         ss_out[19 + i][10]   = dmaArray_timeupPending[i];
         ss_out[19 + i][11]   = dmaArray_channelOn[i];
      end

      ss_out[26]        = DPCR;
      ss_out[27][23:0]  = DICR;
      ss_out[27][30:24] = DICR_IRQs;
      ss_out[27][31]    = DICR_readback[31];

      ss_out[4][7:0]    = DMA_GPU_waiting ? 8'h07 : 8'h00;
      ss_out[4][8]      = isOn;
      ss_out[2][18:16]  = activeChannel;
      ss_out[4][9]      = paused;
      ss_out[4][10]     = gpupaused;
   end

   logic  [2:0] channel;
   logic        triggerNew;
   logic  [2:0] triggerPrio;
   logic        checkIRQ;
   logic  [8:0] addtime;          // 0..511

   always @(posedge clk1x) begin

      gpuDrawMeta <= gpu_dmaDrawActive;
      gpuDrawSync <= gpuDrawMeta;

      fifoIn_reset  <= 1'b0;
      fifoOut_reset <= 1'b0;

      fifoOut_Wr_prev   <= fifoOut_Wr;
      fifoOut_Wr        <= 1'b0;
      dbg_dma1_complete <= 1'b0;

      fifoIn_Valid   <= fifoIn_Rd;
      fifoIn_Valid_1 <= fifoIn_Valid;

      if (cpuPaused)
         REP_counter <= REP_counter + 20'd1;
      else
         REP_counter <= 20'd0;

      errorCHOP    <= 1'b0;
      errorDMACPU  <= 1'b0;
      errorDMAFIFO <= 1'b0;

      fifoOut_NearFull  <= fifoOut_NearFull_3x;
      fifoOut_NearEmpty <= fifoOut_NearEmpty_3x;

      if (reset) begin

         if (!loading_savestate) begin

            for (int i = 0; i < 7; i++) begin
               dmaArray_D_MADR[i]          <= '0;
               dmaArray_D_BCR[i]           <= '0;
               dmaArray_D_CHCR[i]          <= '0;
               dmaArray_request[i]         <= 1'b0;
               dmaArray_requestsPending[i] <= 1'b0;
               dmaArray_timeupPending[i]   <= 1'b0;
               dmaArray_channelOn[i]       <= 1'b0;
            end

            DPCR          <= 32'h07654321;
            DICR          <= '0;
            DICR_IRQs     <= '0;

            isOn          <= 1'b0;
            activeChannel <= 3'd0;
            paused        <= 1'b0;
            gpupaused     <= 1'b0;

         end

         dmaState          <= OFF;
         dmaRequest        <= 1'b0;
         ram_ena           <= 1'b0;
         ram_cnt_sent      <= '0;
         gpuDrawMeta       <= 1'b0;
         gpuDrawSync       <= 1'b0;
         autoread          <= 1'b0;
         fifoIn_reset      <= 1'b1;
         fifoOut_reset     <= 1'b1;
         dma1_done_pending <= 1'b0;
         fifoOut_Wr_prev   <= 1'b0;
         triggerDMA        <= '0;

         for (int i = 0; i < 7; i++) begin
            dmaArray_chopwaiting[i]   <= 1'b0;
            dmaArray_chopwaitcount[i] <= '0;
         end

      end else if (SS_wren) begin

         for (int i = 0; i < 7; i++) begin
            if (SS_Adr == 28 + i) dmaArray_D_MADR[i]          <= SS_DataWrite[23:0];
            if (SS_Adr == 35 + i) dmaArray_D_BCR[i]           <= SS_DataWrite;
            if (SS_Adr == 42 + i) dmaArray_D_CHCR[i]          <= SS_DataWrite;
            if (SS_Adr == 19 + i) dmaArray_request[i]         <= SS_DataWrite[8];
            if (SS_Adr == 19 + i) dmaArray_requestsPending[i] <= SS_DataWrite[9];
            if (SS_Adr == 19 + i) dmaArray_timeupPending[i]   <= SS_DataWrite[10];
            if (SS_Adr == 19 + i) dmaArray_channelOn[i]       <= SS_DataWrite[11];
         end

         if (SS_Adr == 6'd26) DPCR          <= SS_DataWrite;
         if (SS_Adr == 6'd27) DICR          <= SS_DataWrite[23:0];
         if (SS_Adr == 6'd27) DICR_IRQs     <= SS_DataWrite[30:24];

         if (SS_Adr == 6'd4)  isOn          <= SS_DataWrite[8];
         if (SS_Adr == 6'd2)  activeChannel <= SS_DataWrite[18:16];
         if (SS_Adr == 6'd4)  paused        <= SS_DataWrite[9];
         if (SS_Adr == 6'd4)  gpupaused     <= SS_DataWrite[10];

      end else if (ce) begin

         ram_ena           <= 1'b0;

         DMA_MDEC_writeEna <= 1'b0;
         DMA_GPU_writeEna  <= 1'b0;
         DMA_SPU_writeEna  <= 1'b0;
         if (fifoIn_Valid_1 && DMA_SPU_writeEna) begin
            DMA_SPU_writeEna <= 1'b1;
            DMA_SPU_write    <= fifoIn_Dout[31:16];
         end

         bus_dataRead      <= '0;

         channel = bus_addr[6:4];

         dmaArray_request[0] <= mdec_dmaWriteRequest;
         dmaArray_request[1] <= mdec_dmaReadRequest;
         dmaArray_request[2] <= gpu_dmaRequest;
         dmaArray_request[3] <= 1'b1;
         dmaArray_request[4] <= spu_dmaRequest;
         dmaArray_request[5] <= 1'b0;
         dmaArray_request[6] <= 1'b1;

         // triggers from modules
         triggerDMA <= '0;
         if (dmaArray_D_CHCR[0][28] || mdec_dmaWriteRequest) triggerDMA[0] <= 1'b1;
         if (dmaArray_D_CHCR[1][28] || mdec_dmaReadRequest)  triggerDMA[1] <= 1'b1;
         if (dmaArray_D_CHCR[2][28] || gpu_dmaRequest)       triggerDMA[2] <= 1'b1;
         if (dmaArray_D_CHCR[3][28])                         triggerDMA[3] <= 1'b1;
         if (dmaArray_D_CHCR[4][28] || spu_dmaRequest)       triggerDMA[4] <= 1'b1;
         if (dmaArray_D_CHCR[6][28])                         triggerDMA[6] <= 1'b1;

         // bus read
         if (bus_read) begin
            if (channel < 3'd7) begin
               case (bus_addr[3:2])
                  2'b00:        bus_dataRead <= {8'h00, dmaArray_D_MADR[channel]};
                  2'b01:        bus_dataRead <= dmaArray_D_BCR[channel];
                  2'b10, 2'b11: bus_dataRead <= dmaArray_D_CHCR[channel];
               endcase
            end else begin
               case (bus_addr[3:2])
                  2'b00:   bus_dataRead <= DPCR;
                  2'b01:   bus_dataRead <= DICR_readback;
                  default: bus_dataRead <= '1;
               endcase
            end
         end

         // bus write
         if (bus_write) begin
            if (channel < 3'd7) begin
               case (bus_addr[3:2])
                  2'b00: dmaArray_D_MADR[channel] <= bus_dataWrite[23:0];
                  2'b01: dmaArray_D_BCR[channel]  <= bus_dataWrite;
                  2'b10, 2'b11: begin
                     dmaArray_D_CHCR[channel][1:0]   <= bus_dataWrite[1:0];
                     dmaArray_D_CHCR[channel][10:8]  <= bus_dataWrite[10:8];
                     dmaArray_D_CHCR[channel][18:16] <= bus_dataWrite[18:16];
                     dmaArray_D_CHCR[channel][22:20] <= bus_dataWrite[22:20];
                     dmaArray_D_CHCR[channel][24]    <= bus_dataWrite[24];
                     dmaArray_D_CHCR[channel][30:28] <= bus_dataWrite[30:28];
                     if (!bus_dataWrite[24]) begin
                        dmaArray_channelOn[channel] <= 1'b0;
                        if (channel == 3'd1)
                           dmaArray_chopwaiting[1] <= 1'b0;
                     end
                     triggerDMA[channel] <= 1'b0;

                     if (channel == 3'd2 && bus_dataWrite[10:9] == 2'b10) begin
                        dmaArray_chopwaiting[2]   <= 1'b1;
                        dmaArray_chopwaitcount[2] <= 8'h0A;
                     end
                  end
               endcase
            end else begin
               case (bus_addr[3:2])
                  2'b00: begin
                     DPCR <= bus_dataWrite;
                  end
                  2'b01: begin
                     DICR[5:0]   <= bus_dataWrite[5:0];
                     DICR[14:6]  <= '0;
                     DICR[15]    <= bus_dataWrite[15];
                     DICR[23:16] <= bus_dataWrite[23:16];
                     DICR_IRQs   <= DICR_IRQs & ~bus_dataWrite[30:24];
                  end
                  default: ;
               endcase
            end
         end

         // trigger
         triggerNew  = 1'b0;
         triggerPrio = 3'b111;
         if (dmaState == OFF && !bus_write && !bus_read) begin
            for (int i = 0; i < 7; i++) begin
               if (triggerDMA[i] && !dmaArray_chopwaiting[i]) begin
                  if ((DPCR[(i * 4) + 3] && dmaArray_D_CHCR[i][24]) || dmaArray_channelOn[i]) begin // enable + start or already on(retrigger after busy)

                     if (!triggerNew || (DPCR[(i * 4) +: 3] <= triggerPrio)) begin
                        triggerNew      = 1'b1;
                        triggerchannel <= 3'(i);
                        triggerPrio     = DPCR[(i * 4) +: 3];
                     end

                  end
               end
            end
         end
         dmaRequest <= triggerNew;

         // accu
         if (DMA_CD_readEna) begin
            case (wordAccu)
               2'd0: wordAccu <= 2'd3;
               2'd1: begin wordAccu <= 2'd0; DMA_CD_read_accu[23:16] <= DMA_CD_read; end
               2'd2: begin wordAccu <= 2'd1; DMA_CD_read_accu[15:8]  <= DMA_CD_read; end
               2'd3: begin wordAccu <= 2'd2; DMA_CD_read_accu[7:0]   <= DMA_CD_read; end
            endcase
         end

         if (DMA_SPU_readEna) begin
            case (wordAccu)
               2'd0: wordAccu <= 2'd1;
               2'd1: begin wordAccu <= 2'd0; DMA_SPU_read_accu <= DMA_SPU_read; end
               default: ;
            endcase
         end

         // chopping wait
         for (int i = 0; i < 7; i++) begin
            if (dmaArray_chopwaiting[i] && !cpuPaused &&
                (dmaArray_D_CHCR[i][10:9] != 2'b01 ||
                 (dmaState == OFF && cpuBusReleased))) begin
               if (dmaArray_chopwaitcount[i] > 8'd1) begin
                  dmaArray_chopwaitcount[i] <= dmaArray_chopwaitcount[i] - 8'd1;
               end else begin
                  dmaArray_chopwaiting[i]   <= 1'b0;
                  dmaArray_chopwaitcount[i] <= '0;
               end
            end
         end

         if (dmaState != OFF && (bus_write || bus_read))
            errorDMACPU <= 1'b1;

         if (fifoIn_Full || fifoOut_Full)
            errorDMAFIFO <= 1'b1;


         if (dmaState == WORKING && TURBO_CACHE && !toDevice)
            dmaStallCPU <= 1'b1;
         else if (fifoOut_Empty)
            dmaStallCPU <= 1'b0;

         if (dma1_cancel) begin
            // Preserve writes already accepted by the bridge. STOPPING will
            dma1_done_pending       <= 1'b0;
            dmaArray_channelOn[1]   <= 1'b0;
            dmaArray_chopwaiting[1] <= 1'b0;
            dmaArray_D_MADR[1]      <= dmaSettings_D_MADR;
            dmaArray_D_BCR[1]       <= dmaSettings_D_BCR;
            triggerDMA[1]           <= 1'b0;
            autoread                <= 1'b0;
            ram_ena                 <= 1'b0;
            REP_required            <= 1'b0;
            dmaState                <= STOPPING;
         end else begin
         case (dmaState)

            OFF: begin
               fifoIn_reset    <= 1'b1;
               requestedDwords <= '0;

               if (dmaRequest && canDMA && !bus_write && !bus_read &&
                   (triggerchannel != 3'd1 || (dmaArray_D_CHCR[1][24] &&
                    (mdec_dmaReadRequest || dmaArray_D_CHCR[1][28])))) begin
                  dmaArray_requestsPending[triggerchannel] <= 1'b0;
                  dmaArray_timeupPending[triggerchannel]   <= 1'b0;
                  dmaArray_D_CHCR[triggerchannel][28]      <= 1'b0;
                  dmaArray_channelOn[triggerchannel]       <= 1'b1;

                  dma1_done_pending <= 1'b0;
                  dmaState          <= STARTING;
                  isOn              <= 1'b1;
                  activeChannel     <= triggerchannel;

                  // the next block of the same transfer keeps the refresh count
                  if (!dmaArray_channelOn[triggerchannel] || dmaArray_D_CHCR[triggerchannel][10:9] != 2'b01)
                     REP_refresh    <= 7'd0;

                  dmaSettings_D_CHCR <= dmaArray_D_CHCR[triggerchannel];
                  dmaSettings_D_MADR <= dmaArray_D_MADR[triggerchannel];
                  dmaSettings_D_BCR  <= dmaArray_D_BCR[triggerchannel];

                  if (dmaArray_D_CHCR[triggerchannel][0]) begin
                     ram_ena <= 1'b1;
                     ram_Adr <= {dmaArray_D_MADR[triggerchannel][22:2], 2'b00};
                  end

                  directionNeg <= 1'b0;
                  if (!dmaArray_D_CHCR[triggerchannel][10] && dmaArray_D_CHCR[triggerchannel][1])
                     directionNeg <= 1'b1;

               end
            end

            STARTING: begin

               wordAccu <= 2'd0;
               if (activeChannel == 3'd3)
                  wordAccu <= 2'd3;
               if (activeChannel == 3'd4)
                  wordAccu <= 2'd1;

               useDataDirect <= 1'b0;
               if (activeChannel == 3'd0 || activeChannel == 3'd2)
                  useDataDirect <= 1'b1;

               REP_required <= 1'b1;
               if (!toDevice) begin
                  REP_target <= 20'd3;
                  if (activeChannel == 3'd3)
                     REP_target <= 20'd2;
                  if (activeChannel == 3'd4)
                     REP_target <= 20'd2;
               end else begin
                  REP_target <= 20'd3;
                  if (activeChannel == 3'd4)
                     REP_target <= 20'd5;
               end

               if (dmaSettings_D_CHCR[8] && activeChannel != 3'd3 && activeChannel != 3'd6)
                  errorCHOP <= 1'b1;

               case (dmaSettings_D_CHCR[10:9])
                  2'b00: begin // manual
                     if (dmaSettings_D_CHCR[8]) begin // chopping
                        wordcount      <= 17'(chopsize);
                        requiredDwords <= 17'(chopsize);
                        if (dmaSettings_D_BCR[15:0] == 16'd0) begin
                           dmaSettings_D_BCR[16:0] <= 17'h10000 - 17'(chopsize);
                        end else if (dmaSettings_D_BCR[15:0] > 16'(chopsize)) begin
                           dmaSettings_D_BCR[15:0] <= dmaSettings_D_BCR[15:0] - 16'(chopsize);
                        end else begin
                           wordcount               <= {1'b0, dmaSettings_D_BCR[15:0]};
                           requiredDwords          <= 17'(dmaSettings_D_BCR[15:0]);
                           dmaSettings_D_BCR[15:0] <= '0;
                        end
                     end else begin
                        if (dmaSettings_D_BCR[15:0] == 16'd0) begin
                           wordcount      <= {1'b1, 16'h0000};
                           requiredDwords <= 17'h10000;
                        end else begin
                           wordcount      <= {1'b0, dmaSettings_D_BCR[15:0]};
                           requiredDwords <= 17'(dmaSettings_D_BCR[15:0]);
                        end
                     end
                  end

                  2'b01: begin // request
                     blocksleft <= dmaSettings_D_BCR[31:16] - 16'd1;
                     if (activeChannel == 3'd1 && !toDevice && dmaSettings_D_BCR[15:0] == 16'd0) begin
                        wordcount      <= {1'b1, 16'h0000};
                        requiredDwords <= 17'h10000;
                     end else begin
                        wordcount      <= {1'b0, dmaSettings_D_BCR[15:0]};
                        requiredDwords <= 17'(dmaSettings_D_BCR[15:0]);
                     end
                  end

                  default: ;
               endcase

               if (!toDevice) begin // from device -> can start immidiatly
                  case (dmaSettings_D_CHCR[10:9])
                     2'b00: begin // manual
                        dmaState <= WORKING;
                     end

                     2'b01: begin // request
                        dmaState <= WORKING;
                     end

                     2'b10: begin // linked list -> forbidden
                        dmaState <= OFF;
                        isOn     <= 1'b0;
                     end

                     default: begin
                        dmaState <= OFF;
                        isOn     <= 1'b0;
                     end
                  endcase
               end else begin
                  case (dmaSettings_D_CHCR[10:9])
                     2'b00: begin // manual
                        dmaState <= WORKING;
                        autoread <= 1'b1;
                     end

                     2'b01: begin // request
                        dmaState <= WORKING;
                        autoread <= 1'b1;
                     end

                     2'b10: begin // linked list
                        dmaState <= READHEADER;
                     end

                     default: begin
                        dmaState <= OFF;
                        isOn     <= 1'b0;
                     end
                  endcase
               end
            end

            READHEADER: begin
               if (dma_wr) begin
                  nextAddr <= dma_data[23:0];
                  if (dma_data[31:24] == 8'h01)
                     linkedNodeSingle <= 1'b1;
                  else
                     linkedNodeSingle <= 1'b0;
                  if (dma_data[31:24] > 8'd0) begin
                     dmaSettings_D_MADR <= dmaSettings_D_MADR + 24'd4;
                     dmaState           <= WORKING;
                     REP_target         <= 20'd8;
                     wordcount          <= {9'd0, dma_data[31:24]};
                     requiredDwords     <= 17'(dma_data[31:24]) + 17'd1;
                     if (requestedDwords < 17'(dma_data[31:24]) + 17'd1) begin
                        autoread        <= 1'b1;
                        ram_ena         <= 1'b1;
                     end
                  end else if (dma_data[23] || !toDevice) begin
                     if (dma_data[23])
                        dmaSettings_D_MADR <= dma_data[23:0];
                     dmaState <= STOPPING;
                     // list end takes as long as a header
                     if (toDevice) begin
                        REP_target   <= 20'd6;
                        REP_required <= 1'b1;
                     end
                     if (DICR[16 + activeChannel])
                        DICR_IRQs[activeChannel] <= 1'b1;
                  end else begin
                     dmaSettings_D_MADR <= dma_data[23:0];
                     dmaState           <= PAUSING;
                     paused             <= 1'b1;
                     dmaArray_chopwaiting[activeChannel]   <= 1'b1;
                     dmaArray_chopwaitcount[activeChannel] <= 8'h03;
                  end
               end
            end

            CHAINNEXT: begin
               autoread <= 1'b0;
               ram_ena  <= 1'b0;
               if (linkedExtraWords > 2'd0) begin
                  if (dma_wr)
                     linkedExtraWords <= linkedExtraWords - 2'd1;
               end else if (!dmaArray_D_CHCR[2][24]) begin
                  dmaState <= PAUSING;
                  paused   <= 1'b1;
                  dmaArray_chopwaiting[activeChannel] <= 1'b0;
               end else begin
                  dmaState        <= READHEADER;
                  requestedDwords <= '0;
                  requiredDwords  <= 17'd1;
                  ram_Adr         <= {nextAddr[22:2], 2'b00};
                  ram_ena         <= 1'b1;
               end
            end

            SLOWDOWN: begin
               if (slowcnt > 5'd0)
                  slowcnt <= slowcnt - 5'd1;
               else
                  dmaState <= WORKING;
            end

            WORKING: begin
               if ((activeChannel == 3'd1 && !toDevice && dma1_word) ||
                   ((activeChannel != 3'd1 || toDevice) &&
                    (fifoIn_Valid || (useDataDirect && dma_wr) ||
                     (!toDevice && !fifoOut_NearFull && wordAccu == 2'd0 && !readStall)))) begin
                  REP_target <= REP_target + 20'd1;
                  case (activeChannel)

                     3'd0: begin
                        if (toDevice) begin
                           DMA_MDEC_writeEna <= 1'b1;
                           DMA_MDEC_write    <= dma_data;
                        end
                     end

                     3'd1: begin
                        if (!toDevice) begin
                           fifoOut_Wr         <= ~dmaSettings_D_MADR[23];
                           fifoOut_Din[52:32] <= dmaSettings_D_MADR[22:2];
                           fifoOut_Din[31:0]  <= DMA_MDEC_read;
                        end
                     end

                     3'd2: begin
                        if (toDevice) begin
                           DMA_GPU_writeEna   <= 1'b1;
                           DMA_GPU_write      <= dma_data;
                        end else begin
                           fifoOut_Wr         <= ~dmaSettings_D_MADR[23];
                           fifoOut_Din[52:32] <= dmaSettings_D_MADR[22:2];
                           fifoOut_Din[31:0]  <= DMA_GPU_read;
                        end
                     end

                     3'd3: begin
                        if (!toDevice) begin
                           fifoOut_Wr         <= ~dmaSettings_D_MADR[23];
                           fifoOut_Din[52:32] <= dmaSettings_D_MADR[22:2];
                           fifoOut_Din[31:0]  <= {DMA_CD_read, DMA_CD_read_accu};
                        end
                     end

                     3'd4: begin
                        REP_required <= 1'b1;
                        REP_target   <= REP_target + 20'd4;
                        if (toDevice) begin
                           DMA_SPU_writeEna   <= 1'b1;
                           DMA_SPU_write      <= fifoIn_Dout[15:0];
                        end else begin
                           fifoOut_Wr         <= ~dmaSettings_D_MADR[23];
                           fifoOut_Din[52:32] <= dmaSettings_D_MADR[22:2];
                           fifoOut_Din[31:0]  <= {DMA_SPU_read, DMA_SPU_read_accu};
                        end
                     end

                     3'd6: begin
                        if (!toDevice) begin
                           fifoOut_Wr         <= ~dmaSettings_D_MADR[23];
                           fifoOut_Din[52:32] <= dmaSettings_D_MADR[22:2];
                           if (wordcount == 17'd1)
                              fifoOut_Din[31:0] <= 32'h00FFFFFF;
                           else
                              fifoOut_Din[31:0] <= {8'h00, 22'(dmaSettings_D_MADR[23:2] - 22'd1), 2'b00};
                        end
                     end

                     default: ;
                  endcase

                  if (!ram8mb)
                     fifoOut_Din[52:51] <= 2'b00;

                  if (directionNeg)
                     dmaSettings_D_MADR <= dmaSettings_D_MADR - 24'd4;
                  else
                     dmaSettings_D_MADR <= dmaSettings_D_MADR + 24'd4;

                  // timing when hitting new bank
                  if (wordcount > 17'd1) begin
                     if (directionNeg) begin
                        if (dmaSettings_D_MADR[9:2] == 8'h00) begin
                           if (toDevice)
                              REP_target <= REP_target + 20'd5;
                           else
                              REP_target <= REP_target + 20'd6;
                           REP_required <= 1'b1;
                        end
                     end else begin
                        if (dmaSettings_D_MADR[9:2] == 8'hFF) begin
                           if (toDevice)
                              REP_target <= REP_target + 20'd5;
                           else
                              REP_target <= REP_target + 20'd6;
                           REP_required <= 1'b1;
                        end
                     end
                  end

                  // timing for sdram refresh
                  REP_refresh <= REP_refresh + 7'd1;
                  if (REP_refresh >= 7'd100) begin
                     REP_refresh  <= 7'd0;
                     REP_target   <= REP_target + 20'd6;
                     REP_required <= 1'b1;
                  end

                  // special timings
                  if (activeChannel == 3'd4 && spu_timing_on && spu_timing_value > 4'd0) begin
                     REP_target   <= REP_target + 20'd4 + 20'({spu_timing_value, 1'b0});
                     REP_required <= 1'b1;
                  end

                  if (!ignoreCDTiming && activeChannel == 3'd3) begin
                     REP_required <= 1'b1;
                     addtime = 9'd24;
                     if (cd_memctrl[8]) begin
                        if (wordcount > 17'd1 && com0_delay > 4'd0)
                           addtime = addtime + 9'(com0_delay) - 9'd1;
                     end
                     if (REP_refresh >= 7'd100)
                        addtime = addtime + 9'd6;
                     REP_target <= REP_target + 20'(addtime);
                  end

                  checkIRQ = 1'b0;
                  wordcount <= wordcount - 17'd1;
                  if (wordcount <= 17'd1) begin
                     case (dmaSettings_D_CHCR[10:9])
                        2'b00: begin // manual
                           if (dmaSettings_D_CHCR[8] && dmaSettings_D_BCR[15:0] > 16'd0) begin
                              dmaState <= PAUSING;
                              dmaArray_chopwaiting[activeChannel]   <= 1'b1;
                              dmaArray_chopwaitcount[activeChannel] <= chopwaittime;
                              dmaArray_D_CHCR[activeChannel][28]    <= 1'b1;
                           end else begin
                              checkIRQ = 1'b1;
                              dmaState <= STOPPING;
                           end
                        end

                        2'b01: begin // request
                           dmaSettings_D_BCR[31:16] <= blocksleft;
                           blocksleft <= blocksleft - 16'd1;
                           if (blocksleft == 16'd0) begin
                              dmaState <= STOPPING;
                              checkIRQ = 1'b1;
                           end else begin
                              dmaState <= PAUSING;
                              dmaArray_chopwaiting[activeChannel]   <= 1'b1;
                              // during a VRAM copy the GPU asks for its next block later
                              dmaArray_chopwaitcount[activeChannel] <= (activeChannel != 3'd2 || !gpu_dmaCopy) ? 8'h02 :
                                                                       toDevice ? 8'h04 : 8'h05;
                           end
                        end

                        2'b10: begin // linked list
                           dmaSettings_D_MADR <= nextAddr;
                           if (nextAddr[23]) begin
                              checkIRQ = 1'b1;
                              dmaState <= STOPPING;
                           end else if (activeChannel == 3'd2 && toDevice &&
                                        linkedNodeSingle && gpu_dmaRequest &&
                                        gpuDrawSync &&
                                        dmaArray_D_CHCR[2][24] &&
                                        requestedDwords <= requiredDwords + 3) begin
                              dmaState <= CHAINNEXT;
                              autoread <= 1'b0;
                              ram_ena  <= 1'b0;
                              if (requestedDwords > requiredDwords)
                                 linkedExtraWords <= 2'(requestedDwords - requiredDwords);
                              else
                                 linkedExtraWords <= 2'd0;
                           end else begin
                              dmaState <= PAUSING;
                              paused   <= 1'b1;
                              dmaArray_chopwaiting[activeChannel]   <= 1'b1;
                              dmaArray_chopwaitcount[activeChannel] <= 8'h02;
                           end
                        end

                        default: ;
                     endcase
                  end else begin
                     // todo: slowdown for SPU read
                     if (activeChannel == 3'd4 && toDevice) begin // SPU access is 4 cycles per 32bit
                        slowcnt  <= 5'd1;
                        dmaState <= SLOWDOWN;
                     end
                     if (activeChannel == 3'd3 && !toDevice) begin // CD access
                        slowcnt  <= 5'd24;
                        dmaState <= SLOWDOWN;
                     end
                  end

                  if (checkIRQ) begin
                     if (activeChannel == 3'd1 && !toDevice)
                        dma1_done_pending <= 1'b1;
                     else if (DICR[16 + activeChannel])
                        DICR_IRQs[activeChannel] <= 1'b1;
                  end

               end else begin
                  REP_refresh <= REP_refresh + 7'd1;

                  if (rep_done)
                     REP_required <= 1'b0;

                  if (!ignoreCDTiming && activeChannel == 3'd3 && cd_memctrl[8] && com0_delay > 4'd0)
                     REP_target <= REP_target + 20'(com0_delay) - 20'd1;

               end
            end

            STOPPING: begin
               autoread <= 1'b0;
               // the bridge keeps the CPU off RAM until the last words are written
               if (fifoOut_done) begin
                  if (TURBO || !REP_required || rep_done) begin
                     if (activeChannel == 3'd1 && dma1_done_pending) begin
                        dbg_dma1_complete <= 1'b1;
                        if (DICR[17])
                           DICR_IRQs[1] <= 1'b1;
                     end
                     dma1_done_pending <= 1'b0;
                     dmaState          <= OFF;
                     isOn              <= 1'b0;
                     if (activeChannel != 3'd1 || toDevice || dma1_done_pending) begin
                        dmaArray_D_MADR[activeChannel]     <= dmaSettings_D_MADR;
                        dmaArray_D_BCR[activeChannel]      <= dmaSettings_D_BCR;
                        dmaArray_D_CHCR[activeChannel][24] <= 1'b0;
                        dmaArray_channelOn[activeChannel]  <= 1'b0;
                     end
                  end
               end
            end

            PAUSING: begin
               autoread <= 1'b0;
               // a block to RAM waits for its writes
               if (fifoOut_done &&
                   (dmaSettings_D_CHCR[10:9] != 2'b01 || toDevice ||
                    (fifoOut_Empty && ram_write_idle))) begin
                  if (TURBO || !REP_required || rep_done) begin
                     dmaState <= OFF;
                     isOn     <= 1'b0;
                     dmaArray_D_MADR[activeChannel] <= dmaSettings_D_MADR;
                     dmaArray_D_BCR[activeChannel]  <= dmaSettings_D_BCR;
                  end
               end
            end

         endcase
         end

//##############################################################
//############################### ram read handling
//##############################################################

         if (dma_reqprocessed) begin
            if (autoread)
               ram_ena <= 1'b1;
            if (directionNeg)
               ram_Adr <= ram_Adr - 23'({4'(ram_cnt_sent) + 4'd1, 2'b00});
            else
               ram_Adr <= ram_Adr + 23'({4'(ram_cnt_sent) + 4'd1, 2'b00});
         end

         if ((dmaState == WORKING || dmaState == SLOWDOWN) && requestedDwords >= requiredDwords) begin
            autoread <= 1'b0;
            ram_ena  <= 1'b0;
         end

         if (ram_ena) begin
            ram_cnt_sent    <= ram_cnt;
            requestedDwords <= requestedDwords + 17'd1 + 17'(ram_cnt);
         end

      end // ce

   end

   assign fifoIn_Wr  = (toDevice && dma_wr && !useDataDirect) ? ce : 1'b0;
   assign fifoIn_Din = dma_data[31:0];


   assign fifoIn_Rd = (!fifoIn_Empty && toDevice && dmaState == WORKING && (activeChannel != 3'd4 || (!fifoIn_Valid && !spu_wr_stall)));

   assign st_activeChannel    = activeChannel;
   assign st_toDevice         = toDevice;
   assign st_working          = ((dmaState == WORKING || dmaState == SLOWDOWN) && !dma1_cancel);
   assign st_wordcount        = wordcount;
   assign st_syncMode         = dmaSettings_D_CHCR[10:9];
   assign st_fifoInLevel      = fifoIn_level;
   assign st_write_pipe_busy  = fifoOut_Wr | fifoOut_Wr_prev;
   assign st_write_near_empty = fifoOut_NearEmpty_3x;

   always_ff @(posedge clk1x) begin
      if (fifoIn_reset)
         fifoIn_level <= '0;
      else if (fifoIn_Wr && !fifoIn_Rd)
         fifoIn_level <= fifoIn_level + 7'd1;
      else if (!fifoIn_Wr && fifoIn_Rd)
         fifoIn_level <= fifoIn_level - 7'd1;
   end

   SyncFifo #(
      .SIZE             (64),
      .DATAWIDTH        (32),
      .NEARFULLDISTANCE (32)
   ) iDMAfifoIn (
      .clk      (clk1x),
      .reset    (fifoIn_reset),
      .Din      (fifoIn_Din),
      .Wr       (fifoIn_Wr),
      .Full     (fifoIn_Full),
      .NearFull (), // todo: is there any situation where data is coming faster? SPU? -> full error should trigger
      .Dout     (fifoIn_Dout),
      .Rd       (fifoIn_Rd),
      .Empty    (fifoIn_Empty)
   );

   SyncFifoFallThrough #(
      .SIZE              (64),
      .DATAWIDTH         (53),
      .NEARFULLDISTANCE  (56),
      .NEAREMPTYDISTANCE (2)
   ) DMAfifoOut (
      .clk       (clk3x),
      .reset     (fifoOut_reset),
      .Din       (fifoOut_Din),
      .Wr        (fifoOut_Wr_3x),
      .Full      (fifoOut_Full),
      .NearFull  (fifoOut_NearFull_3x),
      .Dout      (fifoOut_Dout),
      .Rd        (ram_dmafifo_read),
      .Empty     (fifoOut_Empty),
      .NearEmpty (fifoOut_NearEmpty_3x)
   );

   assign fifoOut_Wr_3x = clk3xIndex & fifoOut_Wr;

   assign ram_dmafifo_adr   = {fifoOut_Dout[52:32], 2'b00};
   assign ram_dmafifo_data  = fifoOut_Dout[31:0];
   assign ram_dmafifo_empty = fifoOut_Empty;

   assign dma_cache_Adr     = {fifoOut_Din[50:32], 2'b00};
   assign dma_cache_data    = fifoOut_Din[31:0];
   assign dma_cache_write   = fifoOut_Wr;

//##############################################################
//############################### savestates
//##############################################################

   always_ff @(posedge clk1x) begin

      if (SS_rden)
         SS_DataRead <= ss_out[SS_Adr];

      SS_idle <= 1'b0;
      if (!dmaOn && !dmaRequest)
         SS_idle <= 1'b1;

   end

endmodule
