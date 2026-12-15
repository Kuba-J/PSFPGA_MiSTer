//-----------------------------------------------------------------
// psf_dma_bridge : PSX_MiSTer DMA controller (rtl/psf/psf_dma.vhd = Robert Peip's dma.vhd) in
//                   place of the PS-FPGA DMA (rtl/psfpga/dma/dma.v). Same ports as dma.v, so
//                   psf_top only swaps the module.
//
//  * registers 1F801080..FF: psf_dma bus port (byte writes are merged with the register value;
//    DICR flag bits 24-30 are only written in the byte lane the CPU wrote)
//  * RAM reads : psf_dma ram_ena / ram_Adr / ram_cnt (1..8 words) -> AXI INCR read on mem_*,
//                dma_reqprocessed when the address is taken, dma_wr / dma_data per read beat.
//                A read is only started when the device buffer (MDEC0 / GPU) or psf_dma's fifoIn (SPU)
//                has room for everything in flight, so no word can be lost.
//  * RAM writes: psf_dma write FIFO (clk3x = clk1x here) -> bounded AXI INCR writes on mem_*.
//  * devices   : PS-FPGA / Laxer handshakes (dreq / valid / accept).
//                memory -> device: small FIFOs in front of MDEC0, GPU and SPU (SPU halfwords packed
//                to words, low halfword first).
//                device -> memory: 4 word prefetch per channel; psf_dma waits while it is empty;
//                only as many words are taken from the device as the DMA still needs.
//                CD: byte port (psf_cdrom byte FIFO read strobe, like PSX_MiSTer's cd_top).
//  * CPU       : held while a DMA is requested or running, until all RAM writes are answered and the
//                device FIFOs are empty (PSX_MiSTer pauses the CPU while dmaOn). psf_dma starts a
//                transfer when the CPU data bus is quiet (cpu_paused_i) and all RAM writes are done.
//  * IRQ       : psf_dma DICR.31 level -> irq_module (rising edge).
// License: GPLv2
//-----------------------------------------------------------------
module psf_dma_bridge
#(
     parameter AXI_ID           = 0
)
(
     input           clk_i
    ,input           rst_i
    ,input  [ 31:0]  cfg_addr_i
    ,input  [ 31:0]  cfg_data_wr_i
    ,input           cfg_stb_i
    ,input           cfg_cyc_i
    ,input  [  3:0]  cfg_sel_i
    ,input           cfg_we_i
    ,input           mem_awready_i
    ,input           mem_wready_i
    ,input           mem_bvalid_i
    ,input  [  1:0]  mem_bresp_i
    ,input  [  3:0]  mem_bid_i
    ,input           mem_arready_i
    ,input           mem_rvalid_i
    ,input  [ 31:0]  mem_rdata_i
    ,input  [  1:0]  mem_rresp_i
    ,input  [  3:0]  mem_rid_i
    ,input           mem_rlast_i
    ,input           mdec_reset_i        // CPU MDEC1 bit 31; invalidates prefetched output
    ,input           mdec_p2m_dreq_i
    ,input           mdec_p2m_valid_i
    ,input  [ 31:0]  mdec_p2m_data_i
    ,input           mdec_m2p_dreq_i
    ,input           mdec_m2p_accept_i
    ,input           gpu_m2p_dreq_i
    ,input           gpu_m2p_accept_i
    ,input           gpu_p2m_dreq_i
    ,input           gpu_p2m_valid_i
    ,input  [ 31:0]  gpu_p2m_data_i
    ,input           cdrom_p2m_dreq_i
    ,input           cdrom_p2m_valid_i
    ,input  [ 31:0]  cdrom_p2m_data_i
    ,input           spu_m2p_dreq_i
    ,input           spu_m2p_accept_i
    ,input           spu_p2m_dreq_i
    ,input           spu_p2m_valid_i
    ,input  [ 31:0]  spu_p2m_data_i
    ,input           pio_m2p_dreq_i
    ,input           pio_m2p_accept_i
    ,input           pio_p2m_dreq_i
    ,input           pio_p2m_valid_i
    ,input  [ 31:0]  pio_p2m_data_i
    ,input           cpu_paused_i           // CPU data bus held (axi4_wb_tap inhibit state)
    ,input  [ 31:0]  mc_spu_delay_i         // memory control 1F801014 (SPU_DELAY)
    ,input  [ 31:0]  mc_cdrom_delay_i       // memory control 1F801018 (CDROM_DELAY)
    ,input  [ 31:0]  mc_com_delay_i         // memory control 1F801020 (COM_DELAY)

    ,output [ 31:0]  cfg_data_rd_o
    ,output          cfg_stall_o
    ,output          cfg_ack_o
    ,output          cfg_err_o
    ,output          irq_o
    ,output          cpu_inhibit_o
    ,output          ram_wr_busy_o          // DMA RAM writes not yet answered: CPU RAM accesses wait
    ,output          cd3_rd_o
    ,input  [  7:0]  cd3_data_i
    ,output          cd3_awvalid_o
    ,output [ 31:0]  cd3_awaddr_o
    ,output [  3:0]  cd3_awid_o
    ,output [  7:0]  cd3_awlen_o
    ,output [  1:0]  cd3_awburst_o
    ,output [  2:0]  cd3_awsize_o
    ,output          cd3_wvalid_o
    ,output [ 31:0]  cd3_wdata_o
    ,output [  3:0]  cd3_wstrb_o
    ,output          cd3_wlast_o
    ,output          cd3_bready_o
    ,input           cd3_awready_i
    ,input           cd3_wready_i
    ,input           cd3_bvalid_i
    ,output          mem_awvalid_o
    ,output [ 31:0]  mem_awaddr_o
    ,output [  3:0]  mem_awid_o
    ,output [  7:0]  mem_awlen_o
    ,output [  1:0]  mem_awburst_o
    ,output [  2:0]  mem_awsize_o
    ,output          mem_wvalid_o
    ,output [ 31:0]  mem_wdata_o
    ,output [  3:0]  mem_wstrb_o
    ,output          mem_wlast_o
    ,output          mem_bready_o
    ,output          mem_arvalid_o
    ,output [ 31:0]  mem_araddr_o
    ,output [  3:0]  mem_arid_o
    ,output [  7:0]  mem_arlen_o
    ,output [  1:0]  mem_arburst_o
    ,output [  2:0]  mem_arsize_o
    ,output          mem_rready_o
    ,output          mdec_p2m_accept_o
    ,output          mdec_m2p_valid_o
    ,output [ 31:0]  mdec_m2p_data_o
    ,output          gpu_status_wait_o
    ,output          gpu_m2p_valid_o
    ,output [ 31:0]  gpu_m2p_data_o
    ,output          gpu_p2m_accept_o
    ,output          cdrom_p2m_accept_o
    ,output          cdrom_p2m_dma_en_o
    ,output [ 31:0]  cdrom_p2m_dma_bs_o
    ,output          spu_m2p_valid_o
    ,output [ 31:0]  spu_m2p_data_o
    ,output          spu_p2m_accept_o
    ,output          pio_m2p_valid_o
    ,output [ 31:0]  pio_m2p_data_o
    ,output          pio_p2m_accept_o
);

// unused (channel 3 uses the CD byte port, RAM goes through mem_*)
assign cd3_awvalid_o = 1'b0;  assign cd3_awaddr_o = 32'd0; assign cd3_awid_o = 4'd0; assign cd3_awlen_o = 8'd0;
assign cd3_awburst_o = 2'd1;  assign cd3_awsize_o = 3'd2;  assign cd3_wvalid_o = 1'b0; assign cd3_wdata_o = 32'd0;
assign cd3_wstrb_o = 4'd0;    assign cd3_wlast_o = 1'b1;   assign cd3_bready_o = 1'b1;
assign cdrom_p2m_accept_o = 1'b0;     // channel 3 byte strobe is cd3_rd_o
assign cdrom_p2m_dma_en_o = 1'b0;
assign cdrom_p2m_dma_bs_o = 32'd0;
assign pio_m2p_valid_o = 1'b0; assign pio_m2p_data_o = 32'd0; assign pio_p2m_accept_o = 1'b0;
assign cfg_err_o = 1'b0;

//-----------------------------------------------------------------
// psf_dma
//-----------------------------------------------------------------
wire        dma_request_w, dma_on_w, irq_w;
wire        gpu_dma_waiting_w;
wire [22:0] ram_adr_w;
wire [ 2:0] ram_cnt_w;
wire        ram_ena_w;
reg         dma_wr_r;
reg         reqprocessed_q;
wire [22:0] wf_adr_w;
wire [31:0] wf_data_w;
wire        wf_empty_w;
wire        wf_read_w;

wire        mdec_wr_en_w, mdec_rd_en_w, gpu_wr_en_w, gpu_rd_en_w, spu_wr_en_w, spu_rd_en_w, cd_rd_en_w;
wire [31:0] mdec_wr_data_w, gpu_wr_data_w;
wire [15:0] spu_wr_data_w;
wire [31:0] mdec_rd_data_w, gpu_rd_data_w;
wire [15:0] spu_rd_data_w;

wire        mdec_wreq_w, mdec_rreq_w, gpu_req_w, spu_req_w;
wire        stall1_w, stall2_w, stall4_w, spu_wr_stall_w;
wire [ 2:0] st_ch_w;
wire        st_todev_w, st_working_w;
wire [16:0] st_wordcount_w;
wire [ 1:0] st_sync_w;
wire [ 6:0] st_fifoin_w;
wire        st_write_pipe_busy_w, st_write_near_empty_w;

reg  [ 6:0] bus_addr_r;
reg  [31:0] bus_wdata_r;
reg         bus_read_r, bus_write_r;
wire [31:0] bus_rdata_w;

wire        can_dma_w;
wire        cpu_bus_released_w;
wire        wr_idle_w;
wire [31:0] dbg_dicr_w, dbg_chcr1_w;
wire        dbg_dma1_complete_w;

psf_dma u_core
(
     .clk1x(clk_i)
    ,.clk3x(clk_i)
    ,.clk3xIndex(1'b1)
    ,.ce(1'b1)
    ,.reset(rst_i)
    ,.errorCHOP()
    ,.errorDMACPU()
    ,.errorDMAFIFO()
    ,.TURBO(1'b0)
    ,.TURBO_CACHE(1'b0)
    ,.ram8mb(1'b0)
    ,.ignoreCDTiming(1'b0)
    ,.canDMA(can_dma_w)
    ,.ram_write_idle(wr_idle_w)
    ,.cpuPaused(cpu_paused_i)
    ,.cpuBusReleased(cpu_bus_released_w)
    ,.dmaRequest(dma_request_w)
    ,.dmaStallCPU()
    ,.dmaOn(dma_on_w)
    ,.irqOut(irq_w)
    ,.ram_Adr(ram_adr_w)
    ,.ram_cnt(ram_cnt_w)
    ,.ram_ena(ram_ena_w)
    ,.dma_wr(dma_wr_r)
    ,.dma_reqprocessed(reqprocessed_q)
    ,.dma_data(mem_rdata_i)
    ,.ram_dmafifo_adr(wf_adr_w)
    ,.ram_dmafifo_data(wf_data_w)
    ,.ram_dmafifo_empty(wf_empty_w)
    ,.ram_dmafifo_read(wf_read_w)
    ,.dma_cache_Adr()
    ,.dma_cache_data()
    ,.dma_cache_write()
    ,.gpu_dmaRequest(gpu_req_w)
    ,.gpu_dmaDrawActive(1'b0)
    ,.DMA_GPU_waiting(gpu_dma_waiting_w)
    ,.DMA_GPU_writeEna(gpu_wr_en_w)
    ,.DMA_GPU_readEna(gpu_rd_en_w)
    ,.DMA_GPU_write(gpu_wr_data_w)
    ,.DMA_GPU_read(gpu_rd_data_w)
    ,.mdec_dmaWriteRequest(mdec_wreq_w)
    ,.mdec_dmaReadRequest(mdec_rreq_w)
    ,.DMA_MDEC_writeEna(mdec_wr_en_w)
    ,.DMA_MDEC_readEna(mdec_rd_en_w)
    ,.DMA_MDEC_write(mdec_wr_data_w)
    ,.DMA_MDEC_read(mdec_rd_data_w)
    ,.cd_memctrl(mc_cdrom_delay_i[13:0])
    ,.com0_delay(mc_com_delay_i[3:0])
    ,.DMA_CD_readEna(cd_rd_en_w)
    ,.DMA_CD_read(cd3_data_i)
    ,.spu_timing_on(mc_spu_delay_i[29])
    ,.spu_timing_value(mc_spu_delay_i[27:24])
    ,.spu_dmaRequest(spu_req_w)
    ,.DMA_SPU_writeEna(spu_wr_en_w)
    ,.DMA_SPU_readEna(spu_rd_en_w)
    ,.DMA_SPU_write(spu_wr_data_w)
    ,.DMA_SPU_read(spu_rd_data_w)
    ,.bus_addr(bus_addr_r)
    ,.bus_dataWrite(bus_wdata_r)
    ,.bus_read(bus_read_r)
    ,.bus_write(bus_write_r)
    ,.bus_dataRead(bus_rdata_w)
    ,.loading_savestate(1'b0)
    ,.SS_reset(1'b0)
    ,.SS_DataWrite(32'd0)
    ,.SS_Adr(6'd0)
    ,.SS_wren(1'b0)
    ,.SS_rden(1'b0)
    ,.SS_DataRead()
    ,.SS_idle()
    ,.dev_stall_ch1(stall1_w)
    ,.dev_stall_ch2(stall2_w)
    ,.dev_stall_ch4(stall4_w)
    ,.spu_wr_stall(spu_wr_stall_w)
    ,.st_activeChannel(st_ch_w)
    ,.st_toDevice(st_todev_w)
    ,.st_working(st_working_w)
    ,.st_wordcount(st_wordcount_w)
    ,.st_syncMode(st_sync_w)
    ,.st_fifoInLevel(st_fifoin_w)
    ,.st_write_pipe_busy(st_write_pipe_busy_w)
    ,.st_write_near_empty(st_write_near_empty_w)
    ,.dbg_dicr(dbg_dicr_w)
    ,.dbg_chcr1(dbg_chcr1_w)
    ,.dbg_dma1_complete(dbg_dma1_complete_w)
);

assign cd3_rd_o = cd_rd_en_w;
assign irq_o    = irq_w;

//-----------------------------------------------------------------
// Register bus. iomux wants the ack exactly one clock after the access is taken (like dma.v), so
// bus_read / bus_write go to psf_dma in the same clock and psf_dma's registered bus_dataRead is
// valid with the ack.
// Byte / halfword writes: the access is stalled, the register is read, the written lanes are merged
// and the word is written (DICR flag bits 24-30 are only written in the lanes the CPU wrote).
//-----------------------------------------------------------------
localparam B_IDLE = 2'd0, B_RD = 2'd1, B_WR = 2'd2;
reg [1:0]  bst_q;
reg        ack_q;
reg [31:0] merged_q;

wire        partial_w = cfg_we_i && (cfg_sel_i != 4'hF);
wire        dicr_w    = (cfg_addr_i[6:2] == 5'h1D);         // 1F8010F4
wire [31:0] old_w     = dicr_w ? {8'h00, bus_rdata_w[23:0]} : bus_rdata_w;
wire [31:0] merged_w  = { cfg_sel_i[3] ? cfg_data_wr_i[31:24] : old_w[31:24],
                          cfg_sel_i[2] ? cfg_data_wr_i[23:16] : old_w[23:16],
                          cfg_sel_i[1] ? cfg_data_wr_i[15: 8] : old_w[15: 8],
                          cfg_sel_i[0] ? cfg_data_wr_i[ 7: 0] : old_w[ 7: 0] };

assign cfg_stall_o   = (bst_q == B_RD) || (bst_q == B_IDLE && cfg_stb_i && partial_w);
assign cfg_ack_o     = ack_q;
assign cfg_data_rd_o = bus_rdata_w;

always @*
begin
    bus_addr_r  = cfg_addr_i[6:0];
    bus_read_r  = 1'b0;
    bus_write_r = 1'b0;
    bus_wdata_r = cfg_data_wr_i;
    case (bst_q)
    B_IDLE:
        if (cfg_stb_i)
        begin
            if (!cfg_we_i)       bus_read_r  = 1'b1;
            else if (!partial_w) bus_write_r = 1'b1;
            else                 bus_read_r  = 1'b1;     // read before merge
        end
    B_WR:
    begin
        bus_write_r = 1'b1;
        bus_wdata_r = merged_q;
    end
    default: ;
    endcase
end

always @(posedge clk_i)
if (rst_i)
begin
    bst_q    <= B_IDLE;
    ack_q    <= 1'b0;
    merged_q <= 32'd0;
end
else
begin
    ack_q <= 1'b0;
    case (bst_q)
    B_IDLE:
        if (cfg_stb_i)
        begin
            if (partial_w) bst_q <= B_RD;
            else           ack_q <= 1'b1;
        end
    B_RD:
    begin
        merged_q <= merged_w;
        bst_q    <= B_WR;
    end
    B_WR:
    begin
        ack_q <= 1'b1;
        bst_q <= B_IDLE;
    end
    default: bst_q <= B_IDLE;
    endcase
end

//-----------------------------------------------------------------
// RAM writes: coalesce up to four adjacent forward words, never across
// a 1 KiB SDRAM row (also protects 2 MiB RAM wrap and 4 KiB AXI boundary).
// DMA1/2 only: CD, SPU and OTC retain single-word writes and their pacing.
// A partial group is sealed as soon as the FIFO empties or the next
// address is not contiguous. No waiting for future device data.
//-----------------------------------------------------------------
reg        aw_pend_q, w_pend_q;
reg [31:0] wa_q;
reg [31:0] wd_q [0:3];
reg [ 5:0] bout_q;
reg [ 2:0] gather_n_q;
reg [ 1:0] send_idx_q, send_last_q;
reg [18:0] next_word_q;
reg        same_row_q;
reg        gather_q;

wire [18:0] wf_word_w = wf_adr_w[20:2];
wire merge_channel_w = !st_todev_w && (st_ch_w == 3'd1 || st_ch_w == 3'd2);
// The next write is loaded in the cycle the current one is handed over (AW and last W beat taken),
// so single-word streams (OTC, CD, SPU) issue one AXI write per clock instead of one per two.
wire slot_free_w = (!aw_pend_q || (mem_awvalid_o && mem_awready_i)) &&
                   (!w_pend_q  || (mem_wvalid_o && mem_wready_i && mem_wlast_o));
wire start_w = !wf_empty_w && !gather_q && slot_free_w && (bout_q < 6'd30);
wire append_w = gather_q && !wf_empty_w && same_row_q && (wf_word_w == next_word_q);
assign wf_read_w = start_w || append_w;

assign mem_awvalid_o = aw_pend_q;
assign mem_awaddr_o  = wa_q;
assign mem_awid_o    = AXI_ID[3:0];
assign mem_awlen_o   = {6'd0, send_last_q};
assign mem_awburst_o = 2'd1;
assign mem_awsize_o  = 3'd2;
assign mem_wvalid_o  = w_pend_q;
assign mem_wdata_o   = wd_q[send_idx_q];
assign mem_wstrb_o   = 4'hF;
assign mem_wlast_o   = (send_idx_q == send_last_q);
assign mem_bready_o  = 1'b1;

wire aw_hs = mem_awvalid_o & mem_awready_i;
wire w_hs = mem_wvalid_o & mem_wready_i;
wire b_hs = mem_bvalid_i;

always @(posedge clk_i)
if (rst_i)
begin
    aw_pend_q <= 1'b0;
    w_pend_q <= 1'b0;
    wa_q <= 32'd0;
    bout_q <= 6'd0;
    gather_q <= 1'b0;
    gather_n_q <= 3'd0;
    send_idx_q <= 2'd0;
    send_last_q <= 2'd0;
    next_word_q <= 19'd0;
    same_row_q <= 1'b0;
end
else
begin
    if (aw_hs) aw_pend_q <= 1'b0;
    if (w_hs) begin
        if (mem_wlast_o) w_pend_q <= 1'b0;
        else send_idx_q <= send_idx_q + 2'd1;
    end
    if (start_w) begin
        wa_q <= {11'd0, wf_word_w, 2'b00};
        wd_q[0] <= wf_data_w;
        send_idx_q <= 2'd0;
        send_last_q <= 2'd0;
        gather_n_q <= 3'd1;
        next_word_q <= wf_word_w + 19'd1;
        same_row_q <= (wf_word_w[7:0] != 8'hff);
        // Avoid extra gather cycle for sparse streams. NearEmpty is
        // only a hint; actual append still checks the valid FIFO head.
        if (merge_channel_w && !st_write_near_empty_w && wf_word_w[7:0] != 8'hff) begin
            gather_q <= 1'b1;
        end else begin
            aw_pend_q <= 1'b1;
            w_pend_q <= 1'b1;
        end
    end else if (gather_q) begin
        if (append_w) begin
            wd_q[gather_n_q[1:0]] <= wf_data_w;
            gather_n_q <= gather_n_q + 3'd1;
            next_word_q <= wf_word_w + 19'd1;
            same_row_q <= (wf_word_w[7:0] != 8'hff);
            send_last_q <= gather_n_q[1:0];
            if (gather_n_q == 3'd3 || wf_word_w[7:0] == 8'hff) begin
                gather_q <= 1'b0;
                aw_pend_q <= 1'b1;
                w_pend_q <= 1'b1;
            end
        end else begin
            gather_q <= 1'b0;
            aw_pend_q <= 1'b1;
            w_pend_q <= 1'b1;
        end
    end
    // A B response retires a whole AW, not an individual W beat.
    bout_q <= bout_q + (aw_hs ? 6'd1 : 6'd0) -
              (b_hs && (bout_q != 6'd0 || aw_hs) ? 6'd1 : 6'd0);
end

assign wr_idle_w = wf_empty_w && !st_write_pipe_busy_w && !gather_q && !aw_pend_q && !w_pend_q && (bout_q == 6'd0);

//-----------------------------------------------------------------
// Device FIFOs memory -> device
//-----------------------------------------------------------------
// MDEC0
reg [31:0] mf_mem [0:63]; reg [5:0] mf_wp, mf_rp; reg [6:0] mf_cnt;
wire mf_push = mdec_wr_en_w;
wire mf_pop  = (mf_cnt != 0) && mdec_m2p_accept_i;
always @(posedge clk_i)
if (rst_i) begin mf_wp <= 0; mf_rp <= 0; mf_cnt <= 0; end
else begin
    if (mf_push) begin mf_mem[mf_wp] <= mdec_wr_data_w; mf_wp <= mf_wp + 1'd1; end
    if (mf_pop) mf_rp <= mf_rp + 1'd1;
    mf_cnt <= mf_cnt + (mf_push ? 7'd1 : 7'd0) - (mf_pop ? 7'd1 : 7'd0);
end
assign mdec_m2p_valid_o = (mf_cnt != 0);
assign mdec_m2p_data_o  = mf_mem[mf_rp];

// GPU (GP0)
reg [31:0] gf_mem [0:63]; reg [5:0] gf_wp, gf_rp; reg [6:0] gf_cnt;
wire gf_push = gpu_wr_en_w;
wire gf_pop  = (gf_cnt != 0) && gpu_m2p_accept_i;
always @(posedge clk_i)
if (rst_i) begin gf_wp <= 0; gf_rp <= 0; gf_cnt <= 0; end
else begin
    if (gf_push) begin gf_mem[gf_wp] <= gpu_wr_data_w; gf_wp <= gf_wp + 1'd1; end
    if (gf_pop) gf_rp <= gf_rp + 1'd1;
    gf_cnt <= gf_cnt + (gf_push ? 7'd1 : 7'd0) - (gf_pop ? 7'd1 : 7'd0);
end
assign gpu_m2p_valid_o = (gf_cnt != 0);
// PSX_MiSTer GPUSTAT.26 qualification, plus GP0 words still in this bridge.
assign gpu_status_wait_o = (gpu_dma_waiting_w && gpu_req_w) || gpu_m2p_valid_o;
assign gpu_m2p_data_o  = gf_mem[gf_rp];

// SPU (halfwords -> words, low halfword first)
reg [31:0] sf_mem [0:31]; reg [4:0] sf_wp, sf_rp; reg [5:0] sf_cnt;
reg        sh_q; reg [15:0] slo_q;
wire sf_push = spu_wr_en_w && sh_q;
wire sf_pop  = (sf_cnt != 0) && spu_m2p_accept_i;
always @(posedge clk_i)
if (rst_i) begin sf_wp <= 0; sf_rp <= 0; sf_cnt <= 0; sh_q <= 1'b0; slo_q <= 16'd0; end
else begin
    if (spu_wr_en_w)
    begin
        sh_q <= ~sh_q;
        if (!sh_q) slo_q <= spu_wr_data_w;
    end
    if (sf_push) begin sf_mem[sf_wp] <= {spu_wr_data_w, slo_q}; sf_wp <= sf_wp + 1'd1; end
    if (sf_pop) sf_rp <= sf_rp + 1'd1;
    sf_cnt <= sf_cnt + (sf_push ? 6'd1 : 6'd0) - (sf_pop ? 6'd1 : 6'd0);
end
assign spu_m2p_valid_o = (sf_cnt != 0);
assign spu_m2p_data_o  = sf_mem[sf_rp];
assign spu_wr_stall_w  = (sf_cnt > 6'd27);

wire m2p_idle_w = (mf_cnt == 0) && (gf_cnt == 0) && (sf_cnt == 0) && !sh_q;

//-----------------------------------------------------------------
// Device prefetch device -> memory (4 words; only words the DMA still needs)
//-----------------------------------------------------------------
wire act1_w = st_working_w && !st_todev_w && (st_ch_w == 3'd1);
wire act2_w = st_working_w && !st_todev_w && (st_ch_w == 3'd2);
wire act4_w = st_working_w && !st_todev_w && (st_ch_w == 3'd4);

// A device data port read always completes on the console. In manual mode (sync mode 0) the DMA reads
// the port without waiting for DREQ, so a device with no output data (no valid word, no DREQ) answers
// with its empty-port value instead of holding the channel (and the CPU) forever. In request modes the
// transfer is paced by DREQ and only real device words are taken.
wire manual_w = (st_sync_w == 2'd0);

// MDEC1 (empty output FIFO reads FFFFFFFF, as PSX_MiSTer mdec dma_readdata)
reg [31:0] p1_mem [0:3]; reg [1:0] p1_wp, p1_rp; reg [2:0] p1_cnt;
assign mdec_p2m_accept_o = !mdec_reset_i && act1_w && (p1_cnt < 3'd4) && ({14'd0, p1_cnt} < st_wordcount_w);
wire p1_empty_w = manual_w && !mdec_p2m_valid_i && !mdec_p2m_dreq_i;
wire p1_push = (mdec_p2m_valid_i || p1_empty_w) && mdec_p2m_accept_o;
wire p1_pop  = mdec_rd_en_w;
always @(posedge clk_i)
if (rst_i || mdec_reset_i) begin p1_wp <= 0; p1_rp <= 0; p1_cnt <= 0; end
else begin
    if (p1_push) begin p1_mem[p1_wp] <= mdec_p2m_valid_i ? mdec_p2m_data_i : 32'hFFFFFFFF; p1_wp <= p1_wp + 1'd1; end
    if (p1_pop) p1_rp <= p1_rp + 1'd1;
    p1_cnt <= p1_cnt + (p1_push ? 3'd1 : 3'd0) - (p1_pop ? 3'd1 : 3'd0);
end
assign mdec_rd_data_w = p1_mem[p1_rp];
assign stall1_w       = (p1_cnt == 0) || mdec_reset_i;

// GPU read (GPUREAD)
reg [31:0] p2_mem [0:3]; reg [1:0] p2_wp, p2_rp; reg [2:0] p2_cnt;
assign gpu_p2m_accept_o = act2_w && (p2_cnt < 3'd4) && ({14'd0, p2_cnt} < st_wordcount_w);
wire p2_push = gpu_p2m_valid_i && gpu_p2m_accept_o;
wire p2_pop  = gpu_rd_en_w;
always @(posedge clk_i)
if (rst_i) begin p2_wp <= 0; p2_rp <= 0; p2_cnt <= 0; end
else begin
    if (p2_push) begin p2_mem[p2_wp] <= gpu_p2m_data_i; p2_wp <= p2_wp + 1'd1; end
    if (p2_pop) p2_rp <= p2_rp + 1'd1;
    p2_cnt <= p2_cnt + (p2_push ? 3'd1 : 3'd0) - (p2_pop ? 3'd1 : 3'd0);
end
assign gpu_rd_data_w = p2_mem[p2_rp];
assign stall2_w      = (p2_cnt == 0);

// SPU read (words -> halfwords, low first)
reg [31:0] p4_mem [0:3]; reg [1:0] p4_wp, p4_rp; reg [2:0] p4_cnt; reg p4_h;
assign spu_p2m_accept_o = act4_w && (p4_cnt < 3'd4) && ({14'd0, p4_cnt} < st_wordcount_w);
wire p4_push = spu_p2m_valid_i && spu_p2m_accept_o;
wire p4_pop  = spu_rd_en_w && p4_h;
always @(posedge clk_i)
if (rst_i) begin p4_wp <= 0; p4_rp <= 0; p4_cnt <= 0; p4_h <= 1'b0; end
else begin
    if (p4_push) begin p4_mem[p4_wp] <= spu_p2m_data_i; p4_wp <= p4_wp + 1'd1; end
    if (spu_rd_en_w) p4_h <= ~p4_h;
    if (p4_pop) p4_rp <= p4_rp + 1'd1;
    p4_cnt <= p4_cnt + (p4_push ? 3'd1 : 3'd0) - (p4_pop ? 3'd1 : 3'd0);
end
assign spu_rd_data_w = p4_h ? p4_mem[p4_rp][31:16] : p4_mem[p4_rp][15:0];
assign stall4_w      = (p4_cnt == 0);

//-----------------------------------------------------------------
// Device requests
//-----------------------------------------------------------------
// GPU DMA direction: Laxer GPU raises m2p_dreq in directions 1 and 2 (to GP0), p2m_dreq only in 3
reg gpu_dir_m2p_q;
always @(posedge clk_i)
if (rst_i)                gpu_dir_m2p_q <= 1'b1;
else if (gpu_m2p_dreq_i)  gpu_dir_m2p_q <= 1'b1;
else if (gpu_p2m_dreq_i)  gpu_dir_m2p_q <= 1'b0;

assign mdec_wreq_w = mdec_m2p_dreq_i && (mf_cnt == 0);
assign mdec_rreq_w = !mdec_reset_i && (mdec_p2m_dreq_i || (p1_cnt != 0));
assign gpu_req_w   = gpu_dir_m2p_q ? (gpu_m2p_dreq_i && (gf_cnt == 0)) : (gpu_p2m_dreq_i || (p2_cnt != 0));
assign spu_req_w   = (spu_m2p_dreq_i && (sf_cnt == 0) && !sh_q) || spu_p2m_dreq_i || (p4_cnt != 0);

//-----------------------------------------------------------------
// RAM reads: psf_dma requests -> AXI
//-----------------------------------------------------------------
reg [22:0] rq_adr  [0:1];
reg [ 2:0] rq_cnt  [0:1];
reg        rq_wp, rq_rp;
reg [ 1:0] rq_n;
reg        ar_pend_q;
reg [ 9:0] infl_q;      // read words requested, not yet returned

wire [3:0] rn_w     = {1'b0, rq_cnt[rq_rp]} + 4'd1;
wire [3:0] rn_new_w = {1'b0, ram_cnt_w} + 4'd1;          // request psf_dma gives this clock

// room in the device buffer for everything in flight plus a request of n words
function automatic logic room_f(input logic [9:0] need);
    room_f = 1'b1;
    if (st_todev_w)
    begin
        if (st_ch_w == 3'd0) room_f = ({3'd0, mf_cnt} + need + 10'd2) <= 10'd64;
        if (st_ch_w == 3'd2) room_f = ({3'd0, gf_cnt} + need + 10'd2) <= 10'd64;
        if (st_ch_w == 3'd4) room_f = ({3'd0, st_fifoin_w} + need + 10'd2) <= 10'd60;
    end
endfunction

wire room_r = room_f(infl_q + {6'd0, rn_w});

wire issue_w = (rq_n != 2'd0) && !ar_pend_q && room_r;
// A request that finds the queue empty and the read port free goes straight to AR (one clock
// earlier than through the queue).
wire bypass_w = ram_ena_w && (rq_n == 2'd0) && !ar_pend_q && room_f(infl_q + {6'd0, rn_new_w});
wire ar_hs   = mem_arvalid_o && mem_arready_i;

reg [22:0] ara_q; reg [2:0] arl_q;
assign mem_arvalid_o = ar_pend_q;
assign mem_araddr_o  = {11'd0, ara_q[20:2], 2'b00};
assign mem_arid_o    = AXI_ID[3:0];
assign mem_arlen_o   = {5'd0, arl_q};
assign mem_arburst_o = 2'd1;
assign mem_arsize_o  = 3'd2;
assign mem_rready_o  = 1'b1;

always @* dma_wr_r = mem_rvalid_i;

always @(posedge clk_i)
if (rst_i)
begin
    rq_wp <= 1'b0; rq_rp <= 1'b0; rq_n <= 2'd0;
    ar_pend_q <= 1'b0; ara_q <= 23'd0; arl_q <= 3'd0;
    infl_q <= 10'd0; reqprocessed_q <= 1'b0;
end
else
begin
    reqprocessed_q <= 1'b0;
    if (ram_ena_w && !bypass_w)
    begin
        rq_adr[rq_wp] <= ram_adr_w;
        rq_cnt[rq_wp] <= ram_cnt_w;
        rq_wp <= ~rq_wp;
    end
    if (issue_w)
    begin
        ar_pend_q <= 1'b1;
        ara_q     <= rq_adr[rq_rp];
        arl_q     <= rq_cnt[rq_rp];
        rq_rp     <= ~rq_rp;
    end
    else if (bypass_w)
    begin
        ar_pend_q <= 1'b1;
        ara_q     <= ram_adr_w;
        arl_q     <= ram_cnt_w;
    end
    rq_n <= rq_n + ((ram_ena_w && !bypass_w) ? 2'd1 : 2'd0) - (issue_w ? 2'd1 : 2'd0);
    if (ar_hs)
    begin
        ar_pend_q      <= 1'b0;
        reqprocessed_q <= 1'b1;
    end
    infl_q <= infl_q + (issue_w ? {6'd0, rn_w} : 10'd0) + (bypass_w ? {6'd0, rn_new_w} : 10'd0) - (mem_rvalid_i ? 10'd1 : 10'd0);
end

//-----------------------------------------------------------------
// CPU
//-----------------------------------------------------------------
assign can_dma_w     = cpu_paused_i && wr_idle_w && (infl_q == 10'd0) && (rq_n == 2'd0) && !ar_pend_q;   // nothing of the last transfer still on the way
// The CPU runs again when the transfer is over (PSX_MiSTer: dmaOn falls), it does not wait for the
// SDRAM to answer the last RAM writes. Its RAM accesses are held in axi4_wb_tap (ram_wr_busy_o)
// until those writes are done, so a CPU read after the DMA still sees the DMA data; I/O goes on.
assign cpu_inhibit_o = dma_request_w || dma_on_w || !m2p_idle_w;
assign ram_wr_busy_o = !wr_idle_w;
// Request-mode CPU slice begins only after the bridge and tap actually
// release ownership. A queued AXI write/device word cannot consume it.
assign cpu_bus_released_w = !cpu_inhibit_o && !cpu_paused_i &&
                            (infl_q == 10'd0) && (rq_n == 2'd0) && !ar_pend_q;

// Simulation-only event trace. No additional stalls or hardware debug logic.
`ifdef verilator
reg [63:0] f1_cycle_q;
reg [31:0] f1_dicr_prev_q, f1_chcr_prev_q, f1_words_q;
reg        f1_irq_prev_q;
always @(posedge clk_i)
if (rst_i) begin
    f1_cycle_q <= 0; f1_dicr_prev_q <= 0; f1_chcr_prev_q <= 0;
    f1_words_q <= 0; f1_irq_prev_q <= 0;
end else begin
    f1_cycle_q <= f1_cycle_q + 1;
    f1_dicr_prev_q <= dbg_dicr_w; f1_chcr_prev_q <= dbg_chcr1_w;
    f1_irq_prev_q <= irq_w;
    if (bus_write_r && bus_addr_r[6:4] == 3'd1 && bus_addr_r[3] && bus_wdata_r[24])
        f1_words_q <= 0;
    else if (p1_pop) f1_words_q <= f1_words_q + 1;
    if ($test$plusargs("f1_dma_trace")) begin
        if (bus_write_r && (bus_addr_r[6:4] == 3'd1 || bus_addr_r[6:2] == 5'h1d || bus_addr_r[6:2] == 5'h1c))
            $display("F1DMA %0d WRITE off=%02x data=%08x dicr_before=%08x chcr1_before=%08x", f1_cycle_q, bus_addr_r, bus_wdata_r, dbg_dicr_w, dbg_chcr1_w);
        if (bus_read_r && (bus_addr_r[6:4] == 3'd1 || bus_addr_r[6:2] == 5'h1d))
            $display("F1DMA %0d READ off=%02x dicr=%08x chcr1=%08x", f1_cycle_q, bus_addr_r, dbg_dicr_w, dbg_chcr1_w);
        if (dbg_chcr1_w != f1_chcr_prev_q || dbg_dicr_w != f1_dicr_prev_q)
            $display("F1DMA %0d STATE dicr=%08x chcr1=%08x dreq1=%b fifo=%0d words=%0d", f1_cycle_q, dbg_dicr_w, dbg_chcr1_w, mdec_rreq_w, p1_cnt, f1_words_q);
        if (dbg_dma1_complete_w)
            $display("F1DMA %0d DMA1 COMPLETE words=%0d dicr=%08x chcr1=%08x", f1_cycle_q, f1_words_q, dbg_dicr_w, dbg_chcr1_w);
        if (irq_w && !f1_irq_prev_q)
            $display("F1DMA %0d IRQ3 RISE dicr=%08x chcr1=%08x", f1_cycle_q, dbg_dicr_w, dbg_chcr1_w);
        if (mdec_reset_i)
            $display("F1DMA %0d MDEC RESET dicr=%08x chcr1=%08x", f1_cycle_q, dbg_dicr_w, dbg_chcr1_w);
    end
end
`endif
endmodule
