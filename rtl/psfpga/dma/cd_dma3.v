//-----------------------------------------------------------------
// cd_dma3 : DMA channel 3 (CD-ROM -> RAM) modelled on PSX_MiSTer's dma.vhd (Robert Peip),
//           replacing the PS-FPGA dma_channel for channel 3 only (all other channels unchanged).
//
// Behaviour taken from PSX_MiSTer rtl/dma.vhd for activeChannel = 3 (device -> RAM):
//  * registers D3_MADR / D3_BCR / D3_CHCR (1F8010B0/B4/B8): CHCR bits 0,1,8,9-10,16-18,20-22,24,28-30
//    are stored, writing CHCR with bit 24 = 0 stops the channel.
//  * start: DPCR bit 15 (CD master enable) and CHCR bit 24, and CHCR bit 28 (manual trigger) or sync
//    mode 1 (the CD request of PSX_MiSTer is always 1). Bit 28 is cleared when the transfer starts.
//  * words: SyncMode 0: BCR[15:0] (0 = 10000h); with chopping (CHCR bit 8) chunks of 1 << CHCR[18:16]
//    words, BCR[15:0] counts down, then a pause of 1 << CHCR[22:20] clocks and bit 28 set again
//    (retrigger). SyncMode 1: blocks of BCR[15:0] words, BCR[31:16] counts the blocks, pause of
//    2 clocks between blocks.
//  * data: 4 bytes per word read from the CD data FIFO one per clock (first byte = bits 7:0); an
//    empty FIFO reads as 0 at once (cd_top dma_readdata), no waiting.
//  * timing: after every word 24 clocks (PSX_MiSTer 'addtime := 24' for the CD; com0_delay from the
//    memory control register is not modelled). The CPU is held while a transfer runs (PSX_MiSTer
//    pauses the CPU while dmaOn), but not in the chopping / block pauses.
//  * end: MADR holds the next address (+4 per word, -4 with CHCR bit 1 in SyncMode 0), CHCR bit 24
//    cleared, complete_o pulses (DICR flag / IRQ in dma.v). The pulse comes after all RAM writes
//    were answered, so the CPU sees the data when it sees the flag.
// RAM writes: own AXI write master (single beats), ID 4'hC -> mem_arb inport3.
// License: GPLv2
//-----------------------------------------------------------------
module cd_dma3
(
     input           clk_i
    ,input           rst_i

    // register access (channel 3 window 1F8010B0..BF)
    ,input           cfg_wr_i
    ,input  [  3:0]  cfg_addr_i
    ,input  [ 31:0]  cfg_data_in_i
    ,output reg [31:0] cfg_data_out_o
    ,input           dpcr_en_i          // DPCR bit 15

    // CD data FIFO, one byte per read strobe (data valid in the same clock)
    ,output          cd_rd_o
    ,input  [  7:0]  cd_data_i

    // status
    ,output          complete_o         // 1 clock: transfer finished (DICR flag)
    ,output          busy_o             // CHCR bit 24
    ,output          cpu_hold_o         // CPU held while words are moved

    // AXI write master (RAM)
    ,output          awvalid_o
    ,output [ 31:0]  awaddr_o
    ,output [  3:0]  awid_o
    ,output [  7:0]  awlen_o
    ,output [  1:0]  awburst_o
    ,output [  2:0]  awsize_o
    ,output          wvalid_o
    ,output [ 31:0]  wdata_o
    ,output [  3:0]  wstrb_o
    ,output          wlast_o
    ,output          bready_o
    ,input           awready_i
    ,input           wready_i
    ,input           bvalid_i
);

reg [23:0] madr_q;
reg [31:0] bcr_q;
reg [31:0] chcr_q;

localparam S_IDLE  = 3'd0, S_BYTES = 3'd1, S_WRITE = 3'd2, S_SLOW = 3'd3, S_DRAIN = 3'd4, S_PAUSE = 3'd5;
reg [2:0]  state_q;
reg [16:0] words_q;             // words left in this chunk / block
reg [1:0]  bcnt_q;              // byte index
reg [31:0] word_q;
reg        aw_done_q, w_done_q;
reg [4:0]  slow_q;
reg [7:0]  pause_q;
reg [5:0]  outst_q;             // write responses outstanding
reg        last_chunk_q;        // the transfer ends after this chunk / block
reg        complete_q;
reg [23:0] cur_q;               // address of the current word

wire [1:0] sync_w   = chcr_q[10:9];
wire       chop_w   = chcr_q[8];
wire       decr_w   = chcr_q[1] & (sync_w == 2'd0);
wire [16:0] bs_w    = (bcr_q[15:0] == 16'd0) ? 17'h10000 : {1'b0, bcr_q[15:0]};
wire [16:0] chop_sz = 17'd1 << chcr_q[18:16];
wire [7:0]  chop_wt = 8'd1 << chcr_q[22:20];

wire start_w = (state_q == S_IDLE) && dpcr_en_i && chcr_q[24] && (chcr_q[28] || sync_w == 2'd1) && !cfg_wr_i;

assign cd_rd_o    = (state_q == S_BYTES);
assign busy_o     = chcr_q[24];
assign cpu_hold_o = (state_q == S_BYTES) || (state_q == S_WRITE) || (state_q == S_SLOW) || (state_q == S_DRAIN);
assign complete_o = complete_q;

assign awvalid_o = (state_q == S_WRITE) && !aw_done_q;
assign awaddr_o  = {8'd0, cur_q[23:2], 2'b00};
assign awid_o    = 4'hC;
assign awlen_o   = 8'd0;
assign awburst_o = 2'b01;
assign awsize_o  = 3'd2;
assign wvalid_o  = (state_q == S_WRITE) && !w_done_q;
assign wdata_o   = word_q;
assign wstrb_o   = 4'hF;
assign wlast_o   = 1'b1;
assign bready_o  = 1'b1;

wire aw_hs = awvalid_o & awready_i;
wire w_hs  = wvalid_o & wready_i;

always @*
begin
    cfg_data_out_o = 32'd0;
    case (cfg_addr_i[3:2])
    2'd0: cfg_data_out_o = {8'd0, madr_q};
    2'd1: cfg_data_out_o = bcr_q;
    2'd2: cfg_data_out_o = chcr_q;
    default: ;
    endcase
end

always @(posedge clk_i)
if (rst_i)
begin
    madr_q     <= 24'd0;
    bcr_q      <= 32'd0;
    chcr_q     <= 32'd0;
    state_q    <= S_IDLE;
    words_q    <= 17'd0;
    bcnt_q     <= 2'd0;
    word_q     <= 32'd0;
    aw_done_q  <= 1'b0;
    w_done_q   <= 1'b0;
    slow_q     <= 5'd0;
    pause_q    <= 8'd0;
    outst_q    <= 6'd0;
    last_chunk_q <= 1'b0;
    complete_q <= 1'b0;
    cur_q      <= 24'd0;
end
else
begin
    complete_q <= 1'b0;

    // write responses
    if (aw_hs && !(bvalid_i))      outst_q <= outst_q + 6'd1;
    else if (!aw_hs && bvalid_i && outst_q != 6'd0) outst_q <= outst_q - 6'd1;

    // CPU register writes (PSX_MiSTer: only while the DMA is not running; the CPU is held then anyway)
    if (cfg_wr_i)
    begin
        case (cfg_addr_i[3:2])
        2'd0: madr_q <= cfg_data_in_i[23:0];
        2'd1: bcr_q  <= cfg_data_in_i;
        2'd2:
        begin
            chcr_q[1:0]   <= cfg_data_in_i[1:0];
            chcr_q[10:8]  <= cfg_data_in_i[10:8];
            chcr_q[18:16] <= cfg_data_in_i[18:16];
            chcr_q[22:20] <= cfg_data_in_i[22:20];
            chcr_q[24]    <= cfg_data_in_i[24];
            chcr_q[30:28] <= cfg_data_in_i[30:28];
            if (!cfg_data_in_i[24]) state_q <= S_IDLE;   // stop
        end
        default: ;
        endcase
    end

    case (state_q)
    S_IDLE:
    begin
        if (start_w)
        begin
            chcr_q[28] <= 1'b0;
            cur_q      <= {madr_q[23:2], 2'b00};
            bcnt_q     <= 2'd0;
            if (sync_w == 2'd1)
            begin
                words_q      <= bs_w;
                last_chunk_q <= (bcr_q[31:16] <= 16'd1);
            end
            else if (chop_w)
            begin
                if (bs_w > chop_sz)
                begin
                    words_q      <= chop_sz;
                    bcr_q[15:0]  <= bs_w - chop_sz;     // 10000h - chop when BCR was 0
                    last_chunk_q <= 1'b0;
                end
                else
                begin
                    words_q      <= bs_w;
                    bcr_q[15:0]  <= 16'd0;
                    last_chunk_q <= 1'b1;
                end
            end
            else
            begin
                words_q      <= bs_w;
                last_chunk_q <= 1'b1;
            end
            state_q <= S_BYTES;
        end
    end

    S_BYTES:
    begin
        case (bcnt_q)
        2'd0: word_q[ 7: 0] <= cd_data_i;
        2'd1: word_q[15: 8] <= cd_data_i;
        2'd2: word_q[23:16] <= cd_data_i;
        2'd3: word_q[31:24] <= cd_data_i;
        endcase
        bcnt_q <= bcnt_q + 2'd1;
        if (bcnt_q == 2'd3)
        begin
            aw_done_q <= 1'b0;
            w_done_q  <= 1'b0;
            state_q   <= S_WRITE;
        end
    end

    S_WRITE:
    begin
        if (aw_hs) aw_done_q <= 1'b1;
        if (w_hs)  w_done_q  <= 1'b1;
        if ((aw_done_q || aw_hs) && (w_done_q || w_hs))
        begin
            cur_q   <= decr_w ? (cur_q - 24'd4) : (cur_q + 24'd4);
            words_q <= words_q - 17'd1;
            slow_q  <= 5'd23;
            state_q <= S_SLOW;
        end
    end

    S_SLOW:
    begin
        if (slow_q != 5'd0) slow_q <= slow_q - 5'd1;
        else if (words_q != 17'd0) state_q <= S_BYTES;
        else state_q <= S_DRAIN;
    end

    S_DRAIN:    // all RAM writes answered -> chunk / block / transfer done
    begin
        if (outst_q == 6'd0 && !aw_hs)
        begin
            madr_q <= cur_q;
            if (sync_w == 2'd1) bcr_q[31:16] <= bcr_q[31:16] - 16'd1;
            if (last_chunk_q)
            begin
                chcr_q[24] <= 1'b0;
                complete_q <= 1'b1;
                state_q    <= S_IDLE;
            end
            else
            begin
                pause_q    <= (sync_w == 2'd1) ? 8'd2 : chop_wt;
                state_q    <= S_PAUSE;
            end
        end
    end

    S_PAUSE:    // CPU runs; then the next chunk / block
    begin
        if (pause_q > 8'd1) pause_q <= pause_q - 8'd1;
        else
        begin
            if (sync_w != 2'd1) chcr_q[28] <= 1'b1;     // PSX_MiSTer: retrigger for the next chop chunk
            state_q <= S_IDLE;
        end
    end

    default: state_q <= S_IDLE;
    endcase

    // a CHCR write with bit 24 = 0 has priority (stop)
    if (cfg_wr_i && cfg_addr_i[3:2] == 2'd2 && !cfg_data_in_i[24]) state_q <= S_IDLE;
end

endmodule
