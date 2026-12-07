// ---------------------------------------------------------------------------------------------
// sdram_spu : fixed-latency SDRAM controller for the Laxer3a SPU (512 KB sound RAM)
//
// Laxer's SPU expects its RAM to behave like SPU_RAM.v: a read issued in clk1x cycle n
// (o_dataReadRAM=1) delivers the data at the 3rd clk1x edge after the end of cycle n and the
// value stays until the next read completes. This controller reproduces exactly that timing
// with the MiSTer SDRAM module, which the SPU uses alone.
//
//  * SDRAM clock = clk3x (101.6 MHz = 3 x clk1x, same PLL), CAS latency 2, burst length 1,
//    every access is ACTIVE + READ/WRITE with auto precharge, one access in flight at a time.
//  * The SPU request is sampled at the second clk3x edge after a clk1x edge.
//    Read data is enqueued six clk3x edges after ACTIVE; the fixed-latency
//    consumer must have the result before its third clk1x edge after request acceptance.
//  * An uncontended write starts immediately (no extra clk1x queue delay).
//    Older queued writes retain priority over newer writes. The normal SPU schedule
//    has at least four clk1x cycles between memory operations.
//  * Refreshes are issued only in the SPU's idle voice slot (spu_refresh_slot), where no RAM
//    access happens for many cycles, or freely while the SPU is held in reset.
//  * Address map (16 bit words): column = adr[8:0], bank = adr[10:9], row = adr[17:11].
//    Works with every MiSTer SDRAM module (32/64/128 MB): only the first 512 KB are used.
//  * Pin handling (inverted SDRAM clock through DDIO, DQM on A[12:11], registered pins and
//    data sampled 3 clocks after the READ command) follows MiSTer's sdram.sv (Sorgelig) as used
//    in PSX_MiSTer at the same clock.
// ---------------------------------------------------------------------------------------------
module sdram_spu
(
	input             clk1x,
	input             clk3x,
	input             spu_reset,        // SPU held in reset (refresh allowed any time)

	// SPU side (clk1x domain)
	input      [17:0] spu_adr,
	input             spu_rd,
	input             spu_wr,
	input      [15:0] spu_wdata,
	output reg [15:0] spu_rdata,
	input             spu_refresh_slot,

	// SDRAM pins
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

localparam [2:0] CMD_NOP       = 3'b111;
localparam [2:0] CMD_ACTIVE    = 3'b011;
localparam [2:0] CMD_READ      = 3'b101;
localparam [2:0] CMD_WRITE     = 3'b100;
localparam [2:0] CMD_PRECHARGE = 3'b010;
localparam [2:0] CMD_REFRESH   = 3'b001;
localparam [2:0] CMD_LOADMODE  = 3'b000;

// burst length 1, sequential, CAS latency 2, single write
localparam [12:0] MODE = {3'b000, 1'b1, 2'b00, 3'd2, 1'b0, 3'b000};

reg  [2:0] command = CMD_NOP;
assign SDRAM_nCS  = 1'b0;
assign SDRAM_nRAS = command[2];
assign SDRAM_nCAS = command[1];
assign SDRAM_nWE  = command[0];
assign SDRAM_CKE  = 1'b1;
assign {SDRAM_DQMH, SDRAM_DQML} = SDRAM_A[12:11];

reg [15:0] dq_out;
reg        dq_oe = 0;
assign SDRAM_DQ = dq_oe ? dq_out : 16'hZZZZ;

reg [15:0] dq_reg;
`ifdef SIM_SDRAM_MODEL
// simulation: behavioural SDRAM on the inverted clock (sim/simlib/sdram_model.sv). Its read data
// window reproduces the board delays: valid around the 3rd clk3x edge after READ, as sampled here.
wire [15:0] model_dq;
wire        model_oe;
sdram_model u_model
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
always @(posedge clk1x) t1 <= ~t1;
(* preserve *) reg t1_d = 0;
(* preserve *) reg t1_dd = 0;
always @(posedge clk3x) begin t1_d <= t1; t1_dd <= t1_d; end
wire sample = t1_d ^ t1_dd;

// ------------------------------------------------------------------ refresh bookkeeping
// 8192 refreshes / 64 ms -> one every 7.8 us = 793 clk3x; allow some debt
reg [9:0] ref_timer = 0;
reg [3:0] ref_owed  = 0;

// ------------------------------------------------------------------ write queue (4 entries)
reg [17:0] wq_adr [0:3];
reg [15:0] wq_dat [0:3];
reg  [2:0] wq_wp = 0, wq_rp = 0;
wire       wq_empty = (wq_wp == wq_rp);
wire       wq_full  = ((wq_wp - wq_rp) == 3'd4);

// ------------------------------------------------------------------ read data queue -> clk1x
reg [15:0] rq_dat [0:3];
reg  [1:0] rq_wp = 0;               // clk3x
reg  [1:0] rq_rp = 0;               // clk1x

// ------------------------------------------------------------------ sequencer
reg        init_done = 0;
reg [14:0] init_cnt  = 0;
reg  [3:0] busy      = 0;           // cycles until the next ACTIVE may be issued
reg        op_rd = 0, op_wr = 0;    // READ/WRITE still to be issued for the current access
reg        op_step = 0;
reg [17:0] op_adr;
reg [15:0] op_dat;
reg  [3:0] rd_pipe = 0;             // data capture timing after READ

reg        pend_rd = 0;
reg [17:0] pend_adr;

wire       free     = (busy == 0) && !op_rd && !op_wr;
wire       new_rd   = sample & spu_rd;
wire       new_wr   = sample & spu_wr;
wire       start_write = init_done && free && sample && !new_rd && !pend_rd && (!wq_empty || new_wr);
wire       direct_write = start_write && wq_empty;
wire       pop_write = start_write && !wq_empty;
wire       push_write = new_wr && !direct_write;
wire       refresh_tick = (ref_timer == 10'd780);
wire       start_refresh = init_done && free && sample && !new_rd && !pend_rd && !start_write &&
                            wq_empty && !new_wr && (ref_owed != 0) && (spu_refresh_slot || spu_reset);

always @(posedge clk3x) begin
	command <= CMD_NOP;
	dq_oe   <= 1'b0;

	// A timer tick and an issued refresh on the same edge cancel each other.
	// Previously the last nonblocking assignment lost one refresh credit.
	if (refresh_tick) ref_timer <= 0;
	else ref_timer <= ref_timer + 1'd1;
	case ({refresh_tick, start_refresh})
		2'b10: if (ref_owed != 4'hF) ref_owed <= ref_owed + 1'd1;
		2'b01: ref_owed <= ref_owed - 1'd1;
		default: ;
	endcase

	// read data capture: dq_reg holds the pins sampled 3 clocks after READ
	rd_pipe <= {rd_pipe[2:0], 1'b0};
	if (rd_pipe[3]) begin
		rq_dat[rq_wp] <= dq_reg;
		rq_wp         <= rq_wp + 1'd1;
	end

	if (busy != 0) busy <= busy - 1'd1;

	// Only contended writes need a queue entry. Never overwrite an unread entry.
	if (push_write && (!wq_full || pop_write)) begin
		wq_adr[wq_wp[1:0]] <= spu_adr;
		wq_dat[wq_wp[1:0]] <= spu_wdata;
		wq_wp              <= wq_wp + 1'd1;
	end

	if (!init_done) begin
		// reads during the init still produce a (dummy) result to keep the queues aligned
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
		if (new_rd) begin
			pend_rd  <= 1'b1;
			pend_adr <= spu_adr;
		end

		if (op_rd || op_wr) begin
			// second command of the access, 2 clocks after ACTIVE (tRCD)
			op_step <= 1'b1;
			if (op_step) begin
				SDRAM_A  <= {2'b00, 1'b1, 1'b0, op_adr[8:0]};   // DQM = 00, A10 = auto precharge
				SDRAM_BA <= op_adr[10:9];
				if (op_rd) begin
					command    <= CMD_READ;
					rd_pipe[0] <= 1'b1;
				end else begin
					command <= CMD_WRITE;
					dq_out  <= op_dat;
					dq_oe   <= 1'b1;
				end
				op_rd <= 1'b0;
				op_wr <= 1'b0;
			end
		end else if (free) begin
			if (new_rd || pend_rd) begin
				// read: highest priority, starts on the sampling edge when possible
				command  <= CMD_ACTIVE;
				SDRAM_BA <= pend_rd ? pend_adr[10:9] : spu_adr[10:9];
				SDRAM_A  <= {6'd0, (pend_rd ? pend_adr[17:11] : spu_adr[17:11])};
				op_adr   <= pend_rd ? pend_adr : spu_adr;
				op_rd    <= 1'b1;
				op_step  <= 1'b0;
				busy     <= 4'd6;
				// If a new request arrives while an older read starts, keep the new one.
				pend_rd  <= pend_rd && new_rd;
			end else if (start_write) begin
				command  <= CMD_ACTIVE;
				SDRAM_BA <= direct_write ? spu_adr[10:9] : wq_adr[wq_rp[1:0]][10:9];
				SDRAM_A  <= {6'd0, (direct_write ? spu_adr[17:11] : wq_adr[wq_rp[1:0]][17:11])};
				op_adr   <= direct_write ? spu_adr : wq_adr[wq_rp[1:0]];
				op_dat   <= direct_write ? spu_wdata : wq_dat[wq_rp[1:0]];
				op_wr    <= 1'b1;
				op_step  <= 1'b0;
				busy     <= 4'd6;
				if (pop_write) wq_rp <= wq_rp + 1'd1;
			end else if (start_refresh) begin
				command  <= CMD_REFRESH;
				busy     <= 4'd7;
			end
		end
	end
end

// ------------------------------------------------------------------ clk1x side: SPU_RAM timing
// SPU_RAM.v: read in cycle n -> data visible after the 3rd clk1x edge following cycle n.
reg [2:0] re_pipe = 0;
always @(posedge clk1x) begin
	re_pipe <= {re_pipe[1:0], spu_rd & ~spu_wr};
	if (re_pipe[2]) begin
		spu_rdata <= rq_dat[rq_rp];
		rq_rp     <= rq_rp + 1'd1;
	end
end

// Contract checks for the behavioural simulation; these are not hardware
// recovery mechanisms. The fixed-latency SPU cannot retry a missed deadline.
`ifdef SIM_SDRAM_MODEL
always @(posedge clk3x) begin
    if (push_write && wq_full && !pop_write) $fatal(1, "SPU SDRAM write queue overflow");
    if (init_done && new_rd && pend_rd && !free) $fatal(1, "SPU SDRAM pending read overflow");
    if (new_rd && new_wr) $fatal(1, "SPU SDRAM simultaneous read/write");
    if (init_done && ref_owed == 4'hF && refresh_tick && !start_refresh)
        $fatal(1, "SPU SDRAM refresh debt overflow");
end
always @(posedge clk1x) begin
    if (re_pipe[2] && rq_rp == rq_wp) $fatal(1, "SPU SDRAM read missed fixed deadline");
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

endmodule
