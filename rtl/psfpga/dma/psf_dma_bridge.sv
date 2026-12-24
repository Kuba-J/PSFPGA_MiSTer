//-----------------------------------------------------------------
// psf_dma_bridge : PSX_MiSTer DMA controller (rtl/psf/psf_dma.vhd = Robert Peip's dma.vhd) in
//                   place of the PS-FPGA DMA (rtl/psfpga/dma/dma.v). Same ports as dma.v, so
//                   psf_top only swaps the module.
//
//  * registers 1F801080..FF: psf_dma bus port (byte writes are merged with the register value;
//    DICR flag bits 24-30 are only written in the byte lane the CPU wrote)
//  * RAM reads : answered from a read-ahead window with console timing (1..4 words per request),
//                only when the device has room for the data.
//  * RAM writes: psf_dma write FIFO (clk3x = clk1x here) -> bounded AXI INCR writes on mem_*.
//  * devices   : PS-FPGA / Laxer handshakes (dreq / valid / accept).
//                memory -> device: small FIFOs in front of MDEC0, GPU and SPU (SPU halfwords packed
//                to words, low halfword first).
//                device -> memory: 4 word prefetch per channel; psf_dma waits while it is empty;
//                only as many words are taken from the device as the DMA still needs.
//                CD: byte port (psf_cdrom byte FIFO read strobe, like PSX_MiSTer's cd_top).
//  * CPU       : held while a DMA is requested or running. Access to a device also waits until
//                its DMA words are out. psf_dma starts a
//                transfer when the CPU data bus is quiet (cpu_paused_i) and all RAM writes are done.
//  * IRQ       : psf_dma DICR.31 level -> irq_module (rising edge).
// License: GPLv2
//-----------------------------------------------------------------
module psf_dma_bridge
#(
     parameter AXI_ID           = 0
    ,parameter RD_BURST         = 8      // max read burst (words)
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
    ,input           gpu_dma_copy_i         // CPU<->VRAM copy running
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
    ,input           cpu_pause_now_i        // bus is free now
    ,input           cpu_ram_wr_i           // CPU writes RAM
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
    ,output          gpu_hold_o             // device still has DMA words to take
    ,output          mdec_hold_o
    ,output          spu_hold_o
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
wire [23:0] pf_madr_w;
wire [31:0] pf_bcr_w;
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
    ,.pf_ch(bus_addr_r[6:4])
    ,.pf_madr(pf_madr_w)
    ,.pf_bcr(pf_bcr_w)
    ,.ram_ena(ram_ena_w)
    ,.dma_wr(dma_wr_r)
    ,.dma_reqprocessed(reqprocessed_q)
    ,.dma_data(dd_q)
    ,.ram_dmafifo_adr(wf_adr_w)
    ,.ram_dmafifo_data(wf_data_w)
    ,.ram_dmafifo_empty(wf_empty_w)
    ,.ram_dmafifo_read(wf_read_w)
    ,.dma_cache_Adr()
    ,.dma_cache_data()
    ,.dma_cache_write()
    ,.gpu_dmaRequest(gpu_req_w)
    ,.gpu_dmaDrawActive(1'b0)
    ,.gpu_dmaCopy(gpu_dma_copy_i)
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
// DMA1/2 and OTC. CD and SPU still write single words.
// A partial group is sealed as soon as the FIFO empties or the next
// address is not contiguous. No waiting for future device data.
//-----------------------------------------------------------------
reg        aw_pend_q, w_pend_q;
reg [31:0] wa_q;
(* ramstyle = "MLAB, no_rw_check" *) reg [31:0] wd_q [0:7];   // {bank, index}
reg [ 5:0] bout_q;
reg [ 1:0] send_idx_q, send_last_q;
reg        s_bank_q;
// group being filled
reg        gb_q, g_act_q, g_same_q, g_desc_q;
reg [18:0] g_low_q;             // lowest address (OTC)
reg [ 2:0] g_n_q;
reg [18:0] g_next_q;
reg [31:0] g_addr_q;
// full group waiting to be sent
reg        r_q, r_bank_q, r_desc_q;
reg        s_desc_q;
reg [ 1:0] r_last_q;
reg [31:0] r_addr_q;

wire [18:0] wf_word_w = wf_adr_w[20:2];
wire merge_channel_w = !st_todev_w && (st_ch_w == 3'd1 || st_ch_w == 3'd2 || st_ch_w == 3'd6);
// OTC goes down in memory: send as one burst from the lowest address
wire desc_w = (st_ch_w == 3'd6);
wire [7:0] row_end_w = desc_w ? 8'h00 : 8'hff;
// free, or the current write goes out now
wire slot_free_w = (!aw_pend_q || (mem_awvalid_o && mem_awready_i)) &&
                   (!w_pend_q  || (mem_wvalid_o && mem_wready_i && mem_wlast_o));
// fill one bank while the other is sent
wire start_w        = !wf_empty_w && !g_act_q && (!r_q || slot_free_w) && (bout_q < 6'd30);
// wait for more words if they are coming
wire wf_coming_w    = st_write_pipe_busy_w;
wire start_gather_w = start_w && merge_channel_w && (!st_write_near_empty_w || st_working_w || wf_coming_w) &&
                      (wf_word_w[7:0] != row_end_w);
wire append_w       = g_act_q && !wf_empty_w && g_same_q && (wf_word_w == g_next_q);
wire g_wait_w       = g_act_q && wf_empty_w && wf_coming_w && g_same_q;
wire seal_w         = (start_w && !start_gather_w) ||
                      (g_act_q && !g_wait_w && (!append_w || g_n_q == 3'd3 || wf_word_w[7:0] == row_end_w));
wire [31:0] seal_addr_w = start_w  ? {11'd0, wf_word_w, 2'b00} :
                          !g_desc_q ? g_addr_q :
                          append_w ? {11'd0, wf_word_w, 2'b00} : {11'd0, g_low_q, 2'b00};
wire [ 1:0] seal_last_w = start_w ? 2'd0 : append_w ? g_n_q[1:0] : (g_n_q[1:0] - 2'd1);
wire load_r_w      = slot_free_w && r_q;
wire load_seal_w   = slot_free_w && !r_q && seal_w;
wire seal_to_r_w   = seal_w && !load_seal_w;
assign wf_read_w = start_w || append_w;

assign mem_awvalid_o = aw_pend_q;
assign mem_awaddr_o  = wa_q;
assign mem_awid_o    = AXI_ID[3:0];
assign mem_awlen_o   = {6'd0, send_last_q};
assign mem_awburst_o = 2'd1;
assign mem_awsize_o  = 3'd2;
assign mem_wvalid_o  = w_pend_q;
assign mem_wdata_o   = wd_q[{s_bank_q, s_desc_q ? (send_last_q - send_idx_q) : send_idx_q}];
assign mem_wstrb_o   = 4'hF;
assign mem_wlast_o   = (send_idx_q == send_last_q);
assign mem_bready_o  = 1'b1;

wire aw_hs = mem_awvalid_o & mem_awready_i;
wire w_hs = mem_wvalid_o & mem_wready_i;
wire b_hs = mem_bvalid_i;

always @(posedge clk_i)
begin
    if (start_w || append_w) wd_q[{gb_q, start_w ? 2'd0 : g_n_q[1:0]}] <= wf_data_w;
end

always @(posedge clk_i)
if (rst_i)
begin
    aw_pend_q <= 1'b0;
    w_pend_q <= 1'b0;
    wa_q <= 32'd0;
    bout_q <= 6'd0;
    send_idx_q <= 2'd0;
    send_last_q <= 2'd0;
    s_bank_q <= 1'b0;
    gb_q <= 1'b0;
    g_act_q <= 1'b0;
    g_same_q <= 1'b0;
    g_desc_q <= 1'b0;
    g_low_q <= 19'd0;
    r_desc_q <= 1'b0;
    s_desc_q <= 1'b0;
    g_n_q <= 3'd0;
    g_next_q <= 19'd0;
    g_addr_q <= 32'd0;
    r_q <= 1'b0;
    r_bank_q <= 1'b0;
    r_last_q <= 2'd0;
    r_addr_q <= 32'd0;
end
else
begin
    if (aw_hs) aw_pend_q <= 1'b0;
    if (w_hs) begin
        if (mem_wlast_o) w_pend_q <= 1'b0;
        else send_idx_q <= send_idx_q + 2'd1;
    end

    // fill
    if (start_w) begin
        g_addr_q <= {11'd0, wf_word_w, 2'b00};
        g_n_q    <= 3'd1;
        g_next_q <= desc_w ? (wf_word_w - 19'd1) : (wf_word_w + 19'd1);
        g_same_q <= (wf_word_w[7:0] != row_end_w);
        g_act_q  <= start_gather_w;
        g_desc_q <= desc_w;
        g_low_q  <= wf_word_w;
    end else if (append_w) begin
        g_n_q    <= g_n_q + 3'd1;
        g_next_q <= g_desc_q ? (wf_word_w - 19'd1) : (wf_word_w + 19'd1);
        g_same_q <= (wf_word_w[7:0] != row_end_w);
        g_low_q  <= wf_word_w;
    end
    if (seal_w) begin
        g_act_q <= 1'b0;
        gb_q    <= ~gb_q;
    end

    // send
    if (load_r_w) begin
        aw_pend_q <= 1'b1;  w_pend_q <= 1'b1;
        wa_q <= r_addr_q;  s_bank_q <= r_bank_q;  s_desc_q <= r_desc_q;
        send_idx_q <= 2'd0;  send_last_q <= r_last_q;
        r_q <= 1'b0;
    end else if (load_seal_w) begin
        aw_pend_q <= 1'b1;  w_pend_q <= 1'b1;
        wa_q <= seal_addr_w;  s_bank_q <= gb_q;  s_desc_q <= g_desc_q && !start_w;
        send_idx_q <= 2'd0;  send_last_q <= seal_last_w;
    end
    if (seal_to_r_w) begin
        r_q <= 1'b1;
        r_bank_q <= gb_q;
        r_desc_q <= g_desc_q && !start_w;
        r_addr_q <= seal_addr_w;
        r_last_q <= seal_last_w;
    end

    // A B response retires a whole AW, not an individual W beat.
    bout_q <= bout_q + (aw_hs ? 6'd1 : 6'd0) -
              (b_hs && (bout_q != 6'd0 || aw_hs) ? 6'd1 : 6'd0);
end

assign wr_idle_w = wf_empty_w && !st_write_pipe_busy_w && !g_act_q && !r_q && !aw_pend_q && !w_pend_q && (bout_q == 6'd0);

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
// RAM reads (memory -> device), same timing as PSX_MiSTer
//-----------------------------------------------------------------
// Request at P is taken at S = max(P, previous S + 4), ack at S+2, data from S+4.
// Data comes from the read-ahead window. If it is late, it goes out as soon as it arrives.
reg [22:0] rq_adr  [0:1];
reg [ 2:0] rq_cnt  [0:1];
reg        rq_wp, rq_rp;
reg [ 1:0] rq_n;

wire        rv_w   = (rq_n != 2'd0) || ram_ena_w;
wire [22:0] ra_w   = (rq_n != 2'd0) ? rq_adr[rq_rp] : ram_adr_w;
wire [ 2:0] rc_w   = (rq_n != 2'd0) ? rq_cnt[rq_rp] : ram_cnt_w;
wire [ 3:0] rn_w   = {1'b0, rc_w} + 4'd1;

reg  [ 2:0] ref_gap_q;          // clocks until the next request can be taken
reg  [ 4:0] dl_left_q;          // words still to give to psf_dma
reg         dl_wait_q;          // wait one more clock before the first word
reg  [22:0] d_addr_q;           // address of the next word to give
reg         dma_wr_q;
reg  [31:0] dd_q;

// room for n more words in the device buffer
function automatic logic room_f(input logic [9:0] need);
    room_f = 1'b1;
    if (st_todev_w)
    begin
        if (st_ch_w == 3'd0) room_f = ({3'd0, mf_cnt} + need + 10'd2) <= 10'd64;
        if (st_ch_w == 3'd2) room_f = ({3'd0, gf_cnt} + need + 10'd2) <= 10'd64;
        if (st_ch_w == 3'd4) room_f = ({3'd0, st_fifoin_w} + need + 10'd2) <= 10'd60;
    end
endfunction

// read-ahead window: [w_base, w_end)
localparam [6:0] W_SIZE  = 7'd32;     // words kept
localparam [6:0] W_AHEAD = 7'd16;     // words read ahead
// Any RAM write clears the window, so it never holds old data.
(* ramstyle = "MLAB, no_rw_check" *) reg [31:0] wa_mem [0:31];
reg         w_valid_q;
reg  [22:0] w_base_q;           // start
reg  [22:0] w_lim_q;            // do not read past this
reg  [ 4:0] w_bi_q;             // index of w_base
reg  [22:0] w_end_q;            // next address to read
reg  [ 6:0] w_cnt_q;            // words already here
reg  [ 5:0] s_infl_q;           // words on the way
reg  [ 7:0] s_disc_q;           // words on the way to throw away
reg         ar_pend_q;
reg  [22:0] ara_q; reg [3:0] arl_q;

wire ar_hs = mem_arvalid_o && mem_arready_i;

// Linked list: read only the current node, then jump to the next one.
reg         ll_hdr_q;           // next word is a header
reg         ll_hdr1_q;          // header is in dd_q
reg         ll_node_q;          // node end and next are known
reg         ll_last_q;          // last node
reg  [22:0] ll_hadr_q;          // address after the header
reg  [22:0] ll_end_q;           // node end
reg  [22:0] ll_next_q;
wire        ll_w      = (st_sync_w == 2'd2) && st_todev_w;

wire [22:0] w_span_b_w = w_end_q - w_base_q;                     // size in bytes
wire [ 6:0] w_span_w   = w_span_b_w[8:2];
// CHCR write starts the window at MADR
wire        pf_start_w = bus_write_r && (bus_addr_r[3:0] == 4'h8) && (bus_addr_r[6:4] != 3'd7) &&
                         cfg_data_wr_i[24] && cfg_data_wr_i[0] && !cfg_data_wr_i[1] && (cfg_sel_i == 4'hF) &&
                         (dl_left_q == 5'd0);   // not while words are still owed
// A RAM write clears the window, but only after the owed words are out.
reg         s_dropp_q;
wire        s_wr_w     = cpu_ram_wr_i || wf_read_w || (cd3_awvalid_o && cd3_awready_i);
wire        s_drop_w   = (s_wr_w || s_dropp_q) && (dl_left_q == 5'd0);

// address is in the window or right at its end
wire [22:0] ra_off_b_w = ra_w - w_base_q;
wire        s_hit_w    = w_valid_q && (ra_w[1:0] == 2'b00) && (ra_off_b_w <= w_span_b_w) && (ra_off_b_w[22:9] == 14'd0);
// while words are owed, take only the next ones in order
wire        s_next_w   = (ra_w == d_addr_q + {16'd0, dl_left_q, 2'b00});
// max 16 words owed, so the counter cannot overflow when RAM is slow
wire        take_w     = rv_w && (ref_gap_q == 3'd0) && (dl_left_q <= 5'd12) &&
                         room_f({5'd0, dl_left_q} + {6'd0, rn_w}) &&
                         ((dl_left_q == 5'd0) || (s_hit_w && s_next_w));
wire        restart_w  = take_w && !s_hit_w;
wire        ll_go_w    = ll_node_q && !ll_last_q && (dl_left_q == 5'd0) && !rv_w && (d_addr_q >= ll_end_q);

// next read: stay in one SDRAM row, not too far ahead, drop old words to make room
wire [ 8:0] s_rowleft_w = 9'd256 - {1'b0, w_end_q[9:2]};
wire [22:0] s_limleft_b_w = w_lim_q - w_end_q;                              // bytes left
wire [ 3:0] s_len0_w    = (s_rowleft_w < 9'(RD_BURST)) ? (s_rowleft_w[3:0] - 4'd1) : 4'(RD_BURST - 1);
wire [ 3:0] s_len_w     = (s_limleft_b_w[22:2] <= {17'd0, s_len0_w}) ? (s_limleft_b_w[5:2] - 4'd1) : s_len0_w;
wire        s_room_w    = (w_lim_q > w_end_q);
wire [22:0] s_ahead_b_w = w_end_q - d_addr_q - {16'd0, dl_left_q, 2'b00};
wire [ 6:0] s_need_w    = w_span_w + {3'd0, s_len_w} + 7'd1;                  // size after the read
wire [ 6:0] s_drop_n_w  = (s_need_w > W_SIZE) ? (s_need_w - W_SIZE) : 7'd0;   // old words to drop
wire [22:0] d_off_b_w   = d_addr_q - w_base_q;
// The first read goes out together with the CHCR write.
// If the length is known, do not read past the end.
wire        pf_known_w   = (cfg_data_wr_i[10:9] == 2'b00) ||
                           ((cfg_data_wr_i[10:9] == 2'b01) && (pf_bcr_w[31:16] == 16'd1));
wire [16:0] pf_words_w   = (pf_bcr_w[15:0] == 16'd0) ? 17'h10000 : {1'b0, pf_bcr_w[15:0]};
wire        pf_ll_w      = (cfg_data_wr_i[10:9] == 2'b10);
wire [22:0] pf_lim_w     = pf_ll_w ? (pf_madr_w[22:0] + 23'd16) : pf_known_w ? (pf_madr_w[22:0] + {4'd0, pf_words_w, 2'b00}) : 23'h7FFFFF;
wire [ 8:0] pf_rowleft_w = 9'd256 - {1'b0, pf_madr_w[9:2]};
wire [16:0] pf_lenmax_w  = (pf_rowleft_w < 9'(RD_BURST)) ? {8'd0, pf_rowleft_w} : 17'(RD_BURST);
wire [16:0] pf_words_l_w = pf_ll_w ? 17'd4 : pf_words_w;
wire [16:0] pf_n_w       = ((pf_known_w || pf_ll_w) && pf_words_l_w < pf_lenmax_w) ? pf_words_l_w : pf_lenmax_w;
wire [ 3:0] pf_len_w     = pf_n_w[3:0] - 4'd1;
wire        pf_ar_w      = pf_start_w && !ar_pend_q && wr_idle_w && !take_w && !s_drop_w;
wire        s_issue_w   = w_valid_q && s_room_w && !ar_pend_q && wr_idle_w && !s_drop_w && !pf_start_w && !restart_w && !ll_go_w &&
                          ($signed(s_ahead_b_w) < $signed({14'd0, W_AHEAD, 2'b00})) &&
                          ({16'd0, s_drop_n_w} <= {2'd0, d_off_b_w[22:2]}) &&       // never drop owed words
                          (w_cnt_q >= s_drop_n_w) &&
                          ((s_drop_n_w == 7'd0) || !(take_w && (dl_left_q == 5'd0)));   // or words being taken right now

// first throw away words from the old window
wire        r_keep_w  = mem_rvalid_i && (s_disc_q == 8'd0);
wire [ 6:0] d_idx_w   = d_off_b_w[8:2];
wire        d_have_w  = w_valid_q && (d_off_b_w[22:9] == 14'd0) && (d_idx_w < w_cnt_q);
// the word we need arrives right now
wire        d_byp_w   = r_keep_w && (d_off_b_w[22:9] == 14'd0) && (d_off_b_w[8:0] == {w_cnt_q, 2'b00});
wire        dl_go_w   = (dl_left_q != 5'd0) && !dl_wait_q && (d_have_w || d_byp_w);
wire [ 4:0] wa_i_w    = w_bi_q + w_cnt_q[4:0];
wire [31:0] r_word_w  = mem_rdata_i;
wire        wm_ok_w   = !rst_i && !(restart_w || pf_start_w || s_drop_w || ll_go_w);
wire        wm_we_a_w = wm_ok_w && r_keep_w;
wire [ 4:0] wr_i_w    = w_bi_q + d_idx_w[4:0];
wire [31:0] wa_rd_w   = wa_mem[wr_i_w];
wire [31:0] dl_word_w = d_have_w ? wa_rd_w : r_word_w;

assign mem_arvalid_o = ar_pend_q | pf_ar_w;
assign mem_araddr_o  = ar_pend_q ? {11'd0, ara_q[20:2], 2'b00} : {11'd0, pf_madr_w[20:2], 2'b00};
assign mem_arid_o    = AXI_ID[3:0];
assign mem_arlen_o   = {4'd0, ar_pend_q ? arl_q : pf_len_w};
assign mem_arburst_o = 2'd1;
assign mem_arsize_o  = 3'd2;
assign mem_rready_o  = 1'b1;

always @* dma_wr_r = dma_wr_q;

always @(posedge clk_i)
if (rst_i)
begin
    rq_wp <= 1'b0; rq_rp <= 1'b0; rq_n <= 2'd0;
    ref_gap_q <= 3'd0; dl_left_q <= 5'd0; dl_wait_q <= 1'b0; dma_wr_q <= 1'b0;
    reqprocessed_q <= 1'b0;
    w_valid_q <= 1'b0; w_cnt_q <= 7'd0; w_bi_q <= 5'd0; w_lim_q <= 23'h7FFFFF;
    s_infl_q <= 6'd0; s_disc_q <= 8'd0; s_dropp_q <= 1'b0;
    ll_hdr_q <= 1'b0; ll_hdr1_q <= 1'b0; ll_node_q <= 1'b0; ll_last_q <= 1'b0;
    ar_pend_q <= 1'b0; ara_q <= 23'd0; arl_q <= 4'd0;
end
else
begin
    // one request at a time
    if (ram_ena_w && !(take_w && (rq_n == 2'd0)))
    begin
        rq_adr[rq_wp] <= ram_adr_w;
        rq_cnt[rq_wp] <= ram_cnt_w;
        rq_wp <= ~rq_wp;
    end
    if (take_w && (rq_n != 2'd0))
        rq_rp <= ~rq_rp;
    rq_n <= rq_n + ((ram_ena_w && !(take_w && (rq_n == 2'd0))) ? 2'd1 : 2'd0) - ((take_w && (rq_n != 2'd0)) ? 2'd1 : 2'd0);

    // request timing
    reqprocessed_q <= take_w;
    if (take_w)                 ref_gap_q <= 3'd3;
    else if (ref_gap_q != 3'd0) ref_gap_q <= ref_gap_q - 3'd1;

    dma_wr_q <= dl_go_w;
    if (dl_go_w) dd_q <= dl_word_w;
    if (take_w)
    begin
        dl_left_q <= dl_left_q + {1'b0, rn_w} - (dl_go_w ? 5'd1 : 5'd0);
        dl_wait_q <= (dl_left_q == 5'd0) || ((dl_left_q == 5'd1) && dl_go_w);
        if (dl_left_q == 5'd0) d_addr_q <= ra_w;
        else if (dl_go_w)      d_addr_q <= d_addr_q + 23'd4;
    end
    else
    begin
        if (dl_go_w) begin dl_left_q <= dl_left_q - 5'd1; d_addr_q <= d_addr_q + 23'd4; end
        dl_wait_q <= 1'b0;
    end

    if (ar_hs) ar_pend_q <= 1'b0;
    s_dropp_q <= (s_wr_w || s_dropp_q) && (dl_left_q != 5'd0);

    if (restart_w || pf_start_w || s_drop_w || ll_go_w)
    begin
        // new window: ignore what is still coming for the old one
        w_valid_q <= take_w || pf_start_w || (ll_go_w && !s_drop_w);
        w_base_q  <= take_w ? ra_w : pf_start_w ? pf_madr_w[22:0] : ll_next_q;
        w_lim_q   <= take_w ? (ll_w ? ra_w + {17'd0, rn_w, 2'b00} : 23'h7FFFFF) : pf_start_w ? pf_lim_w : (ll_next_q + 23'd16);
        w_end_q   <= take_w ? ra_w : pf_start_w ? pf_madr_w[22:0] : ll_next_q;
        w_cnt_q   <= 7'd0;
        w_bi_q    <= w_bi_q + w_cnt_q[4:0] + (r_keep_w ? 5'd1 : 5'd0);
        s_disc_q  <= s_disc_q + {2'd0, s_infl_q} - (mem_rvalid_i ? 8'd1 : 8'd0);
        s_infl_q  <= 6'd0;
        if (pf_ar_w)
        begin
            s_infl_q  <= {2'd0, pf_len_w} + 6'd1;
            w_end_q   <= pf_madr_w[22:0] + {16'd0, ({1'b0, pf_len_w} + 5'd1), 2'b00};
            ar_pend_q <= !mem_arready_i;
            ara_q     <= pf_madr_w[22:0];
            arl_q     <= pf_len_w;
        end
    end
    else
    begin
        if (mem_rvalid_i && (s_disc_q != 8'd0)) s_disc_q <= s_disc_q - 8'd1;
        s_infl_q <= s_infl_q + (s_issue_w ? ({2'd0, s_len_w} + 6'd1) : 6'd0) - (r_keep_w ? 6'd1 : 6'd0);
        if (s_issue_w)
        begin
            ar_pend_q <= 1'b1; ara_q <= w_end_q; arl_q <= s_len_w;
            w_end_q   <= w_end_q + {16'd0, ({1'b0, s_len_w} + 5'd1), 2'b00};
            w_base_q  <= w_base_q + {14'd0, s_drop_n_w, 2'b00};
            w_bi_q    <= w_bi_q + s_drop_n_w[4:0];
        end
        w_cnt_q <= w_cnt_q + (r_keep_w ? 7'd1 : 7'd0) - (s_issue_w ? s_drop_n_w : 7'd0);
    end
    // linked list: header, node end, next node
    if (take_w)       ll_hdr_q <= ll_w && !st_working_w;
    else if (dl_go_w) ll_hdr_q <= 1'b0;
    ll_hdr1_q <= dl_go_w && ll_hdr_q;
    if (dl_go_w && ll_hdr_q) ll_hadr_q <= d_addr_q + 23'd4;
    if (pf_start_w || ll_go_w || s_wr_w || (take_w && !st_working_w)) ll_node_q <= 1'b0;
    else if (ll_hdr1_q)
    begin
        ll_node_q <= 1'b1;
        ll_last_q <= dd_q[23];
        ll_next_q <= {dd_q[22:2], 2'b00};
        ll_end_q  <= ll_hadr_q + {13'd0, dd_q[31:24], 2'b00};
    end
    if (ll_go_w && !take_w) d_addr_q <= ll_next_q;
    if (ll_node_q && w_valid_q && ll_w && (ll_end_q > w_lim_q) && !(restart_w || pf_start_w || s_drop_w || ll_go_w)) w_lim_q <= ll_end_q;
    // psf_dma asks in fours, so it may go past the limit
    if (take_w && s_hit_w && ((ra_w + {17'd0, rn_w, 2'b00}) > w_lim_q))
        w_lim_q <= ra_w + {17'd0, rn_w, 2'b00};
end

wire rd_idle_w = (rq_n == 2'd0) && (dl_left_q == 5'd0);

// window memory
always @(posedge clk_i)
begin
    if (wm_we_a_w) wa_mem[wa_i_w] <= r_word_w;
end

//-----------------------------------------------------------------
// CPU
//-----------------------------------------------------------------
assign can_dma_w     = (cpu_paused_i || cpu_pause_now_i) && wr_idle_w && rd_idle_w;   // nothing left from the last transfer
// The CPU runs again when the transfer is over (PSX_MiSTer: dmaOn falls), it does not wait for the
// SDRAM to answer the last RAM writes. Its RAM accesses are held in axi4_wb_tap (ram_wr_busy_o)
// until those writes are done, so a CPU read after the DMA still sees the DMA data; I/O goes on.
// CPU is held while the DMA runs
assign cpu_inhibit_o = dma_request_w || dma_on_w;
assign gpu_hold_o    = (gf_cnt != 0);
assign mdec_hold_o   = (mf_cnt != 0);
assign spu_hold_o    = (sf_cnt != 0) || sh_q;
assign ram_wr_busy_o = !wr_idle_w;
// CPU gets its turn between blocks once the bus is free
assign cpu_bus_released_w = !cpu_inhibit_o && !cpu_paused_i;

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
