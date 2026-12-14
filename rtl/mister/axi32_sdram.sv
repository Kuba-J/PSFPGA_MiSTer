// ---------------------------------------------------------------------------------------------
// axi32_sdram : PS1 main RAM (2MB) in the second SDRAM module (MiSTer dual SDRAM), accessed
//               directly word by word like PSX_MiSTer does, without the L2 cache.
//
// AXI4 slave, 32 bit, INCR bursts up to 16 beats (CPU data: single words, CPU instruction cache:
// 8 word lines, DMA: up to 8 word bursts, always inside one 1KB SDRAM row). One transaction at a
// time on the SDRAM, in order (every main RAM access of CPU / I-cache / DMA goes through here, so RAM
// is always coherent); two request slots so a posted write does not hold up the bus.
//   * read : ACTIVE, 2 x beats READ commands on consecutive clk3x clocks; every word is handed to the AXI side as soon as both halves are in (a single
//            word read: data on the AXI side 4 clk1x after the AR handshake; a PS1 RAM read is ~5-6).
//   * write: the AXI side collects the beats, answers BRESP at once (posted, like the PS1 write
//            buffer), the SDRAM side writes them. Two slots: the next request waits only when both
//            are busy; a read queued behind a write is executed after it.
//            Byte enables: MiSTer SDRAM modules wire DQML/DQMH to A11/A12, so the byte mask goes on
//            A[12:11] of the WRITE command.
//   * SDRAM: x16, CAS 2, burst length 1, same pin handling / read sampling as sdram_spu.sv.
//            Address: w = byte address >> 1,
//            column = w[8:0], bank = w[10:9], row = w[19:11].
//   * row close: explicit PRECHARGE (no auto precharge), not before ACTIVE + 5 clocks
//            (tRAS 42 ns) and WRITE + 2 (tWR); next ACTIVE 3 clocks later (tRP).
//   * refresh: 8192 per 64 ms, between transactions; an owed refresh has priority over the
//            next request (PSX_MiSTer sdram.sv), so the refresh rate holds under continuous traffic.
//   * clocks: AXI side clk1x, SDRAM side clk3x (same PLL). Request = toggle per slot, used by clk3x
//            on the 2nd clk3x edge after the clk1x edge (phase detector as sdram_spu.sv, PSFPGA.sdc
//            clk1x->clk3x multicycle 2) or later through 2 flops. Read words are written to rbuf
//            together with the word count; the AXI side reads both (timed clk3x -> clk1x paths); the
//            word completed in the clk3x cycle that ends on a clk1x edge is taken directly from the
//            SDRAM input register (bypass). tag = {slot, request toggle} of the read the count
//            belongs to.
// License: GPLv2
// ---------------------------------------------------------------------------------------------
module axi32_sdram
(
	input             clk_axi,
	input             rst_axi,

	input             axi_awvalid_i,
	input      [31:0] axi_awaddr_i,
	input       [3:0] axi_awid_i,
	input       [7:0] axi_awlen_i,
	input             axi_wvalid_i,
	input      [31:0] axi_wdata_i,
	input       [3:0] axi_wstrb_i,
	input             axi_wlast_i,
	input             axi_bready_i,
	input             axi_arvalid_i,
	input      [31:0] axi_araddr_i,
	input       [3:0] axi_arid_i,
	input       [7:0] axi_arlen_i,
	input             axi_rready_i,

	output            axi_awready_o,
	output            axi_wready_o,
	output reg        axi_bvalid_o,
	output reg  [3:0] axi_bid_o,
	output            axi_arready_o,
	output            axi_rvalid_o,
	output     [31:0] axi_rdata_o,
	output reg  [3:0] axi_rid_o,
	output            axi_rlast_o,

	// SDRAM (clk3x)
	input             clk3x,
	input             clear_req,
	output reg        clear_ack = 0,
	input             sd_en,          // module present; 0: DQ and clock never driven
	inout      [15:0] SDRAM_DQ,
	output reg [12:0] SDRAM_A,
	output reg  [1:0] SDRAM_BA,
	output            SDRAM_nCS,
	output            SDRAM_nWE,
	output            SDRAM_nRAS,
	output            SDRAM_nCAS,
	output            SDRAM_CLK
);

reg [2:0] clear_req_sync = 0;
always @(posedge clk3x) clear_req_sync <= {clear_req_sync[1:0], clear_req};
reg clear_active = 0;
localparam C_IDLE = 3'd0, C_RCD = 3'd1, C_WRITE = 3'd2,
           C_TAIL = 3'd3, C_FINISH = 3'd4;
reg [2:0] clear_phase = C_IDLE;
reg [19:0] clear_addr = 0;
reg [1:0] clear_wr_wait = 0;

// ================================================================== AXI side (clk_axi)
// Two request slots, used in turn and executed by the SDRAM side in the same order (so a read always
// sees the writes accepted before it). A write is answered (BVALID) as soon as its data is in a slot,
// the CPU / DMA can go on while the SDRAM side writes it (like the PS1 write buffer); the next request
// only waits when both slots are busy.
localparam S_IDLE = 2'd0, S_WDATA = 2'd1, S_RDATA = 2'd2, S_RDRAIN = 2'd3;
reg  [1:0] state = S_IDLE;

reg  [1:0] req_t = 2'b00;      // per slot request toggle
wire [1:0] ack_t;              // clk3x: per slot done toggle
reg        wp = 1'b0;          // slot for the next request
// Slot descriptors as registers (ramstyle logic). The write data buffer (wmem) and the read
// buffer (rmem) are MLAB memories with unregistered read: written in one clock domain, read in
// the other. The slot protocol never reads an entry in the clock it is written (a slot is handed
// over by req_t / ack_t, a read word only after rcount covers it), so the read-during-write result
// is don't care (no_rw_check) and the memories behave as the former register arrays.
(* ramstyle = "logic" *) reg [20:0] s_addr [0:1];
(* ramstyle = "logic" *) reg  [3:0] s_n    [0:1];       // beats - 1
(* ramstyle = "logic" *) reg        s_wr   [0:1];
(* ramstyle = "MLAB, no_rw_check" *) reg [35:0] wmem [0:31];   // {slot, beat}: {wstrb, wdata}
reg  [3:0] widx;
// Write metadata travels with the existing slot payload/toggle. Zero means
// no byte enabled; 1..32 is the number of halfwords through the last enabled one.
(* ramstyle = "logic" *) reg [5:0] s_hwcount [0:1];

wire [1:0] rtag;               // clk3x: {slot, toggle} of the read the count belongs to
wire [4:0] rcount;             // clk3x: read words available
wire [31:0] rword;             // clk3x rbuf[ridx]
reg  [4:0] ridx;
reg        rd_slot;
reg  [3:0] ax_rn;

reg        rvalid_q = 0, rlast_q;
reg [31:0] rdata_q;

reg  [1:0] ack_q = 2'b00;
always @(posedge clk_axi) ack_q <= ack_t;
wire slot_free = (req_t[wp] == ack_q[wp]);
wire take      = !rst_axi & (state == S_IDLE) & slot_free & (~axi_bvalid_o | axi_bready_i);

assign axi_awready_o = take;
assign axi_wready_o  = !rst_axi & ((state == S_WDATA) | (take & axi_awvalid_i));          // in S_IDLE only together with its AW (ram_split)
assign axi_arready_o = take & ~axi_awvalid_i;
assign axi_rvalid_o  = rvalid_q;
assign axi_rdata_o   = rdata_q;
assign axi_rlast_o   = rlast_q;

// read data: registered in clk1x (only a 16:1 word mux on the clk3x -> clk1x path)
wire rd_mine  = (state == S_RDATA) && (rtag == {rd_slot, req_t[rd_slot]}) && (!rvalid_q || axi_rready_i);
wire can_load = rd_mine && (rcount > ridx);
// bypass: the word whose upper half is in the SDRAM input register right now (clk3x cycle that
// ends on this clk1x edge) is taken directly, one clk1x earlier than through rbuf / rcount
wire        byp_v;             // clk3x: dq_reg holds the upper half of word byp_w, lo_half the lower
wire  [3:0] byp_w;
wire [31:0] byp_d;
wire can_byp  = rd_mine && byp_v && (byp_w == ridx[3:0]) && !ridx[4];

// write data buffer: one write port (first beat with the AW handshake, the others in S_WDATA)
wire       wm_we = !rst_axi && axi_wvalid_i && ((take && axi_awvalid_i) || (state == S_WDATA));
wire [4:0] wm_wa = {wp, (state == S_WDATA) ? widx : 4'd0};
always @(posedge clk_axi) if (wm_we) wmem[wm_wa] <= {axi_wstrb_i, axi_wdata_i};

always @(posedge clk_axi) begin
	if (rst_axi) begin
		state        <= S_IDLE;
		axi_bvalid_o <= 1'b0;
		rvalid_q     <= 1'b0;
		// req_t / wp are not reset: the clk3x side may still finish a transaction (it ignores reset)
	end else begin
		if (rvalid_q && axi_rready_i) rvalid_q <= 1'b0;
		if (axi_bvalid_o && axi_bready_i) axi_bvalid_o <= 1'b0;
		case (state)
			S_IDLE: begin
				if (take && axi_awvalid_i) begin
					s_addr[wp] <= axi_awaddr_i[20:0];
					s_n[wp]    <= axi_awlen_i[3:0];
					s_wr[wp]   <= 1'b1;
					s_hwcount[wp] <= axi_wvalid_i ?
					    ((|axi_wstrb_i[3:2]) ? 6'd2 : (|axi_wstrb_i[1:0]) ? 6'd1 : 6'd0) : 6'd0;
					axi_bid_o  <= axi_awid_i;
					if (axi_wvalid_i && axi_wlast_i) begin        // single beat write in one clock
						req_t[wp]    <= ~req_t[wp];
						wp           <= ~wp;
						axi_bvalid_o <= 1'b1;
					end else begin
						widx  <= axi_wvalid_i ? 4'd1 : 4'd0;
						state <= S_WDATA;
					end
				end else if (take && axi_arvalid_i) begin
					s_addr[wp] <= axi_araddr_i[20:0];
					s_n[wp]    <= axi_arlen_i[3:0];
					s_wr[wp]   <= 1'b0;
					ax_rn      <= axi_arlen_i[3:0];
					axi_rid_o  <= axi_arid_i;
					rd_slot    <= wp;
					ridx       <= 5'd0;
					req_t[wp]  <= ~req_t[wp];
					wp         <= ~wp;
					state      <= S_RDATA;
				end
			end
			S_WDATA: if (axi_wvalid_i) begin
				// Accepted beats are in order; an all-zero strobe leaves the last
				// enabled halfword unchanged. Include the final beat before publishing.
				if (|axi_wstrb_i[3:2]) s_hwcount[wp] <= {1'b0, widx, 1'b0} + 6'd2;
				else if (|axi_wstrb_i[1:0]) s_hwcount[wp] <= {1'b0, widx, 1'b0} + 6'd1;
				widx             <= widx + 1'd1;
				if (axi_wlast_i) begin
					req_t[wp]    <= ~req_t[wp];
					wp           <= ~wp;
					axi_bvalid_o <= 1'b1;                  // posted write
					state        <= S_IDLE;
				end
			end
			S_RDATA: if (can_byp || can_load) begin
				rdata_q  <= can_byp ? byp_d : rword;
				rlast_q  <= (ridx[3:0] == ax_rn);
				rvalid_q <= 1'b1;
				ridx     <= ridx + 1'd1;
				if (ridx[3:0] == ax_rn) state <= S_RDRAIN;
			end
			S_RDRAIN: if (!rvalid_q || axi_rready_i) state <= S_IDLE;
			default: state <= S_IDLE;
		endcase
	end
end

// ================================================================== SDRAM side (clk3x)
localparam [2:0] CMD_NOP       = 3'b111;
localparam [2:0] CMD_ACTIVE    = 3'b011;
localparam [2:0] CMD_READ      = 3'b101;
localparam [2:0] CMD_WRITE     = 3'b100;
localparam [2:0] CMD_PRECHARGE = 3'b010;
localparam [2:0] CMD_REFRESH   = 3'b001;
localparam [2:0] CMD_LOADMODE  = 3'b000;
localparam [12:0] MODE = {3'b000, 1'b1, 2'b00, 3'd2, 1'b0, 3'b000};   // BL1, CAS 2, single write

reg  [2:0] command = CMD_NOP;
assign SDRAM_nCS  = 1'b0;
assign SDRAM_nRAS = command[2];
assign SDRAM_nCAS = command[1];
assign SDRAM_nWE  = command[0];

reg [15:0] dq_out;
reg        dq_oe = 0;
assign SDRAM_DQ = dq_oe ? dq_out : 16'hZZZZ;

reg [15:0] dq_reg;
`ifdef SIM_SDRAM_MODEL
wire [15:0] model_dq;
wire        model_oe;
sdram_model #(.ROWBITS(9)) u_model
(
	.clk(~clk3x), .cmd(command), .ba(SDRAM_BA), .a(SDRAM_A),
	.dq_in(dq_out), .dq_out(model_dq), .dq_oe(model_oe)
);
always @(posedge clk3x) dq_reg <= model_oe ? model_dq : 16'hXXXX;
`else
always @(posedge clk3x) dq_reg <= SDRAM_DQ;
`endif

reg  [1:0] t_s1 = 0, t_s2 = 0, seen = 0;
always @(posedge clk3x) begin t_s1 <= req_t; t_s2 <= t_s1; end

(* preserve *) reg t1 = 0;
always @(posedge clk_axi) t1 <= ~t1;
(* preserve *) reg t1_d = 0;
(* preserve *) reg t1_dd = 0;
always @(posedge clk3x) begin t1_d <= t1; t1_dd <= t1_d; end
wire sample = t1_d ^ t1_dd;
reg        rp = 1'b0;           // next slot to execute
reg        cur = 1'b0;          // slot being executed

reg  [1:0] ack_r = 0;
assign     ack_t = ack_r;
reg  [4:0] rcount_r = 0;
reg  [1:0] rtag_r = 0;
assign     rcount = rcount_r;
assign     rtag   = rtag_r;
(* ramstyle = "MLAB, no_rw_check" *) reg [31:0] rmem [0:15];
// Retiming of the buffered (not bypassed) read path. clk_axi and
// clk3x have aligned rising edges. At the final falling clk3x edge
// before an AXI rising edge, rbuf, its count and ridx still correspond
// to the same word that the old direct mux would deliver. Capture the
// selected word here; do not change the SDRAM capture or word count.
// TimeQuest now checks the half-period paths to/from this register
// instead of the original same-edge rbuf -> rdata_q hold path.
reg [31:0] rword_hold;
always @(negedge clk3x) rword_hold <= rmem[ridx[3:0]];
assign rword = rword_hold;
reg        op_wr;
reg  [5:0] cap;                 // halfwords captured
reg  [3:0] rd_pipe = 0;
reg [15:0] lo_half;
// read buffer write: the word is complete (as the former rbuf write in the capture block)
always @(posedge clk3x) if (rd_pipe[3] && cap[0]) rmem[cap[4:1]] <= {dq_reg, lo_half};
assign     byp_v = rd_pipe[3] & cap[0] & ~op_wr;
assign     byp_w = cap[4:1];
assign     byp_d = {dq_reg, lo_half};

reg        init_done = 0;
reg [14:0] init_cnt  = 0;
reg  [9:0] ref_timer = 0;
reg  [3:0] ref_owed  = 0;
reg  [3:0] busy      = 0;
localparam P_IDLE = 3'd0, P_RCD = 3'd1, P_RD = 3'd2, P_RDTAIL = 3'd3, P_WR = 3'd4, P_WRTAIL = 3'd5;
reg  [3:0] ras = 0;              // clocks since ACTIVE (tRAS)
reg  [1:0] wrc = 0;              // clocks since the last WRITE (tWR)
reg        pre_done;
reg  [2:0] phase     = P_IDLE;
reg  [5:0] col;                 // halfword index 0..31
reg  [5:0] ncol;                // halfwords to write (write) / to read (read)
reg  [5:0] rd_n;                // halfwords to read
reg        tdone = 0;

wire [19:0] wadr = {s_addr[cur][20:2], 1'b0};    // word aligned (byte / halfword accesses: whole word, lanes by wstrb / the reader)
wire [19:0] nadr = {s_addr[rp][20:2], 1'b0};
// Metadata is stable from publication of req_t until ack and slot reuse.
wire [5:0] write_hwcount = s_hwcount[rp];

wire [3:0] beat_c = col[4:1];
wire [35:0] wm_q  = wmem[{cur, beat_c}];
wire [1:0] hstb   = col[0] ? wm_q[35:34] : wm_q[33:32];
wire [15:0] hnew  = col[0] ? wm_q[31:16] : wm_q[15:0];

always @(posedge clk3x) begin
	command <= CMD_NOP;
	dq_oe   <= 1'b0;

	if (ref_timer == 10'd780) begin
		ref_timer <= 0;
		if (ref_owed != 4'hF) ref_owed <= ref_owed + 1'd1;
	end else ref_timer <= ref_timer + 1'd1;

	if (busy != 0) busy <= busy - 1'd1;
	if (ras != 4'hF) ras <= ras + 1'd1;
	if (wrc != 2'd3) wrc <= wrc + 1'd1;

	// read capture (dq_reg = pins sampled 3 clocks after READ, as sdram_spu.sv); word and word count
	// are written on the same clk3x edge (both registers, read by the clk1x side one clk3x later at
	// the earliest = normal clk3x -> clk1x timing)
	rd_pipe <= {rd_pipe[2:0], 1'b0};
	if (rd_pipe[3]) begin
		if (!cap[0]) lo_half <= dq_reg;
		else begin
			rcount_r       <= cap[5:1] + 1'd1;
		end
		cap <= cap + 1'd1;
	end

	if (tdone) begin
		ack_r[cur] <= ~ack_r[cur];
		tdone      <= 1'b0;
	end

	if (!init_done) begin
		init_cnt <= init_cnt + 1'd1;
		case (init_cnt)
			15'd10500: begin command <= CMD_PRECHARGE; SDRAM_A <= 13'h0400; end
			15'd10510, 15'd10520, 15'd10530, 15'd10540,
			15'd10550, 15'd10560, 15'd10570, 15'd10580: command <= CMD_REFRESH;
			15'd10590: begin command <= CMD_LOADMODE; SDRAM_BA <= 2'b00; SDRAM_A <= MODE; end
			15'd10600: init_done <= 1'b1;
			default: ;
		endcase
	end else if (clear_active) begin
		case (clear_phase)
			C_IDLE: if (busy == 0) begin
				if (ref_owed != 0) begin
					command <= CMD_REFRESH;
					busy <= 4'd7;
					if (ref_timer != 10'd780) ref_owed <= ref_owed - 1'd1;
					else ref_owed <= ref_owed;
				end else begin
					command <= CMD_ACTIVE;
					SDRAM_BA <= clear_addr[10:9];
					SDRAM_A <= {4'd0, clear_addr[19:11]};
					clear_phase <= C_RCD;
				end
			end
			C_RCD: clear_phase <= C_WRITE;
			C_WRITE: begin
				command <= CMD_WRITE;
				SDRAM_BA <= clear_addr[10:9];
				SDRAM_A <= {4'b0000, clear_addr[8:0]};
				dq_out <= 16'd0;
				dq_oe <= 1'b1;
				if (&clear_addr[8:0]) begin
					clear_wr_wait <= 0;
					clear_phase <= C_TAIL;
				end else clear_addr <= clear_addr + 1'd1;
			end
			C_TAIL: begin
				clear_wr_wait <= clear_wr_wait + 1'd1;
				if (clear_wr_wait == 2'd1) begin
					command <= CMD_PRECHARGE;
					SDRAM_A <= 13'd0;
					SDRAM_BA <= clear_addr[10:9];
					busy <= 4'd2;
					if (&clear_addr) clear_phase <= C_FINISH;
					else begin
						clear_addr <= clear_addr + 1'd1;
						clear_phase <= C_IDLE;
					end
				end
			end
			C_FINISH: if (busy == 0) begin
				clear_ack <= clear_req_sync[2];
				clear_active <= 1'b0;
			end
			default: clear_phase <= C_IDLE;
		endcase
	end else begin
		case (phase)
			P_IDLE: if (busy == 0 && !tdone) begin
				if (ref_owed != 0) begin
					command  <= CMD_REFRESH;
					busy     <= 4'd7;
					ref_owed <= ref_owed - 1'd1;
				end else if (sd_en && (clear_req_sync[2] != clear_ack) &&
				             (t_s2 == seen) && (ack_r == seen) &&
				             !(sample && (req_t != seen))) begin
					clear_addr <= 20'd0;
					clear_wr_wait <= 2'd0;
					clear_phase <= C_IDLE;
					clear_active <= 1'b1;
				end else if ((t_s2[rp] != seen[rp]) || (sample && (req_t[rp] != seen[rp]))) begin
					seen[rp] <= ~seen[rp];
					cur      <= rp;
					rp       <= ~rp;
					op_wr    <= s_wr[rp];
					col      <= 6'd0;
					ncol     <= s_wr[rp] ? write_hwcount : ({1'b0, s_n[rp], 1'b1} + 6'd1);
					rd_n     <= {1'b0, s_n[rp], 1'b1} + 6'd1;
					// tag + count restart on every transaction (also writes: a slot is reused with the
					// same toggle value two transactions later)
					rtag_r   <= {rp, ~seen[rp]};
					rcount_r <= 5'd0;
					cap      <= 6'd0;
					if (s_wr[rp] && (write_hwcount == 6'd0)) tdone <= 1'b1;        // nothing to write
					else begin
						command  <= CMD_ACTIVE;
						SDRAM_BA <= nadr[10:9];
						SDRAM_A  <= {4'd0, nadr[19:11]};
						ras      <= 4'd0;
						pre_done <= 1'b0;
						phase    <= P_RCD;
					end
				end
			end
			P_RCD: phase <= op_wr ? P_WR : P_RD;     // column command 2 clocks after ACTIVE (tRCD)
			P_RD: begin
				// READs on consecutive clocks, no auto precharge (the row is closed by an explicit
				// PRECHARGE once tRAS is met, see P_RDTAIL)
				SDRAM_BA   <= wadr[10:9];
				SDRAM_A    <= {2'b00, 1'b0, 1'b0, wadr[8:0] + {3'd0, col}};
				command    <= CMD_READ;
				rd_pipe[0] <= 1'b1;
				col        <= col + 1'd1;
				if (col == rd_n - 1'd1) phase <= P_RDTAIL;
			end
			P_RDTAIL: begin
				if (!pre_done && ras >= 4'd4) begin
					command  <= CMD_PRECHARGE;
					SDRAM_BA <= wadr[10:9];
					SDRAM_A  <= 13'h0000;               // A10 = 0: this bank only
					pre_done <= 1'b1;
					busy     <= 4'd2;                   // tRP: next ACTIVE 3 clocks after PRECHARGE
				end
				if ((pre_done || (ras >= 4'd4)) && cap == rd_n) begin
					phase <= P_IDLE;
					tdone <= 1'b1;
				end
			end
			P_WR: begin
				SDRAM_BA <= wadr[10:9];
				// byte mask on A[12:11] (= DQMH/DQML), no auto precharge (P_WRTAIL)
				SDRAM_A  <= {~hstb[1], ~hstb[0], 1'b0, 1'b0, wadr[8:0] + {3'd0, col}};
				command  <= CMD_WRITE;
				dq_out   <= hnew;
				dq_oe    <= sd_en;
				wrc      <= 2'd0;
				col      <= col + 1'd1;
				if (col == ncol - 1'd1) phase <= P_WRTAIL;
			end
			P_WRTAIL: begin
				// PRECHARGE after tRAS (ACTIVE + 5) and tWR (last WRITE + 2)
				if (ras >= 4'd4 && wrc >= 2'd1) begin
					command  <= CMD_PRECHARGE;
					SDRAM_BA <= wadr[10:9];
					SDRAM_A  <= 13'h0000;
					busy     <= 4'd2;
					phase    <= P_IDLE;
					tdone    <= 1'b1;
				end
			end
			default: phase <= P_IDLE;
		endcase
	end
end

// ----------------------------------------------------------------- SDRAM clock (inverted)
altddio_out
#(
	.extend_oe_disable("OFF"),
	.intended_device_family("Cyclone V"),
	.invert_output("OFF"),
	.lpm_hint("UNUSED"),
	.lpm_type("altddio_out"),
	.oe_reg("UNREGISTERED"),
	.power_up_high("OFF"),
	.width(1)
)
sdramclk_ddr
(
	.datain_h(1'b0),
	.datain_l(1'b1),
	.outclock(clk3x),
	.dataout(SDRAM_CLK),
	.aclr(1'b0),
	.aset(1'b0),
	.oe(sd_en),
	.outclocken(1'b1),
	.sclr(1'b0),
	.sset(1'b0)
);

endmodule
