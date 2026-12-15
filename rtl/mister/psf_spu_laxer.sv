// ---------------------------------------------------------------------------------------------
// psf_spu_laxer : Laxer3a SPU (github.com/Laxer3a/MDEC, hdlSPU) on the PS-FPGA peripheral bus,
//                 sound RAM in the MiSTer SDRAM module (sdram_spu.sv)
//
//  config bus : pipelined wishbone. The SPU registers are 16 bit; a 32 bit access is split in
//               two 16 bit accesses. The request is held with stall until it is done, then it is
//               accepted and acknowledged on the next cycle (same scheme as psf_bus_seq).
//  DMA4 m2p   : 32 bit words -> two 16 bit SPUDACK writes into the SPU transfer FIFO
//  DMA4 p2m   : SPUDREQ pulses carry 16 bit RAM data -> packed into 32 bit words
// ---------------------------------------------------------------------------------------------
module psf_spu_laxer
(
	input             clk1x,
	input             clk3x,
	input             reset,
	input             reverb_off_i,

	input      [31:0] cfg_addr_i,
	input      [31:0] cfg_data_wr_i,
	input             cfg_stb_i,
	input             cfg_cyc_i,
	input       [3:0] cfg_sel_i,
	input             cfg_we_i,
	output reg [31:0] cfg_data_rd_o,
	output            cfg_stall_o,
	output reg        cfg_ack_o,
	output            cfg_err_o,
	output            irq_o,

	output            m2p_dreq_o,
	input             m2p_valid_i,
	input      [31:0] m2p_data_i,
	output            m2p_accept_o,
	output            p2m_dreq_o,
	output            p2m_valid_o,
	output     [31:0] p2m_data_o,
	input             p2m_accept_i,

	output reg        spu_tick,          // 44.1 kHz, for the CD unit
	input      [15:0] cd_left,
	input      [15:0] cd_right,
	output reg [15:0] sound_out_left,
	output reg [15:0] sound_out_right,

`ifdef PSF_RAM_SDRAM1
	// sound RAM in the shared SDRAM controller (sdram_shared.sv, in psf_core)
	output     [17:0] ram_adr_o,
	output            ram_rd_o,
	output            ram_wr_o,
	output     [15:0] ram_wdata_o,
	input      [15:0] ram_rdata_i,
	output            ram_idle_win_o    // no sound RAM access for a while: refresh window
`else
	inout      [15:0] SDRAM_DQ,
	output     [12:0] SDRAM_A,
	output            SDRAM_DQML,
	output            SDRAM_DQMH,
	output      [1:0] SDRAM_BA,
	output            SDRAM_nCS,
	output            SDRAM_nWE,
	output            SDRAM_nRAS,
	output            SDRAM_nCAS,
	output            SDRAM_CKE,
	output            SDRAM_CLK
`endif
);

// ------------------------------------------------------------------ SPU core
reg         spu_cs, spu_rd, spu_wr;
reg   [9:0] spu_addr;
reg  [15:0] spu_din;
wire [15:0] spu_dout;
wire        spu_dout_valid;
wire        spu_int;
wire        spudreq;
reg         spudack;
wire [15:0] dma_half;

wire [17:0] ram_adr;
wire        ram_rd, ram_wr;
wire [15:0] ram_wdata, ram_rdata;
wire [15:0] aoutl, aoutr;
wire        validout;
wire        refresh_slot;
wire        dma_read_mode;
wire        dma_write_mode, spu_fifo_empty;
wire        dma_read_ready;
wire        dma_write_pending;
wire        dma_read_fill;

// OSD status may originate outside clk1x. Synchronize before using it.
reg reverb_off_meta = 1'b0;
reg reverb_off_sync = 1'b0;
always @(posedge clk1x) begin
	reverb_off_meta <= reverb_off_i;
	reverb_off_sync <= reverb_off_meta;
end

SPU_laxer u_spu
(
	.i_debugReverbOff(reverb_off_sync),
	.i_clk          (clk1x),
	.n_rst          (~reset),
	.SPUCS          (spu_cs),
	.SRD            (spu_rd),
	.SWRO           (spu_wr),
	.addr           (spu_addr),
	.dataIn         (spudack ? dma_half : spu_din),
	.dataOut        (spu_dout),
	.dataOutValid   (spu_dout_valid),
	.SPUINT         (spu_int),
	.SPUDREQ        (spudreq),
	.SPUDACK        (spudack),
	.i_dmaReadReady (dma_read_ready),
	.i_dmaReadFill  (dma_read_fill),
	.i_dmaWritePending(dma_write_pending),
	.o_adrRAM       (ram_adr),
	.o_dataReadRAM  (ram_rd),
	.o_dataWriteRAM (ram_wr),
	.i_dataInRAM    (ram_rdata),
	.o_dataOutRAM   (ram_wdata),
	.CDRomInL       (cd_left),
	.CDRomInR       (cd_right),
	.inputL         (1'b1),
	.inputR         (1'b1),
	.AOUTL          (aoutl),
	.AOUTR          (aoutr),
	.VALIDOUT       (validout),
	.o_refreshSlot  (refresh_slot),
	.o_dmaRead      (dma_read_mode),
	.o_dmaWrite     (dma_write_mode),
	.o_fifoEmpty    (spu_fifo_empty)
);

assign irq_o     = spu_int;
assign cfg_err_o = 1'b0;

always @(posedge clk1x) begin
	spu_tick <= validout;
	if (validout) begin
		sound_out_left  <= aoutl;
		sound_out_right <= aoutr;
	end
end

`ifdef PSF_RAM_SDRAM1
assign ram_adr_o   = ram_adr;
assign ram_rd_o    = ram_rd;
assign ram_wr_o    = ram_wr;
assign ram_wdata_o = ram_wdata;
assign ram_rdata   = ram_rdata_i;

// Refresh window: the sample is sent out (VALIDOUT) in the 2nd last reverb voice slots; the
// rest of the reverb pass has no sound RAM access (next access: voice 0 of the next sample,
// about 66 cycles after VALIDOUT). The window covers the 40 cycles after VALIDOUT.
reg [5:0] idle_cnt = 0;
always @(posedge clk1x) begin
	if (reset) idle_cnt <= 0;
	else if (validout) idle_cnt <= 6'd40;
	else if (idle_cnt != 0) idle_cnt <= idle_cnt - 1'd1;
end
assign ram_idle_win_o = (idle_cnt != 0);

`ifdef SIM_SDRAM_MODEL
// the window (and 6 cycles after it, refresh still running) must not see a sound RAM access
reg [3:0] idle_tail = 0;
always @(posedge clk1x) begin
	if (idle_cnt != 0) idle_tail <= 4'd6;
	else if (idle_tail != 0) idle_tail <= idle_tail - 1'd1;
	if (!reset && (idle_cnt != 0 || idle_tail != 0) && (ram_rd || ram_wr))
		$fatal(1, "psf_spu_laxer: sound RAM access in the refresh window");
end
`endif
`else
sdram_spu u_sdram
(
	.clk1x(clk1x), .clk3x(clk3x), .spu_reset(reset),
	.spu_adr(ram_adr), .spu_rd(ram_rd), .spu_wr(ram_wr), .spu_wdata(ram_wdata), .spu_rdata(ram_rdata),
	.spu_refresh_slot(refresh_slot),
	.SDRAM_DQ(SDRAM_DQ), .SDRAM_A(SDRAM_A), .SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH),
	.SDRAM_BA(SDRAM_BA), .SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE), .SDRAM_nRAS(SDRAM_nRAS),
	.SDRAM_nCAS(SDRAM_nCAS), .SDRAM_CKE(SDRAM_CKE), .SDRAM_CLK(SDRAM_CLK)
);
`endif

// ------------------------------------------------------------------ CPU register access
localparam S_IDLE = 4'd0, S_LO = 4'd1, S_LOW = 4'd2, S_HI = 4'd3, S_HIW = 4'd4, S_DONE = 4'd5,
           S_DWL = 4'd6, S_DWH = 4'd7, S_DWHW = 4'd8;   // DMA word -> data port 1F801DA8 (not DMA write mode)
reg  [3:0] st = S_IDLE;
reg        dw_accept = 1'b0;
reg [15:0] rd_lo, rd_hi;
wire       need_lo = |cfg_sel_i[1:0];
wire       need_hi = |cfg_sel_i[3:2];

assign cfg_stall_o = cfg_stb_i & (st != S_DONE);

always @(posedge clk1x) begin
	spu_cs    <= 1'b0;
	spu_rd    <= 1'b0;
	spu_wr    <= 1'b0;
	cfg_ack_o <= 1'b0;
	dw_accept <= 1'b0;
	if (reset) begin
		st <= S_IDLE;
	end else case (st)
		// On the console a DMA word for the SPU is a bus write to the transfer FIFO (1F801DA8) and the
		// transfer completes in every SPUCNT transfer mode; the mode only decides what the SPU does
		// with the FIFO and whether DREQ is set. Outside DMA write mode the word goes to the data port
		// like a CPU write (low half first), so the channel never waits for a mode the game didn't set.
		S_IDLE: if (!cfg_stb_i && m2p_valid_i && !dma_write_mode && mw_cnt == 0 && !dw_accept) begin
			spu_cs   <= 1'b1;
			spu_wr   <= 1'b1;
			spu_addr <= 10'h1A8;
			spu_din  <= m2p_data_i[15:0];
			st       <= S_DWL;
		end else if (cfg_stb_i) begin
			if (need_lo) begin
				spu_cs   <= 1'b1;
				spu_rd   <= ~cfg_we_i;
				spu_wr   <=  cfg_we_i;
				spu_addr <= {cfg_addr_i[9:2], 2'b00};
				spu_din  <= cfg_data_wr_i[15:0];
				st       <= S_LO;
			end else begin
				spu_cs   <= 1'b1;
				spu_rd   <= ~cfg_we_i;
				spu_wr   <=  cfg_we_i;
				spu_addr <= {cfg_addr_i[9:2], 2'b10};
				spu_din  <= cfg_data_wr_i[31:16];
				st       <= S_HI;
			end
		end
		S_LO:  st <= S_LOW;                                   // SPU sees the access in this cycle
		S_LOW: begin                                          // read data valid (1 cycle after SRD)
			rd_lo <= spu_dout;
			if (need_hi) begin
				spu_cs   <= 1'b1;
				spu_rd   <= ~cfg_we_i;
				spu_wr   <=  cfg_we_i;
				spu_addr <= {cfg_addr_i[9:2], 2'b10};
				spu_din  <= cfg_data_wr_i[31:16];
				st       <= S_HI;
			end else st <= S_DONE;
		end
		S_HI:  st <= S_HIW;
		S_HIW: begin
			rd_hi <= spu_dout;
			st    <= S_DONE;
		end
		S_DONE: begin                                         // request accepted (stall low) now
			cfg_ack_o     <= 1'b1;
			cfg_data_rd_o <= {need_hi ? rd_hi : rd_lo, need_lo ? rd_lo : rd_hi};
			st            <= S_IDLE;
		end
		S_DWL: st <= S_DWH;
		S_DWH: begin
			spu_cs   <= 1'b1;
			spu_wr   <= 1'b1;
			spu_addr <= 10'h1A8;
			spu_din  <= m2p_data_i[31:16];
			st       <= S_DWHW;
		end
		S_DWHW: begin
			dw_accept <= 1'b1;                                // word taken, source may advance
			st        <= S_IDLE;
		end
		default: st <= S_IDLE;
	endcase
end

// ------------------------------------------------------------------ DMA write (memory -> SPU)
reg  [31:0] mw_data;
reg   [1:0] mw_cnt = 0;                    // halves still to send
assign dma_half     = (mw_cnt == 2'd2) ? mw_data[15:0] : mw_data[31:16];
// A DMA word can only be accepted while the SPU is in DMA write mode.
// CHCR remains busy if the game stops the SPU in the middle of a block.
// The source keeps valid/data stable until accept. Capture a word privately,
// but acknowledge the bus only on the edge that commits its high half to SPU FIFO.
// This also keeps the active DMA bridge's CPU hold until the entire word is delivered.
wire mw_start = dma_write_mode && (mw_cnt == 0) && (st == S_IDLE) && !cfg_stb_i;
assign dma_write_pending = (mw_cnt != 0);
assign m2p_accept_o = !reset && ((dma_write_mode && spudack && (mw_cnt == 2'd1)) || dw_accept);
assign m2p_dreq_o   = !reset && dma_write_mode && spu_fifo_empty && !dma_write_pending;

// ------------------------------------------------------------------ DMA read (SPU -> memory)
// A hardware read request follows the collection of 32 halfwords. Buffer
// sixteen complete words before asserting DREQ; hold the block until consumed.
reg  [15:0] pr_lo;
reg         pr_half = 0;
reg  [31:0] pr_mem [0:15];
reg   [3:0] pr_wp = 0, pr_rp = 0;
reg   [4:0] pr_count = 0;
reg         pr_draining = 0;
assign dma_read_ready = !reset && dma_read_mode && pr_draining && (pr_count != 0);
assign dma_read_fill = !reset && dma_read_mode && !pr_draining;
// Outside DMA read mode the transfer FIFO has no data for the DMA: the word reads as 0 (PSX_MiSTer
// returns 0 from an empty FIFO) and the channel completes as on the console. DREQ stays off.
assign p2m_valid_o = dma_read_ready || (!reset && !dma_read_mode);
assign p2m_data_o  = dma_read_mode ? pr_mem[pr_rp] : 32'd0;
assign p2m_dreq_o  = dma_read_ready;
wire pr_take_half = dma_read_mode && mw_cnt == 0 && spudreq && !spudack &&
                    !pr_draining && (pr_count < 5'd16) && st == S_IDLE && !cfg_stb_i;
wire pr_pop = p2m_valid_o && p2m_accept_i;

always @(posedge clk1x) begin
	spudack <= 1'b0;
	if (reset) begin
		mw_cnt   <= 0;
		pr_half <= 1'b0;
		pr_wp <= 0; pr_rp <= 0; pr_count <= 0; pr_draining <= 1'b0;
	end else begin
		// write path: transfer each half on a registered SPUDACK pulse; no CPU overlap
		if (m2p_valid_i && mw_start) begin
			mw_data <= m2p_data_i;
			mw_cnt  <= 2'd2;
		end else if (mw_cnt != 0 && dma_write_mode && spudreq && !spudack && st == S_IDLE && !cfg_stb_i) begin
			spudack <= 1'b1;                       // dataIn = dma_half in the SPUDACK cycle
		end
		if (dma_write_mode && spudack && mw_cnt != 0) mw_cnt <= mw_cnt - 1'd1;
		// Mode change cancels the private staging word. The upstream word is
		// still unacknowledged, so this is not an implicit DMA completion.
		else if (mw_cnt != 0 && !dma_write_mode) mw_cnt <= 0;

		// Fill a complete read block before allowing DMA to take the bus.
		// Filling and draining are mutually exclusive, so no count update races.
		if (!dma_read_mode) begin
			pr_half <= 1'b0;
			pr_wp <= 0; pr_rp <= 0; pr_count <= 0; pr_draining <= 1'b0;
		end else if (pr_take_half) begin
			if (!pr_half) begin
				pr_lo <= spu_dout;
				pr_half <= 1'b1;
			end else begin
				pr_mem[pr_wp] <= {spu_dout, pr_lo};
				pr_wp <= pr_wp + 1'd1;
				pr_count <= pr_count + 1'd1;
				pr_half <= 1'b0;
				if (pr_count == 5'd15) pr_draining <= 1'b1;
			end
			spudack <= 1'b1;
		end else if (pr_pop) begin
			pr_rp <= pr_rp + 1'd1;
			pr_count <= pr_count - 1'd1;
			if (pr_count == 5'd1) pr_draining <= 1'b0;
		end
	end
end

endmodule
