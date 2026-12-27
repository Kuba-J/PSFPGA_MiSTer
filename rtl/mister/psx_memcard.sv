// ---------------------------------------------------------------------------------------------
// psx_memcard : Shared two-slot PSX memory card engine (128KB per slot),
//               modelled after PSX_MiSTer (Robert Peip: joypad_mem.vhd + memcard.vhd).
//
// * Serial side: shares SEL/CLK/CMD with the pad emulator and answers transactions whose first
//   byte is 81h (DAT/ACK are open drain -> AND with the pad). Commands 52h (read sector),
//   57h (write sector) and 53h (identify); flag byte 08h until the first write.
// * Card images live in DDR3 at BASE and BASE + 128KB (BASE aligned to 256KB). The addressed sector is fetched into a 128 byte buffer
//   after the address bytes of a read, and written back after the 128 data bytes of a write.
// * SD side (hps_io slot with BLKSZ=3 -> 1KB blocks, 128 blocks): 'load' copies the mounted
//   file into DDR3, 'save' copies DDR3 back into the file (only if the game wrote something).
//
// Everything runs on clk (= clk2x, DDR arbiter domain). SIO lines and sd_buff_* come from
// clk1x registers (clk2x is phase aligned to clk1x).
// ---------------------------------------------------------------------------------------------
module psx_memcard #(parameter [27:0] BASE = 28'h3480000, parameter ACK_DELAY = 1000, parameter ACK_LEN = 200)
(
	input             clk,
	input             reset,

	input       [1:0] available,      // cards inserted (mounted + settle delay)
	input       [1:0] mounted,
	input       [1:0] load,           // pulse: file -> DDR3
	input       [1:0] save,           // pulse: DDR3 -> file (if changed)
	output      [1:0] change_pending,
	output            sector_urgent,  // serial sector access, not background SD copy
	output reg        saving = 0,
	output reg  [1:0] loaded = 0,     // image copied into DDR3 (card may be shown to the game)

	// serial port
	input             slot,
	input             sel_n,
	input             pclk,
	input             cmd,
	output            dat,
	output            ack_n,
	output reg        tx_hold = 0,        // wait for pending card ACK before the next byte

	// DDR arbiter client
	output reg        c_req = 0,
	input             c_gnt,
	output reg [27:0] c_addr = 0,
	output      [7:0] c_burst,
	output reg        c_rd = 0,
	output reg        c_we = 0,
	output reg [63:0] c_din = 0,
	output      [7:0] c_be,
	input             c_busy,
	input      [63:0] c_dout,
	input             c_dout_ready,

	// hps_io SD slot
	output reg  [1:0] sd_rd = 0,
	output reg  [1:0] sd_wr = 0,
	output reg  [6:0] sd_lba = 0,
	input       [1:0] sd_ack,
	input             sd_buff_wr,
	input       [8:0] sd_buff_addr,
	input      [15:0] sd_buff_dout,
	output     [15:0] sd_buff_din
);

assign c_be    = 8'hFF;
assign c_burst = 8'd1;

// sector buffer, 16 x 64 bit in MLAB, one memory per byte. The serial side and the DDR engine
// never use it at the same time (the ACK waits for the engine), so one port each way is enough.
reg         sw_we = 0;            // byte from the serial side
reg   [6:0] sw_a;
reg   [7:0] sw_d;
wire        sf_we;                // word from DDR
reg   [3:0] beat;
wire  [3:0] sec_ra;
wire [63:0] sec_w;
genvar g;
generate for (g = 0; g < 8; g = g + 1) begin : g_sec
	wire       we = sf_we || (sw_we && (sw_a[2:0] == g[2:0]));
	wire [3:0] wa = sf_we ? beat : sw_a[6:3];
	wire [7:0] wd = sf_we ? c_dout[g*8 +: 8] : sw_d;
	psx_memcard_lane u_lane (.clk(clk), .we(we), .wa(wa), .d(wd), .ra(sec_ra), .q(sec_w[g*8 +: 8]));
end endgenerate

// =============================================================================== serial protocol
localparam [4:0]
	IDLE = 0, COMMAND = 1,
	RID1 = 2, RID2 = 3, RADDR1 = 4, RADDR2 = 5, RACK1 = 6, RACK2 = 7, RCONF1 = 8, RCONF2 = 9, RDATA = 10, RCHK = 11, REND = 12,
	WID1 = 13, WID2 = 14, WADDR1 = 15, WADDR2 = 16, WDATA = 17, WCHK = 18, WACK1 = 19, WACK2 = 20, WEND = 21,
	OFF = 22,
	IID1 = 23, IID2 = 24, IACK1 = 25, IACK2 = 26, ID0 = 27, ID1 = 28, ID2 = 29, ID3 = 30;

reg  [4:0] state = IDLE;
reg  [1:0] fresh = 2'b11;
reg        serial_slot = 0;
reg        sector_slot = 0;
reg  [9:0] sector_addr;
wire       selected = !sel_n && (slot == serial_slot) && available[slot];
reg dat_q = 1'b1, ack_n_q = 1'b1;
assign dat = selected ? dat_q : 1'b1;
assign ack_n = selected ? ack_n_q : 1'b1;
reg  [7:0] last_rx;
reg  [9:0] card_addr;
reg        addr_valid; // Sony cards reject sector addresses above 03FFh
reg  [6:0] idx;
reg  [7:0] chk;
reg  [7:0] resp;
reg  [2:0] bitcnt;
reg  [7:0] rx, tx;
reg        pclk_q;
reg  [9:0] ackcnt;
reg  [1:0] ackstate;
reg        ack_wait_sector = 0;
reg        write_ok = 0;

// Byte-level SIO flow control: includes the deferred sector-read/write ACK.
// A command with no ACK releases the hold immediately.
always @(posedge clk) tx_hold <= !reset && selected && (ackstate != 2'd0);

reg        rd_tgl = 0, wr_tgl = 0;        // sector requests to the engine
reg  [1:0] any_write = 0;

wire [7:0] rx_byte  = {cmd, rx[7:1]};
wire [7:0] sec_byte = sec_w[{idx[2:0], 3'b000} +: 8];

always @* begin
	case (state)
		COMMAND:               resp = {4'd0, fresh[serial_slot], 3'd0};
		RID1, WID1, IID1:      resp = 8'h5A;
		RID2, WID2, IID2:      resp = 8'h5D;
		RADDR1, WADDR1:        resp = 8'h00;
		RADDR2, WADDR2, WDATA: resp = last_rx;
		RACK1, WACK1, IACK1:    resp = 8'h5C;
		RACK2, WACK2, IACK2:    resp = 8'h5D;
		RCONF1:                resp = addr_valid ? {6'd0, card_addr[9:8]} : 8'hFF;
		RCONF2:                resp = addr_valid ? card_addr[7:0] : 8'hFF;
		RDATA:                 resp = sec_byte;
		RCHK:                  resp = chk;
		WCHK:                  resp = last_rx; // echo final data byte, per SIO card protocol
		REND:                  resp = 8'h47;
		WEND:                  resp = !addr_valid ? 8'hFF : write_ok ? 8'h47 : 8'h4E;
		ID0:                   resp = 8'h04;
		ID1, ID2:              resp = 8'h00;
		ID3:                   resp = 8'h80;
		default:               resp = 8'hFF;
	endcase
end

// engine side signals used by the sector buffer
localparam [4:0]
	E_IDLE = 0,
	E_SRD = 1, E_SRDW = 2,                              // sector read  DDR -> sec
	E_SWR = 3,                                          // sector write sec -> DDR
	E_LSD = 4, E_LACK = 5, E_LRA = 6, E_LRW = 7, E_LRD = 8, E_LWR = 9,      // load  file -> DDR
	E_SRQ = 10, E_SRW = 11, E_SWA = 12, E_SSD = 13;           // save  DDR -> file
reg  [4:0] es = E_IDLE;
reg  [4:0] ret = E_IDLE;   // where a sector operation returns to (load/save resume)
wire sec_pending;
assign sec_ra = (es == E_SWR) ? beat : idx[6:3];
assign sf_we  = (es == E_SRDW) && c_dout_ready;
wire sector_busy = sec_pending || es == E_SRD || es == E_SRDW || es == E_SWR;
assign sector_urgent = sector_busy;

always @(posedge clk) begin
	pclk_q <= pclk;
	serial_slot <= slot;
	// Flags are per card, not per SIO transaction.
	for (integer k = 0; k < 2; k = k + 1)
		if (reset || !available[k]) fresh[k] <= 1'b1;

	sw_we <= 1'b0;

	if (reset || !selected) begin
		bitcnt   <= 3'd0;
		state    <= IDLE;
		dat_q      <= 1'b1;
		ack_n_q    <= 1'b1;
		ackstate <= 2'd0;
		ack_wait_sector <= 1'b0;
		write_ok <= 1'b0;
		addr_valid <= 1'b0;
	end else begin
		case (ackstate)
			2'd1: if (ackcnt != 0) ackcnt <= ackcnt - 1'd1;
			      else if (!ack_wait_sector || !sector_busy) begin
			          ack_n_q <= 1'b0; ackcnt <= ACK_LEN[9:0]; ackstate <= 2'd2;
			      end
			2'd2: if (ackcnt == 0) begin ack_n_q <= 1'b1; ackstate <= 2'd0; end else ackcnt <= ackcnt - 1'd1;
			default: ;
		endcase

		// falling edge: next bit on DAT
		if (pclk_q & ~pclk) begin
			if (state != OFF) begin
				if (bitcnt == 3'd0) begin
					tx  <= {1'b1, resp[7:1]};
					dat_q <= resp[0];
					if (state == RDATA) chk <= chk ^ resp;
				end else begin
					dat_q <= tx[0];
					tx  <= {1'b1, tx[7:1]};
				end
			end else
				dat_q <= 1'b1;
		end

		// rising edge: sample CMD
		if (~pclk_q & pclk) begin
			rx     <= rx_byte;
			bitcnt <= bitcnt + 1'd1;
			if (bitcnt == 3'd7) begin
				last_rx  <= rx_byte;
				ackstate <= 2'd1;
				ackcnt   <= ACK_DELAY[9:0];
				ack_wait_sector <= 1'b0;
				case (state)
					IDLE:    if (rx_byte != 8'h81 || sector_busy) begin state <= OFF; ackstate <= 2'd0; end else state <= COMMAND;
					COMMAND: if (rx_byte == 8'h52) state <= RID1;
					         else if (rx_byte == 8'h57) state <= WID1;
					         else if (rx_byte == 8'h53) state <= IID1;
					         else begin state <= OFF; ackstate <= 2'd0; end
					RID1:    state <= RID2;
					RID2:    state <= RADDR1;
					RADDR1:  begin state <= RADDR2; card_addr[9:8] <= rx_byte[1:0]; addr_valid <= (rx_byte[7:2] == 6'd0); end
					RADDR2:  begin state <= RACK1; card_addr[7:0] <= rx_byte; if (addr_valid) begin rd_tgl <= ~rd_tgl; sector_slot <= serial_slot; sector_addr <= {card_addr[9:8], rx_byte}; end end
					RACK1:   begin state <= RACK2; ack_wait_sector <= 1'b1; end
					RACK2:   state <= RCONF1;
					RCONF1:  state <= RCONF2;
					RCONF2:  if (!addr_valid) begin state <= OFF; ackstate <= 2'd0; end
					         else begin state <= RDATA; idx <= 7'd0; chk <= {6'd0, card_addr[9:8]} ^ card_addr[7:0]; end
					RDATA:   begin idx <= idx + 1'd1; if (idx == 7'd127) state <= RCHK; end
					RCHK:    state <= REND;
					REND:    state <= IDLE; // final read ACK, matching PSX MiSTer joypad_mem READEND
					WID1:    state <= WID2;
					WID2:    state <= WADDR1;
					WADDR1:  begin state <= WADDR2; card_addr[9:8] <= rx_byte[1:0]; addr_valid <= (rx_byte[7:2] == 6'd0); end
					WADDR2:  begin state <= WDATA;  card_addr[7:0] <= rx_byte; idx <= 7'd0; chk <= {6'd0, card_addr[9:8]} ^ rx_byte; end
					WDATA:   begin
					            sw_we <= 1'b1; sw_a <= idx; sw_d <= rx_byte;
					            chk <= chk ^ rx_byte;
					            idx <= idx + 1'd1;
					            if (idx == 7'd127) state <= WCHK;
					         end
					WCHK:    begin
					            state <= WACK1;
					            write_ok <= addr_valid && (rx_byte == chk);
					            if (addr_valid && rx_byte == chk) begin
					                fresh[serial_slot] <= 1'b0;
					                sector_slot <= serial_slot;
					                sector_addr <= card_addr;
					                wr_tgl <= ~wr_tgl;
					                ack_wait_sector <= 1'b1;
					            end
					         end
					IID1:    state <= IID2;
					IID2:    state <= IACK1;
					IACK1:   state <= IACK2;
					IACK2:   state <= ID0;
					ID0:     state <= ID1;
					ID1:     state <= ID2;
					ID2:     state <= ID3;
					ID3:     begin state <= OFF; ackstate <= 2'd0; end
					WACK1:   state <= WACK2;
					WACK2:   state <= WEND;
					WEND:    begin state <= OFF; ackstate <= 2'd0; end   // last byte: no ACK
					default: begin state <= OFF; ackstate <= 2'd0; end
				endcase
			end
		end

	end
end

// =============================================================================== DDR / SD engine
// 1KB SD block buffer, 512 x 16: one write port, one read port (muxed by engine state)
reg  [15:0] sdbuf [0:511];
reg  [8:0]  e_ra;
reg         e_we;
reg  [8:0]  e_wa;
reg  [15:0] e_wd;
// SD writes use sdbuf independently of serial sector transfers using sec.
reg         save_sd_active = 0, save_sd_done = 0;
reg         load_sd_active = 0, load_sd_done = 0;
reg         bg_slot = 0;
wire        bg_ack = sd_ack[bg_slot];
wire [27:0] bg_base = BASE | {10'd0, bg_slot, 17'd0};
wire [27:0] sector_base = BASE | {10'd0, sector_slot, 17'd0};
wire        hps_side_rd = save_sd_active;
wire        hps_side_wr = load_sd_active;
wire [8:0]  b_ra = hps_side_rd ? sd_buff_addr : e_ra;
wire        b_we = hps_side_wr ? (sd_buff_wr & bg_ack) : e_we;
wire [8:0]  b_wa = hps_side_wr ? sd_buff_addr : e_wa;
wire [15:0] b_wd = hps_side_wr ? sd_buff_dout : e_wd;
reg  [15:0] b_q;
always @(posedge clk) begin
	if (b_we) sdbuf[b_wa] <= b_wd;
	b_q <= sdbuf[b_ra];
end
assign sd_buff_din = b_q;

reg        rd_seen = 0, wr_seen = 0;
reg  [1:0] load_l = 0, save_l = 0;
// A pending load has priority over a save; keep the two requests independent.
wire load_slot = !load_l[0];
wire save_slot = !save_l[0];
reg  [6:0] blk;
reg  [6:0] bb;            // beat inside a 1KB block
reg  [1:0] sub;
reg [63:0] acc;
reg        ack_q = 0, ack_qq = 0;

assign change_pending = any_write;
assign sec_pending    = (wr_seen != wr_tgl) || (rd_seen != rd_tgl);

task start_sector;
	begin
		c_req  <= 1'b1;
		c_addr <= sector_base | {11'd0, sector_addr, 7'd0};
		if (wr_seen != wr_tgl) begin                // write first: a read of the same sector may follow
			wr_seen   <= wr_tgl;
			any_write[sector_slot] <= 1'b1;
			es        <= E_SWR;
		end else begin
			rd_seen <= rd_tgl;
			es      <= E_SRD;
		end
	end
endtask

always @(posedge clk) begin
	e_we   <= 1'b0;
	ack_q  <= bg_ack;
	ack_qq <= ack_q;
	if (save_sd_active && ack_qq && !ack_q) begin
		save_sd_active <= 1'b0;
		save_sd_done <= 1'b1;
	end
	if (load_sd_active && ack_qq && !ack_q) begin
        load_sd_active <= 1'b0;
        load_sd_done <= 1'b1;
    end
    for (integer k = 0; k < 2; k = k + 1) begin
        if (load[k]) begin load_l[k] <= 1'b1; loaded[k] <= 1'b0; save_l[k] <= 1'b0; any_write[k] <= 1'b0; end
        if (!mounted[k]) begin loaded[k] <= 1'b0; load_l[k] <= 1'b0; save_l[k] <= 1'b0; any_write[k] <= 1'b0; end
        if (save[k] && mounted[k]) save_l[k] <= 1'b1;
        if (sd_ack[k]) begin sd_rd[k] <= 1'b0; sd_wr[k] <= 1'b0; end
    end

	if (reset) begin
		if ((es >= E_LSD && es <= E_LWR) || ((es == E_SRD || es == E_SRDW || es == E_SWR) && ret >= E_LSD && ret <= E_LWR))
			load_l[bg_slot] <= 1'b1;
		if (saving) begin save_l[bg_slot] <= 1'b1; any_write[bg_slot] <= 1'b1; end
		es     <= E_IDLE;
		c_req  <= 1'b0;
		c_rd   <= 1'b0;
		c_we   <= 1'b0;
		saving <= 1'b0;
		save_sd_done <= 1'b0;
		load_sd_done <= 1'b0;
		rd_seen <= rd_tgl;
		wr_seen <= wr_tgl;
	end else begin
		case (es)
		E_IDLE: begin
			beat <= 4'd0;
			ret  <= E_IDLE;
			if (sec_pending) begin
				start_sector;
			end else if ((|load_l) && !(|sd_rd) && !(|sd_wr) && !(|sd_ack) && !ack_q && !ack_qq && !save_sd_active && !load_sd_active) begin
				load_l[load_slot] <= 1'b0;
				if (mounted[load_slot]) begin
					bg_slot <= load_slot;
					any_write[load_slot] <= 1'b0;
					loaded[load_slot] <= 1'b0;
					blk       <= 7'd0;
					es        <= E_LSD;
				end
			end else if ((|save_l) && !(|sd_wr) && !(|sd_rd) && !(|sd_ack) && !ack_q && !ack_qq && !save_sd_active && !load_sd_active) begin
				save_l[save_slot] <= 1'b0;
				if (any_write[save_slot] && mounted[save_slot] && loaded[save_slot]) begin
					bg_slot <= save_slot;
					any_write[save_slot] <= 1'b0;
					saving    <= 1'b1;
					blk       <= 7'd0;
					bb        <= 7'd0;
					es        <= E_SRQ;
				end
			end
		end

		// ---- sector read: 16 single beats DDR -> sec
		E_SRD: if (c_gnt) begin
			if (!c_rd) c_rd <= 1'b1;
			else if (!c_busy) begin c_rd <= 1'b0; es <= E_SRDW; end
		end
		E_SRDW: if (c_dout_ready) begin
			if (beat == 4'd15) begin c_req <= 1'b0; es <= ret; end
			else begin beat <= beat + 1'd1; c_addr <= c_addr + 28'd8; es <= E_SRD; end
		end

		// ---- sector write: 16 single beats sec -> DDR
		E_SWR: if (c_gnt) begin
			if (!c_we) begin c_we <= 1'b1; c_din <= sec_w; end
			else if (!c_busy) begin
				c_we <= 1'b0;
				if (beat == 4'd15) begin c_req <= 1'b0; es <= ret; end
				else begin beat <= beat + 1'd1; c_addr <= c_addr + 28'd8; end
			end
		end

		// ---- load: one 1KB block from SD into sdbuf, then 128 beats to DDR
		E_LSD: begin
            if (!mounted[bg_slot] || load_l[bg_slot] || load[bg_slot]) es <= E_IDLE;
            else begin sd_lba <= blk; sd_rd[bg_slot] <= 1'b1; load_sd_active <= 1'b1; load_sd_done <= 1'b0; es <= E_LACK; end
        end
        E_LACK: if (sec_pending) begin ret <= E_LACK; beat <= 4'd0; start_sector; end
                else if (load_sd_done) begin load_sd_done <= 1'b0; bb <= 7'd0; sub <= 2'd0; es <= E_LRA; end
		E_LRA: if (sec_pending && sub == 2'd0) begin ret <= E_LRA; beat <= 4'd0; start_sector; end
		       else begin e_ra <= {bb, sub}; es <= E_LRW; end
		E_LRW: es <= E_LRD;
		E_LRD: begin
			acc[{sub, 4'b0000} +: 16] <= b_q;
			sub <= sub + 1'd1;
			if (sub == 2'd3) begin
				c_req  <= 1'b1;
				c_addr <= bg_base | {11'd0, blk, bb, 3'd0};
				es     <= E_LWR;
			end else es <= E_LRA;
		end
		E_LWR: if (c_gnt) begin
			if (!c_we) begin c_we <= 1'b1; c_din <= acc; end
			else if (!c_busy) begin
				c_we  <= 1'b0;
				c_req <= 1'b0;
				if (bb == 7'd127) begin
					if (blk == 7'd127) begin es <= E_IDLE; loaded[bg_slot] <= mounted[bg_slot] && !load_l[bg_slot] && !load[bg_slot]; end
					else begin blk <= blk + 1'd1; es <= E_LSD; end
				end else begin
					bb <= bb + 1'd1;
					es <= E_LRA;
				end
			end
		end

		// ---- save: 128 beats DDR -> sdbuf, then one 1KB block to SD
		E_SRQ: if (!c_req && (!mounted[bg_slot] || load_l[bg_slot] || load[bg_slot])) begin es <= E_IDLE; saving <= 1'b0; end
        else if (!c_req && sec_pending) begin ret <= E_SRQ; beat <= 4'd0; start_sector; end
		else begin
			c_req  <= 1'b1;
			c_addr <= bg_base | {11'd0, blk, bb, 3'd0};
			if (c_gnt) begin
				if (!c_rd) c_rd <= 1'b1;
				else if (!c_busy) begin c_rd <= 1'b0; es <= E_SRW; end
			end
		end
		E_SRW: if (c_dout_ready) begin acc <= c_dout; c_req <= 1'b0; sub <= 2'd0; es <= E_SWA; end
		E_SWA: begin
			e_we <= 1'b1; e_wa <= {bb, sub}; e_wd <= acc[{sub, 4'b0000} +: 16];
			sub  <= sub + 1'd1;
			if (sub == 2'd3) begin
				if (bb == 7'd127) begin
                    if (!mounted[bg_slot] || load_l[bg_slot] || load[bg_slot]) begin es <= E_IDLE; saving <= 1'b0; end
                    else begin
					bb     <= 7'd0;
					sd_lba <= blk;
					sd_wr[bg_slot] <= 1'b1;
					save_sd_active <= 1'b1;
					save_sd_done <= 1'b0;
					es     <= E_SSD;
                    end
				end else begin
					bb <= bb + 1'd1;
					es <= E_SRQ;
				end
			end
		end
		E_SSD: begin
			// The HPS may take milliseconds. Do not stall the serial card on SD I/O.
			if (sec_pending) begin ret <= E_SSD; beat <= 4'd0; start_sector; end
			else if (save_sd_done) begin
				save_sd_done <= 1'b0;
				if (blk == 7'd127) begin es <= E_IDLE; saving <= 1'b0; end
				else begin blk <= blk + 1'd1; es <= E_SRQ; end
			end
		end
		default: es <= E_IDLE;
		endcase
	end
end

endmodule

// One byte of the sector buffer. In a module of its own: Quartus ignores ramstyle inside a generate loop.
module psx_memcard_lane
(
	input        clk,
	input        we,
	input  [3:0] wa,
	input  [7:0] d,
	input  [3:0] ra,
	output [7:0] q
);
(* ramstyle = "MLAB, no_rw_check" *) reg [7:0] m [0:15];
always @(posedge clk) if (we) m[wa] <= d;
assign q = m[ra];
endmodule
