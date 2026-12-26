// ---------------------------------------------------------------------------------------------
// sdram_shared : one MiSTer SDRAM module for both the PS1 main RAM (CPU / I-cache / DMA, AXI4)
//                and the Laxer3a SPU sound RAM (fixed latency), so the second SDRAM module is
//                not needed.
//
// The two users are kept in separate banks and their commands are interleaved on the one command
// bus. The SPU keeps exactly the timing of sdram_spu.sv; the CPU side works like axi32_sdram.sv
// (same AXI side, same read path to clk1x) and uses the command slots the SPU leaves free.
//
//   * SPU : bank 0, row = adr[17:9], column = adr[8:0] (512 KB). The request is taken on the
//           sampling clk3x edge (2nd clk3x edge after the clk1x edge of the request) into registers,
//           ACTIVE 2 edges later + READ 2 clocks later (WRITE 3 clocks later, 4 if the CPU issued
//           a READ on the edge before the ACTIVE), with auto precharge. The SPU always gets the
//           command bus on its edges, so its reads are never delayed (data at the 3rd clk1x edge,
//           as SPU_RAM.v; in the read queue 2 clk3x before it is used, sdram_spu.sv: 4).
//   * CPU : banks 1..3, bank from w[10:9], column = w[8:0] (w = byte address >> 1, 2 MB). Each bank
//           keeps its row open after an access (an access to it goes straight to READ / WRITE); it is
//           closed by an explicit PRECHARGE for another row of that bank and before a refresh. A single
//           word write hands its request slot back when it is taken (as axi32_sdram.sv). CPU commands wait:
//             - on the SPU command edges, and on the edges where their data would meet the SPU
//               READ data / WRITE data on DQ (rules at cpu_rd_ok / cpu_wr_ok),
//             - CPU ACTIVE never on the edge before a possible SPU ACTIVE (tRRD).
//   * Refresh: 8192 / 64 ms. Only while the SPU does not use the RAM: in the idle window after the
//           sample output (spu_idle_win, the last voices of the reverb pass have no RAM access) or
//           while the SPU is held in reset. A new CPU transaction is not started while a refresh
//           is owed in that window, the CPU row is closed first.
//   * Pins: inverted SDRAM clock through DDIO, DQM on A[12:11], data sampled 3 clocks after
//           READ, as sdram_spu.sv / axi32_sdram.sv.
// License: GPLv2
// ---------------------------------------------------------------------------------------------
module sdram_shared
(
	input             clk_axi,         // clk1x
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

	// SPU side (clk1x domain = clk_axi)
	input             spu_reset,        // SPU held in reset (refresh allowed any time)
	input             clear_req,        // toggle: zero the whole main RAM (CPU bank), as axi32_sdram.sv
	output reg        clear_ack = 0,    // = clear_req when done
	input      [17:0] spu_adr,
	input             spu_rd,
	input             spu_wr,
	input      [15:0] spu_wdata,
	output reg [15:0] spu_rdata,
	input             spu_idle_win,     // SPU does not access the RAM for a while (refresh window)

	// SDRAM (clk3x)
	input             clk3x,
	inout      [15:0] SDRAM_DQ,
	output reg [12:0] SDRAM_A,
	output            SDRAM_DQML,
	output            SDRAM_DQMH,
	output reg  [1:0] SDRAM_BA,
	output            SDRAM_nCS,
	output            SDRAM_nWE,
	output            SDRAM_nRAS,
	output            SDRAM_nCAS,
	output            SDRAM_CKE,
	output            SDRAM_CLK
);

// ================================================================== AXI side (clk_axi)
// Two request slots, used in turn and executed by the SDRAM side in the same order (so a read always
// sees the writes accepted before it). A write is answered (BVALID) as soon as its data is in a slot,
// the CPU / DMA can go on while the SDRAM side writes it (like the PS1 write buffer); the next request
// only waits when both slots are busy.
localparam S_IDLE = 2'd0, S_WDATA = 2'd1, S_RDATA = 2'd2, S_RDRAIN = 2'd3;
reg  [1:0] state = S_IDLE;

reg  [1:0] req_t = 2'b00;      // per slot request toggle
reg        wl_pend = 1'b0;     // write taken during a read, data still to come
reg        wl_slot;
wire [1:0] ack_t;              // clk3x: per slot done toggle
reg        wp = 1'b0;          // slot for the next request
// All buffers as registers (ramstyle logic): they are written in one clock domain and read
// combinationally in the other; an inferred RAM block could add a read register / mixed-clock
// read-during-write behaviour that the simulation does not have.
(* ramstyle = "logic" *) reg [20:0] s_addr [0:1];
(* ramstyle = "logic" *) reg  [3:0] s_n    [0:1];       // beats - 1
(* ramstyle = "logic" *) reg        s_wr   [0:1];
// Buffer sizes follow the masters of main RAM: writes at most 4 beats (DMA bridge, CPU data: 1),
// reads at most 8 beats (DMA: 8, I-cache refill: 4, CPU data: 1). Larger bursts are not supported.
// written on clk_axi, read on clk3x after the request toggle
(* ramstyle = "MLAB, no_rw_check" *) reg [31:0] wbuf   [0:7];       // {slot, beat[1:0]}
(* ramstyle = "MLAB, no_rw_check" *) reg  [3:0] wstb   [0:7];
reg  [3:0] widx;
// Write metadata travels with the existing slot payload/toggle. Zero means
// no byte enabled; 1..32 is the number of halfwords through the last enabled one.
(* ramstyle = "logic" *) reg [5:0] s_hwcount [0:1];

wire [1:0] rtag;               // clk3x: read toggle per slot
wire [9:0] rcount;             // clk3x: words ready per slot
wire [31:0] rword;             // clk3x rbuf[ridx]
reg  [4:0] ridx;
reg        rd_slot;
reg  [3:0] ax_rn;
// a second read can wait in the other slot
reg        nx_pend = 1'b0;
reg        nx_slot;
reg  [3:0] nx_rn;
reg  [3:0] nx_id;
reg  [3:0] cur_id;              // id of the read being handed over

reg        rvalid_q = 0, rlast_q;
reg [31:0] rdata_q;

reg  [1:0] ack_q = 2'b00;
always @(posedge clk_axi) ack_q <= ack_t;
// do not reuse a read slot until all its words are out
wire slot_free = (req_t[wp] == ack_q[wp]) && !((state == S_RDATA) && (rd_slot == wp));
wire take      = !rst_axi & (state == S_IDLE) & !nx_pend & !wl_pend & slot_free & (~axi_bvalid_o | axi_bready_i);
wire take_rd2  = !rst_axi & ((state == S_RDATA) | (state == S_RDRAIN)) & !nx_pend & !wl_pend & slot_free & ~axi_awvalid_i;
// a CPU write can be taken during a read, order is kept
wire take_wr1  = !rst_axi & ((state == S_RDATA) | (state == S_RDRAIN)) & !nx_pend & !wl_pend & slot_free &
                 (~axi_bvalid_o | axi_bready_i) & axi_awvalid_i & (axi_awlen_i[3:0] == 4'd0);

assign axi_awready_o = take | take_wr1;
assign axi_wready_o  = !rst_axi & ((state == S_WDATA) | (take & axi_awvalid_i) | take_wr1 | wl_pend);   // in S_IDLE only together with its AW (ram_split)
assign axi_arready_o = (take & ~axi_awvalid_i) | take_rd2;
assign axi_rvalid_o  = rvalid_q;
assign axi_rdata_o   = rdata_q;
assign axi_rlast_o   = rlast_q;

// read data: registered in clk1x (only a 16:1 word mux on the clk3x -> clk1x path)
wire [4:0] rcount_cur = rd_slot ? rcount[9:5] : rcount[4:0];
wire rd_mine  = (state == S_RDATA) && (rtag[rd_slot] == req_t[rd_slot]) && (!rvalid_q || axi_rready_i);
wire can_load = rd_mine && (rcount_cur > ridx);
// bypass: the word whose upper half is in the SDRAM input register right now (clk3x cycle that
// ends on this clk1x edge) is taken directly, one clk1x earlier than through rbuf / rcount
wire        byp_v;             // clk3x: dq_reg holds the upper half of word byp_w, lo_half the lower
wire  [3:0] byp_w;
wire [31:0] byp_d;
wire        byp_s;             // clk3x: slot being read
wire can_byp  = rd_mine && byp_v && (byp_s == rd_slot) && (byp_w == ridx[3:0]) && !ridx[4];

// write word taken now
wire       wb_we = axi_wvalid_i & axi_wready_o;
wire [2:0] wb_wa = (state == S_WDATA) ? {wp, widx[1:0]} : wl_pend ? {wl_slot, 2'd0} : {wp, 2'd0};
always @(posedge clk_axi) if (wb_we) begin
	wbuf[wb_wa] <= axi_wdata_i;
	wstb[wb_wa] <= axi_wstrb_i;
end

always @(posedge clk_axi) begin
	if (rst_axi) begin
		state        <= S_IDLE;
		axi_bvalid_o <= 1'b0;
		rvalid_q     <= 1'b0;
		// req_t / wp are not reset: the clk3x side may still finish a transaction (it ignores reset)
	end else begin
		if (rvalid_q && axi_rready_i) rvalid_q <= 1'b0;
		if (axi_bvalid_o && axi_bready_i) axi_bvalid_o <= 1'b0;
		if (take_wr1) begin
			s_addr[wp]    <= axi_awaddr_i[20:0];
			s_n[wp]       <= 4'd0;
			s_wr[wp]      <= 1'b1;
			axi_bid_o     <= axi_awid_i;
			wp            <= ~wp;
			if (axi_wvalid_i) begin
				s_hwcount[wp]    <= (|axi_wstrb_i[3:2]) ? 6'd2 : (|axi_wstrb_i[1:0]) ? 6'd1 : 6'd0;
				req_t[wp]        <= ~req_t[wp];
				axi_bvalid_o     <= 1'b1;
			end else begin
				wl_pend <= 1'b1;
				wl_slot <= wp;
			end
		end
		if (wl_pend && axi_wvalid_i) begin
			s_hwcount[wl_slot]    <= (|axi_wstrb_i[3:2]) ? 6'd2 : (|axi_wstrb_i[1:0]) ? 6'd1 : 6'd0;
			req_t[wl_slot]        <= ~req_t[wl_slot];
			axi_bvalid_o          <= 1'b1;
			wl_pend               <= 1'b0;
		end
		if (take_rd2 && axi_arvalid_i) begin
			s_addr[wp] <= axi_araddr_i[20:0];
			s_n[wp]    <= axi_arlen_i[3:0];
			s_wr[wp]   <= 1'b0;
			req_t[wp]  <= ~req_t[wp];
			wp         <= ~wp;
			nx_pend    <= 1'b1;
			nx_slot    <= wp;
			nx_rn      <= axi_arlen_i[3:0];
			nx_id      <= axi_arid_i;
		end
		case (state)
			S_IDLE: begin
				if (nx_pend) begin
					rd_slot   <= nx_slot;
					ax_rn     <= nx_rn;
					cur_id    <= nx_id;
					ridx      <= 5'd0;
					nx_pend   <= 1'b0;
					state     <= S_RDATA;
				end else if (take && axi_awvalid_i) begin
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
					cur_id     <= axi_arid_i;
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
				axi_rid_o <= cur_id;
				ridx     <= ridx + 1'd1;
				if (ridx[3:0] == ax_rn) begin
					if (nx_pend) begin            // go straight on with the waiting read
						rd_slot <= nx_slot;
						ax_rn   <= nx_rn;
						cur_id  <= nx_id;
						ridx    <= 5'd0;
						nx_pend <= 1'b0;
					end else state <= S_RDRAIN;
				end
			end
			S_RDRAIN: if (!rvalid_q || axi_rready_i) begin
				if (nx_pend) begin
					rd_slot   <= nx_slot;
					ax_rn     <= nx_rn;
					cur_id    <= nx_id;
					ridx      <= 5'd0;
					nx_pend   <= 1'b0;
					state     <= S_RDATA;
				end else state <= S_IDLE;
			end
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

// SDRAM_A, SDRAM_BA, command, dq_out, dq_oe are the pin registers (I/O cells), loaded directly
// by the controller as in axi32_sdram.sv / sdram_spu.sv.
reg  [2:0] command = CMD_NOP;
assign SDRAM_nCS  = 1'b0;
assign SDRAM_nRAS = command[2];
assign SDRAM_nCAS = command[1];
assign SDRAM_nWE  = command[0];
assign SDRAM_CKE  = 1'b1;
assign {SDRAM_DQMH, SDRAM_DQML} = SDRAM_A[12:11];

// No synchronous clear / load on the DQ output and output enable registers (the RAM clear writes a
// constant 0, idle drives oe 0): an I/O cell register cannot use both, Quartus would then leave them in
// the core (176279 "cannot simultaneously use clear and load signals") and the write data reaches the
// pins later and with skew. As sys tcl does for *|SDRAM_* registers.
(* altera_attribute = "-name ALLOW_SYNCH_CTRL_USAGE OFF" *) reg [15:0] dq_out;
(* altera_attribute = "-name ALLOW_SYNCH_CTRL_USAGE OFF" *) reg        dq_oe = 0;
assign SDRAM_DQ = dq_oe ? dq_out : 16'hZZZZ;

reg [15:0] dq_reg;
`ifdef SIM_SDRAM_MODEL
wire [15:0] model_dq;
wire        model_oe;
sdram_model #(.ROWBITS(11)) u_model
(
	.clk(~clk3x), .cmd(command), .ba(SDRAM_BA), .a(SDRAM_A),
	.dq_in(dq_out), .dq_out(model_dq), .dq_oe(model_oe)
);
always @(posedge clk3x) dq_reg <= model_oe ? model_dq : 16'hXXXX;
`else
always @(posedge clk3x) dq_reg <= SDRAM_DQ;
`endif

// ------------------------------------------------------------------ clk1x phase
// preserve: the phase detector must stay exactly t1 -> t1_d -> t1_dd (PSFPGA.sdc constrains
// t1 -> t1_d to ONE clk3x period, the general clk1x -> clk3x multicycle 2 must not apply to it).
(* preserve *) reg t1 = 0;
always @(posedge clk_axi) t1 <= ~t1;
(* preserve *) reg t1_d = 0;
(* preserve *) reg t1_dd = 0;
always @(posedge clk3x) begin t1_d <= t1; t1_dd <= t1_d; end
wire sample = t1_d ^ t1_dd;
reg  sample_d1 = 0, sample_d2 = 0;          // this edge is the 1st / 2nd after a sampling edge
always @(posedge clk3x) begin sample_d1 <= sample; sample_d2 <= sample_d1; end

// CPU request toggles, SPU window / reset (slow signals, two flops)
reg  [1:0] t_s1 = 0, t_s2 = 0, seen = 0;
reg        win_s1 = 0, win_s2 = 0, srst_s1 = 1, srst_s2 = 1;
always @(posedge clk3x) begin
	t_s1 <= req_t; t_s2 <= t_s1;
	win_s1 <= spu_idle_win; win_s2 <= win_s1;
	srst_s1 <= spu_reset;   srst_s2 <= srst_s1;
end
wire ref_window = win_s2 | srst_s2;

// ------------------------------------------------------------------ common state
reg        init_done = 0;
reg [14:0] init_cnt  = 0;
reg  [9:0] ref_timer = 0;
reg  [3:0] ref_owed  = 0;
(* preserve *) reg ref_pending = 0;
reg  [3:0] ref_busy  = 0;          // refresh running (tRFC): no ACTIVE in any bank
reg  [2:0] sk        = 0;          // edges since the last SPU ACTIVE (saturates at 7)
reg        sk_wr     = 0;          // that SPU access is a write
reg  [3:0] sp        = 4'hF;       // edges since the last SPU request was taken (saturates at 15)
reg        sp_wr     = 0;          // that SPU access is a write
reg        cpu_act_s = 0;          // the CPU issued an ACTIVE on the previous edge, a sampling edge

// ------------------------------------------------------------------ SPU (bank 0)
reg [17:0] wq_adr [0:3];
reg [15:0] wq_dat [0:3];
reg  [2:0] wq_wp = 0, wq_rp = 0;
wire       wq_empty = (wq_wp == wq_rp);
wire       wq_full  = ((wq_wp - wq_rp) == 3'd4);

reg [15:0] rq_dat [0:3];
reg  [1:0] rq_wp = 0;               // clk3x
reg  [1:0] rq_rp = 0;               // clk1x

reg  [3:0] spu_busy = 0;            // clocks until the next SPU ACTIVE may be issued (bank 0)
(* preserve *) reg spu_busy_zero = 1;
reg        sop_rd = 0, sop_wr = 0;  // READ / WRITE still to be issued for the current SPU access
reg  [2:0] sop_cd = 0;              // edges until that command (1 = this edge)
reg [17:0] sop_adr;
reg [15:0] sop_dat;
reg  [3:0] srd_pipe = 0;            // SPU data capture timing after READ

// The SPU request is taken on the sampling edge S into go_* registers. ACTIVE on S+1, or on S+2
// when the CPU issued its ACTIVE on S (tRRD); READ always on S+4, WRITE always on S+5. All SDRAM
// pins (and the CPU slot rules) depend only on registers, not on the clk1x request signals.
reg        go_rd = 0, go_wr = 0;    // SPU ACTIVE on this edge
reg [17:0] go_adr;
reg [15:0] go_dat;

wire       spu_free     = spu_busy_zero && !sop_rd && !sop_wr && (ref_busy == 0) && !go_rd && !go_wr;
wire       new_rd       = sample & spu_rd;
wire       new_wr       = sample & spu_wr;
wire       take_rd      = init_done && new_rd;          // the SPU schedule keeps bank 0 free (checked in simulation)
wire       take_wr      = init_done && sample && !new_rd && spu_free && (!wq_empty || new_wr);
wire       direct_write = take_wr && wq_empty;
wire       pop_write    = take_wr && !wq_empty;
wire       push_write   = init_done && new_wr && !direct_write;   // writes before the SDRAM init are dropped
wire       spu_act_now  = (go_rd || go_wr) && ((sample_d1 && !cpu_act_s) || sample_d2);
reg        spu_cmd2     = 0;        // SPU READ / WRITE on this edge (registered: short path to the pins)
wire       spu_edge     = spu_act_now || spu_cmd2;                     // SPU owns the command bus

// ------------------------------------------------------------------ CPU (banks 1..3)
// 1 KB blocks go to banks 1, 2, 3, 1; the 4th block uses the upper rows of bank 1
function [1:0] ram_ba(input [1:0] b);  ram_ba  = {b[1] ^ b[0], b[1] | ~b[0]}; endfunction
function [9:0] ram_row(input [10:0] a); ram_row = {&a[1:0], a[10:2]}; endfunction
reg        rp = 1'b0;           // next slot to execute
reg        cur = 1'b0;          // slot being executed

reg  [1:0] ack_r = 0;
assign     ack_t = ack_r;
reg  [4:0] rcount_r [0:1];
reg  [1:0] rtag_r = 0;
initial begin rcount_r[0] = 5'd0; rcount_r[1] = 5'd0; end
assign     rcount = {rcount_r[1], rcount_r[0]};
assign     rtag   = rtag_r;
// rb_ld holds the newest word, MLAB gives the older ones
(* ramstyle = "MLAB, no_rw_check" *) reg [31:0] rbuf [0:15];     // {slot, word}
reg  [3:0] rb_li;
reg [31:0] rb_ld;
// Retiming of the buffered (not bypassed) read path, as axi32_sdram.sv.
reg [31:0] rword_hold;
always @(negedge clk3x) rword_hold <= ({rd_slot, ridx[2:0]} == rb_li) ? rb_ld : rbuf[{rd_slot, ridx[2:0]}];
assign rword = rword_hold;
reg        op_wr;
reg  [5:0] cap;                 // halfwords captured
reg  [3:0] rd_pipe = 0;
reg [15:0] lo_half;
assign     byp_v = rd_pipe[3] & cap[0] & ~op_wr;
assign     byp_w = cap[4:1];
assign     byp_d = {dq_reg, lo_half};
assign     byp_s = cur;

reg  [3:0] busy      = 0;          // CPU bank: clocks until the next CPU ACTIVE (tRP)
localparam P_IDLE = 3'd0, P_RCD = 3'd1, P_RD = 3'd2, P_RDTAIL = 3'd3, P_WR = 3'd4, P_WRTAIL = 3'd5,
           P_CLR = 3'd6, P_CLRTAIL = 3'd7;

// Main RAM clear after reset (the system is held in reset meanwhile, no AXI transactions): every
// row of the CPU bank, ACTIVE, 512 WRITEs of 0, PRECHARGE, through the CPU slots (SPU accesses and
// refreshes keep their rules). About 1.1 M clk3x (11 ms).
reg  [2:0] clr_sync   = 0;
always @(posedge clk3x) clr_sync <= {clr_sync[1:0], clear_req};
reg        clr_active = 0;
reg [10:0] clr_row    = 0;
reg  [3:0] ras = 0;              // clocks since ACTIVE (tRAS)
reg  [1:0] wrc = 0;              // clocks since the last WRITE (tWR)
reg        pre_done;
reg  [2:0] phase     = P_IDLE;
reg  [5:0] col;                 // halfword index 0..31
reg  [8:0] col_a;               // SDRAM column of halfword 'col' (row start + col)
reg  [5:0] ncol;                // halfwords to write (write) / to read (read)
reg  [5:0] rd_n;                // halfwords to read
reg        tdone = 0;
// Open row of each CPU bank. It stays open after an access; the next access to the same row goes
// straight to READ / WRITE. It is closed (PRECHARGE) for another row, a refresh and the RAM clear.
reg  [3:1] bk_open = 3'd0;
reg  [9:0] bk_row [1:3];
reg  [1:0] cur_ba;
wire       cpu_open = |bk_open;
wire [1:0] close_ba = bk_open[1] ? 2'd1 : bk_open[2] ? 2'd2 : 2'd3;
// Single word write: the word is copied to wl_* when the request is taken and the slot is handed
// back at once (the AXI side may refill it while the halves are written from the copy).
reg [31:0] wl_d;
reg  [3:0] wl_s;
reg        wl_use = 1'b0;

wire [19:0] wadr = {s_addr[cur][20:2], 1'b0};    // word aligned (byte / halfword accesses: whole word, lanes by wstrb / the reader)
wire [19:0] nadr = {s_addr[rp][20:2], 1'b0};
wire [5:0] write_hwcount = s_hwcount[rp];

wire [3:0] beat_c = col[4:1];
wire [3:0]  cstb   = wl_use ? wl_s : wstb[{cur, beat_c[1:0]}];
wire [31:0] cdat   = wl_use ? wl_d : wbuf[{cur, beat_c[1:0]}];
wire [1:0]  hstb   = col[0] ? cstb[3:2] : cstb[1:0];
wire [15:0] hnew   = col[0] ? cdat[31:16] : cdat[15:0];
wire        n_single = s_wr[rp] && (s_n[rp] == 4'd0);   // single word write
// both slots are compared, rp only selects (timing)
wire [1:0]  ba0      = ram_ba(s_addr[0][11:10]);
wire [1:0]  ba1      = ram_ba(s_addr[1][11:10]);
wire [9:0]  row0     = ram_row(s_addr[0][20:10]);
wire [9:0]  row1     = ram_row(s_addr[1][20:10]);
wire        n_hit0   = bk_open[ba0] && (bk_row[ba0] == row0);
wire        n_hit1   = bk_open[ba1] && (bk_row[ba1] == row1);
wire        n_hit    = rp ? n_hit1 : n_hit0;
wire [1:0]  n_ba     = rp ? ba1 : ba0;
wire [9:0]  n_row    = rp ? row1 : row0;
wire        n_open   = rp ? bk_open[ba1] : bk_open[ba0];
wire        pre_ok   = (ras >= 4'd4) && (wrc >= 2'd1) && cpu_cmd_ok;   // tRAS, tWR

// command slot rules for the CPU on this edge (sp = edges since the SPU request was taken on the
// sampling edge S; SPU READ on S+4, SPU WRITE on S+5). SDRAM data bus: no WRITE 1..4 clocks after
// any READ (a WRITE registered 1 clock after a CL2 READ truncates it, JEDEC READ-to-WRITE; 2..4:
// DQ turnaround). READs of the two banks may follow each other on consecutive clocks (BL1).
//   SPU write: CPU READ not at sp 1..4.
//   SPU read:  CPU WRITE not at sp 5..8.
//   CPU ACTIVE not on the SPU ACTIVE edge, not 1 clock after it (tRRD, sk = 1); an SPU ACTIVE moves
//   to S+2 when the CPU ACTIVE was on S.
wire spu_near   = (sk != 3'd7);
wire sp_near    = (sp != 4'hF);
wire cpu_cmd_ok = init_done && !spu_edge;
wire cpu_rd_ok  = cpu_cmd_ok && !(sp_near && sp_wr && (sp >= 4'd1 && sp <= 4'd4));
wire cpu_wr_ok  = cpu_cmd_ok && !(sp_near && !sp_wr && (sp >= 4'd5 && sp <= 4'd8));
wire cpu_act_ok = cpu_cmd_ok && !(spu_near && sk == 3'd1) && !go_rd && !go_wr && (busy == 0) && (ref_busy == 0);
wire cpu_req    = (t_s2[rp] != seen[rp]) || (sample && (req_t[rp] != seen[rp]));
// refresh waits until the CPU side has been quiet for 32 clocks, or until 8 are owed
reg  [5:0] quiet = 0;
wire ref_hold   = ref_window && ref_pending && ((!cpu_req && quiet[5]) || ref_owed[3]);
wire start_refresh = init_done && ref_hold && (phase == P_IDLE) && !tdone && (busy == 0) && !cpu_open &&
                     spu_busy_zero && !sop_rd && !sop_wr && (ref_busy == 0) && !spu_edge && !spu_near && (sp >= 4'd10) &&
                     !go_rd && !go_wr && !sample && wq_empty;

always @(posedge clk3x) begin
	command   <= CMD_NOP;
	dq_oe  <= 1'b0;
	cpu_act_s <= 1'b0;

	// refresh bookkeeping (a tick and an issued refresh on the same edge cancel each other)
	// (the debt starts after the init, which ends with 8 refreshes)
	if (ref_timer == 10'd780 || !init_done) ref_timer <= 0;
	else ref_timer <= ref_timer + 1'd1;
	case ({ref_timer == 10'd780, start_refresh})
		2'b10: begin
			if (ref_owed != 4'hF) ref_owed <= ref_owed + 1'd1;
			ref_pending <= 1'b1;
		end
		2'b01: begin
			ref_owed <= ref_owed - 1'd1;
			ref_pending <= (ref_owed != 4'd1);
		end
		default: ;
	endcase

	if (cpu_req || phase != P_IDLE) quiet <= 6'd0;
	else if (!quiet[5]) quiet <= quiet + 1'd1;

	if (busy != 0)     busy     <= busy - 1'd1;
	if (spu_busy != 0) begin
		spu_busy <= spu_busy - 1'd1;
		spu_busy_zero <= (spu_busy == 4'd1);
	end
	if (ref_busy != 0) ref_busy <= ref_busy - 1'd1;
	if (sk != 3'd7)    sk       <= sk + 1'd1;
	if (sp != 4'hF)    sp       <= sp + 1'd1;
	if (sop_cd != 0)   sop_cd   <= sop_cd - 1'd1;
	spu_cmd2 <= (sop_rd || sop_wr) && (sop_cd == 3'd2);
	if (ras != 4'hF) ras <= ras + 1'd1;
	if (wrc != 2'd3) wrc <= wrc + 1'd1;

	// ---------------- read captures (dq_reg = pins sampled 3 clocks after READ, as axi32_sdram.sv)
	// SPU
	srd_pipe <= {srd_pipe[2:0], 1'b0};
	if (srd_pipe[3]) begin
		rq_dat[rq_wp] <= dq_reg;
		rq_wp         <= rq_wp + 1'd1;
	end
	// CPU (as axi32_sdram.sv)
	rd_pipe <= {rd_pipe[2:0], 1'b0};
	if (rd_pipe[3]) begin
		if (!cap[0]) lo_half <= dq_reg;
		else begin
			rbuf[{cur, cap[3:1]}] <= {dq_reg, lo_half};
			rb_li                 <= {cur, cap[3:1]};
			rb_ld                 <= {dq_reg, lo_half};
			rcount_r[cur]         <= cap[5:1] + 1'd1;
		end
		cap <= cap + 1'd1;
	end

	if (tdone) begin
		ack_r[cur] <= ~ack_r[cur];
		tdone      <= 1'b0;
	end

	if (init_done && !clr_active && (clr_sync[2] != clear_ack) && (phase == P_IDLE) && !tdone) begin
		clr_active <= 1'b1;
		clr_row    <= 11'd0;
	end

	// SPU writes that cannot start at once go to the queue; never overwrite an unread entry
	if (push_write && (!wq_full || pop_write)) begin
		wq_adr[wq_wp[1:0]] <= spu_adr;
		wq_dat[wq_wp[1:0]] <= spu_wdata;
		wq_wp              <= wq_wp + 1'd1;
	end

	if (!init_done) begin
		// reads during the init still produce a (dummy) result to keep the SPU queue aligned
		if (new_rd) begin
			rq_dat[rq_wp] <= 16'h0000;
			rq_wp         <= rq_wp + 1'd1;
		end
		// power-up: 100 us idle, precharge all, 8 refreshes, load mode
		init_cnt <= init_cnt + 1'd1;
		case (init_cnt)
			15'd10500: begin command <= CMD_PRECHARGE; SDRAM_A <= 13'h0400; end
			15'd10510, 15'd10520, 15'd10530, 15'd10540,
			15'd10550, 15'd10560, 15'd10570, 15'd10580: command <= CMD_REFRESH;
			15'd10590: begin command <= CMD_LOADMODE; SDRAM_BA <= 2'b00; SDRAM_A <= MODE; end
			15'd10600: init_done <= 1'b1;
			default: ;
		endcase
	end else begin
		// SPU request taken on the sampling edge, ACTIVE 1 (or 2) edges later
		if (take_rd) begin
			go_rd  <= 1'b1;
			go_adr <= spu_adr;
			sp     <= 4'd1;
			sp_wr  <= 1'b0;
		end else if (take_wr) begin
			go_wr  <= 1'b1;
			sp     <= 4'd1;
			sp_wr  <= 1'b1;
			go_adr <= direct_write ? spu_adr : wq_adr[wq_rp[1:0]];
			go_dat <= direct_write ? spu_wdata : wq_dat[wq_rp[1:0]];
			if (pop_write) wq_rp <= wq_rp + 1'd1;
		end

		// ================= SPU: owns the command bus on its edges
		if (spu_cmd2) begin
			SDRAM_A  <= {2'b00, 1'b1, 1'b0, sop_adr[8:0]};   // DQM = 00, A10 = auto precharge
			SDRAM_BA <= 2'b00;
			if (sop_rd) begin
				command     <= CMD_READ;
				srd_pipe[0] <= 1'b1;
			end else begin
				command <= CMD_WRITE;
				dq_out  <= sop_dat;
				dq_oe   <= 1'b1;
			end
			sop_rd <= 1'b0;
			sop_wr <= 1'b0;
		end else if (spu_act_now) begin
			command  <= CMD_ACTIVE;
			SDRAM_BA <= 2'b00;
			SDRAM_A  <= {4'd0, go_adr[17:9]};
			sop_adr  <= go_adr;
			sop_dat  <= go_dat;
			sop_rd   <= go_rd;
			sop_wr   <= go_wr;
			go_rd    <= 1'b0;
			go_wr    <= 1'b0;
			// READ on S+4, WRITE on S+5 (ACTIVE on S+1 or S+2, tRCD >= 2). Auto precharge: bank 0
			// closed on S+9 (read) / S+10 (write) at the latest, next SPU ACTIVE on S+10 at the
			// earliest (sampling edge S+9)
			sop_cd   <= sample_d1 ? (go_rd ? 3'd3 : 3'd4) : (go_rd ? 3'd2 : 3'd3);
			spu_busy <= sample_d1 ? 4'd7 : 4'd6;
			spu_busy_zero <= 1'b0;
			sk       <= 3'd1;
			sk_wr    <= go_wr;
		end

		// ================= refresh (only in the SPU idle window or SPU reset, all banks closed)
		else if (start_refresh) begin
			command  <= CMD_REFRESH;
			ref_busy <= 4'd7;
		end

		// ================= CPU: the free command slots
		else case (phase)
			P_IDLE: begin
			// always the row address: only ACTIVE uses it, PRECHARGE only needs A10 = 0 (timing)
			SDRAM_A <= {3'd0, clr_active ? ram_row(clr_row) : n_row};
			if (clr_active || ref_hold) begin
				if (cpu_open) begin
					// refresh / RAM clear: close the CPU rows first, one bank at a time
					if (pre_ok) begin
						command  <= CMD_PRECHARGE;
						SDRAM_BA <= close_ba;
						bk_open[close_ba] <= 1'b0;
						busy     <= 4'd2;                   // tRP
					end
				end else if (clr_active && !ref_hold && cpu_act_ok) begin
					command  <= CMD_ACTIVE;
					cpu_act_s <= sample;
					SDRAM_BA <= ram_ba(clr_row[1:0]);
					cur_ba   <= ram_ba(clr_row[1:0]);
					col_a    <= 9'd0;
					ras      <= 4'd0;
					phase    <= P_RCD;
				end
			end else if (cpu_req) begin                // the done toggle of the last transaction may still be pending
				if (n_open && !n_hit) begin
					// other row open in this bank: close it, the request waits
					if (pre_ok) begin
						command  <= CMD_PRECHARGE;
						SDRAM_BA <= n_ba;
						bk_open[n_ba] <= 1'b0;
						busy     <= 4'd2;
					end
				end else if (n_hit || cpu_act_ok) begin
					seen[rp] <= ~seen[rp];
					cur      <= rp;
					cur_ba   <= n_ba;
					rp       <= ~rp;
					op_wr    <= s_wr[rp];
					col      <= 6'd0;
					ncol     <= s_wr[rp] ? write_hwcount : ({1'b0, s_n[rp], 1'b1} + 6'd1);
					rd_n     <= {1'b0, s_n[rp], 1'b1} + 6'd1;
					rtag_r[rp]   <= ~seen[rp];
					rcount_r[rp] <= 5'd0;
					cap      <= 6'd0;
					col_a    <= nadr[8:0];
					wl_use   <= 1'b0;
					if (s_wr[rp] && (write_hwcount == 6'd0)) tdone <= 1'b1;        // nothing to write
					else begin
						if (n_single) begin
							wl_use    <= 1'b1;
							wl_d      <= wbuf[{rp, 2'd0}];
							wl_s      <= wstb[{rp, 2'd0}];
							ack_r[rp] <= ~ack_r[rp];          // slot free now, no done toggle at the end
						end
						if (n_hit) phase <= s_wr[rp] ? P_WR : P_RD;        // row open: column commands
						else begin
							command  <= CMD_ACTIVE;
							cpu_act_s <= sample;
							SDRAM_BA <= n_ba;
							bk_open[n_ba] <= 1'b1;
							bk_row[n_ba]  <= n_row;
							ras      <= 4'd0;
							phase    <= P_RCD;
						end
					end
				end
			end
			end
			P_RCD: phase <= clr_active ? P_CLR : (op_wr ? P_WR : P_RD);     // column command 2 clocks after ACTIVE at the earliest (tRCD)
			P_RD: if (cpu_rd_ok) begin
				SDRAM_BA   <= cur_ba;
				SDRAM_A    <= {2'b00, 1'b0, 1'b0, col_a};
				command    <= CMD_READ;
				rd_pipe[0] <= 1'b1;
				col        <= col + 1'd1;
				col_a      <= col_a + 1'd1;
				if (col == rd_n - 1'd1) phase <= P_RDTAIL;
			end
			P_RDTAIL: begin
				// done with the last data word, the row stays open
				if (cap == rd_n) begin
					phase <= P_IDLE;
					tdone <= 1'b1;
				end
			end
			P_WR: if (cpu_wr_ok) begin
				SDRAM_BA <= cur_ba;
				// byte mask on A[12:11] (= DQMH/DQML), no auto precharge (the row stays open)
				SDRAM_A  <= {~hstb[1], ~hstb[0], 1'b0, 1'b0, col_a};
				command  <= CMD_WRITE;
				dq_out   <= hnew;
				dq_oe    <= 1'b1;
				wrc      <= 2'd0;
				col      <= col + 1'd1;
				col_a    <= col_a + 1'd1;
				// Long write: free the slot two halfwords early, so the next burst comes without a gap.
				// They are in word 2 or 3, new data gets there only later.
				if ((ncol >= 6'd5) && (col == ncol - 6'd3)) ack_r[cur] <= ~ack_r[cur];
				if (col == ncol - 1'd1) begin
					phase <= P_IDLE;
					if (!wl_use && (ncol < 6'd5)) tdone <= 1'b1;
				end
			end
			P_CLR: if (cpu_wr_ok) begin
				SDRAM_BA <= cur_ba;
				SDRAM_A  <= {2'b00, 1'b0, 1'b0, col_a};   // both bytes, no auto precharge
				command  <= CMD_WRITE;
				dq_out   <= 16'h0000;
				dq_oe    <= 1'b1;
				wrc      <= 2'd0;
				col_a    <= col_a + 1'd1;
				if (&col_a) phase <= P_CLRTAIL;
			end
			P_CLRTAIL: begin
				if (ras >= 4'd4 && wrc >= 2'd1 && cpu_cmd_ok) begin
					command  <= CMD_PRECHARGE;
					SDRAM_BA <= cur_ba;
					SDRAM_A  <= 13'h0000;
					busy     <= 4'd2;
					phase    <= P_IDLE;
					clr_row  <= clr_row + 1'd1;
					if (&clr_row) begin
						clr_active <= 1'b0;
						clear_ack  <= clr_sync[2];
					end
				end
			end
		endcase
	end
end


// ------------------------------------------------------------------ SPU clk1x side: SPU_RAM timing
// SPU_RAM.v: read in cycle n -> data visible after the 3rd clk1x edge following cycle n.
reg [2:0] re_pipe = 0;
always @(posedge clk_axi) begin
	re_pipe <= {re_pipe[1:0], spu_rd & ~spu_wr};
	if (re_pipe[2]) begin
		spu_rdata <= rq_dat[rq_rp];
		rq_rp     <= rq_rp + 1'd1;
	end
end

// Contract checks for the behavioural simulation (not hardware recovery mechanisms).
`ifdef SIM_SDRAM_MODEL
reg [2:0] h_cmd [1:4];          // commands of the last 4 edges
integer   hi;
initial for (hi = 1; hi <= 4; hi = hi + 1) h_cmd[hi] = CMD_NOP;
always @(posedge clk3x) begin
	h_cmd[1] <= command; h_cmd[2] <= h_cmd[1]; h_cmd[3] <= h_cmd[2]; h_cmd[4] <= h_cmd[3];
	if (command == CMD_WRITE && (h_cmd[1] == CMD_READ || h_cmd[2] == CMD_READ || h_cmd[3] == CMD_READ || h_cmd[4] == CMD_READ))
		$fatal(1, "SDRAM shared: WRITE 1..4 clocks after a READ (READ truncated / DQ turnaround)");
	if (command == CMD_ACTIVE && h_cmd[1] == CMD_ACTIVE)
		$fatal(1, "SDRAM shared: ACTIVE on consecutive clocks (tRRD)");
	if (init_done && (go_rd || go_wr) && !sample_d1 && !sample_d2)
		$fatal(1, "SDRAM shared: SPU access not started 2 edges after the sampling edge");
	if (spu_cmd2 != ((sop_rd || sop_wr) && (sop_cd == 3'd1))) $fatal(1, "SDRAM shared: spu_cmd2 out of step");
	if (spu_cmd2 && sop_rd && sp != 4'd4) $fatal(1, "SDRAM shared: SPU READ not on S+4");
	if (spu_cmd2 && sop_wr && sp != 4'd5) $fatal(1, "SDRAM shared: SPU WRITE not on S+5");
	if (take_rd && !spu_free)
		$fatal(1, "SDRAM shared: SPU read while bank 0 is busy");
	if (init_done && (new_rd || new_wr) && ref_busy != 0)
		$fatal(1, "SDRAM shared: SPU request during a refresh");
	if (init_done && push_write && wq_full && !pop_write) $fatal(1, "SDRAM shared: SPU write queue overflow");
	if (new_rd && new_wr) $fatal(1, "SDRAM shared: SPU simultaneous read/write");
	if (init_done && ref_owed == 4'hF && ref_timer == 10'd780 && !start_refresh)
		$fatal(1, "SDRAM shared: refresh debt overflow");
	if (sample != (!sample_d1 && !sample_d2) && init_done)
		$fatal(1, "SDRAM shared: clk1x phase detector out of step");
end
always @(posedge clk_axi) begin
	if (re_pipe[2] && rq_rp == rq_wp) $fatal(1, "SDRAM shared: SPU read missed fixed deadline");
end
`endif

// ------------------------------------------------------------------ SDRAM clock (inverted)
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
	.oe(1'b1),
	.outclocken(1'b1),
	.sclr(1'b0),
	.sset(1'b0)
);

`ifdef VERILATOR
// the buffers are sized for writes up to 4 beats and reads up to 8 beats
always @(posedge clk_axi) begin
	if (axi_awvalid_i && axi_awready_o && axi_awlen_i > 8'd3) $fatal(1, "sdram_shared: write burst > 4 beats");
	if (axi_arvalid_i && axi_arready_o && axi_arlen_i > 8'd7) $fatal(1, "sdram_shared: read burst > 8 beats");
end
`endif
endmodule
