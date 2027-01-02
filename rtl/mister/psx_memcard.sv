// PS1 memory cards, two slots
// Author: Kuba-J
//
// Card images are kept in DDR3, loaded from and saved to the SD card in 1 KB blocks.
// Protocol from "Controllers and Memory Cards" in psx-spx.
// License: GPLv2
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

// card protocol
localparam [1:0] READ = 2'd0, WRITE = 2'd1, GETID = 2'd2;

reg   [7:0] pos = 0;                  // byte number in the transfer
reg   [1:0] kind = READ;
reg         on = 1;                   // card is addressed
reg   [2:0] bitcnt;
reg   [7:0] rx, tx, last_rx;
reg         pclk_q;
reg         dat_q = 1'b1, ack_n_q = 1'b1;
reg  [10:0] ack_t;
reg         ack_hold = 0;             // ACK waits for the sector
reg   [9:0] card_addr;
reg         addr_valid;               // 000h - 3FFh
reg   [6:0] idx;
reg   [7:0] chk;
reg         write_ok = 0;
reg   [1:0] fresh = 2'b11;            // card was not written yet
reg   [1:0] any_write = 0;
reg         serial_slot = 0;
reg         sector_slot = 0;
reg   [9:0] sector_addr;
reg         rd_tgl = 0, wr_tgl = 0;   // requests to the SD / DDR part

localparam [10:0] ACK_LOW = ACK_LEN + 1'd1, ACK_ALL = ACK_DELAY + ACK_LEN + 1'd1;

wire        selected = !sel_n && (slot == serial_slot) && available[slot];
assign dat   = dat_q   | ~selected;
assign ack_n = ack_n_q | ~selected;
always @(posedge clk) tx_hold <= !reset && selected && (ack_t != 0 || !ack_n_q);

wire  [7:0] rx_byte  = {cmd, rx[7:1]};
wire  [7:0] sec_byte = sec_w[{idx[2:0], 3'b000} +: 8];

// positions, the 128 data bytes start at 10 (read) or 6 (write)
wire        is_rd    = (kind == READ);
wire        is_wr    = (kind == WRITE);
wire        rd_data  = is_rd && (pos >= 8'd10) && (pos < 8'd138);
wire        wr_data  = is_wr && (pos >= 8'd6)  && (pos < 8'd134);
wire  [7:0] end_pos  = is_rd ? (addr_valid ? 8'd139 : 8'd9) : is_wr ? 8'd137 : 8'd9;
wire  [7:0] addr_xor = {6'd0, card_addr[9:8]} ^ card_addr[7:0];

reg   [7:0] resp;
always @* begin
	resp = 8'hFF;
	case (pos)
		8'd0: ;
		8'd1: resp = {4'd0, fresh[serial_slot], 3'd0};
		8'd2: resp = 8'h5A;
		8'd3: resp = 8'h5D;
		default:
			case (kind)
				READ:
					if (rd_data) resp = sec_byte;
					else case (pos)
						8'd4:   resp = 8'h00;
						8'd5:   resp = last_rx;
						8'd6:   resp = 8'h5C;
						8'd7:   resp = 8'h5D;
						8'd8:   resp = addr_valid ? {6'd0, card_addr[9:8]} : 8'hFF;
						8'd9:   resp = addr_valid ? card_addr[7:0] : 8'hFF;
						8'd138: resp = chk;
						8'd139: resp = 8'h47;
						default: ;
					endcase
				WRITE:
					case (pos)
						8'd4:    resp = 8'h00;
						8'd135:  resp = 8'h5C;
						8'd136:  resp = 8'h5D;
						8'd137:  resp = !addr_valid ? 8'hFF : write_ok ? 8'h47 : 8'h4E;
						default: resp = last_rx;
					endcase
				default:
					case (pos)
						8'd4:    resp = 8'h5C;
						8'd5:    resp = 8'h5D;
						8'd6:    resp = 8'h04;
						8'd9:    resp = 8'h80;
						default: resp = 8'h00;
					endcase
			endcase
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
	pclk_q      <= pclk;
	serial_slot <= slot;
	sw_we       <= 1'b0;
	if (reset) fresh <= 2'b11;
	else       fresh <= fresh | ~available;

	// ACK, held until the sector is there
	if (ack_t != 0 && !(ack_t == ACK_LOW + 1'd1 && ack_hold && sector_busy)) ack_t <= ack_t - 1'd1;
	ack_n_q <= ~((ack_t != 0) && (ack_t <= ACK_LOW));

	if (pclk_q & ~pclk) begin
		dat_q <= ~on | ((bitcnt == 0) ? resp[0] : tx[0]);
		tx    <= {1'b1, (bitcnt == 0) ? resp[7:1] : tx[7:1]};
		if (bitcnt == 0 && rd_data) chk <= chk ^ resp;
	end

	if (~pclk_q & pclk) begin
		rx     <= rx_byte;
		bitcnt <= bitcnt + 1'd1;
		if (bitcnt == 3'd7 && on) begin
			last_rx  <= rx_byte;
			pos      <= pos + 1'd1;
			ack_t    <= ACK_ALL;
			ack_hold <= 1'b0;

			case (pos)
				8'd0: if (rx_byte != 8'h81 || sector_busy) begin on <= 1'b0; ack_t <= 0; end
				8'd1: case (rx_byte)
					8'h52:   kind <= READ;
					8'h57:   kind <= WRITE;
					8'h53:   kind <= GETID;
					default: begin on <= 1'b0; ack_t <= 0; end
				endcase
				8'd4: if (kind != GETID) begin
					card_addr[9:8] <= rx_byte[1:0];
					addr_valid     <= (rx_byte[7:2] == 0);
				end
				8'd5: if (kind != GETID) begin
					card_addr[7:0] <= rx_byte;
					idx            <= 0;
					chk            <= {6'd0, card_addr[9:8]} ^ rx_byte;
					if (is_rd && addr_valid) begin
						sector_slot <= serial_slot;
						sector_addr <= {card_addr[9:8], rx_byte};
						rd_tgl      <= ~rd_tgl;
					end
				end
				8'd6: if (is_rd) ack_hold <= 1'b1;
				8'd9: if (is_rd) chk <= addr_xor;
				default: ;
			endcase

			if (rd_data | wr_data) idx <= idx + 1'd1;
			if (wr_data) begin
				sw_we <= 1'b1;
				sw_a  <= idx;
				sw_d  <= rx_byte;
				chk   <= chk ^ rx_byte;
			end
			if (is_wr && pos == 8'd134) begin
				write_ok <= 1'b0;
				if (addr_valid && rx_byte == chk) begin
					write_ok           <= 1'b1;
					fresh[serial_slot] <= 1'b0;
					sector_slot        <= serial_slot;
					sector_addr        <= card_addr;
					wr_tgl             <= ~wr_tgl;
					ack_hold           <= 1'b1;
				end
			end

			// last byte, only a finished read is acknowledged
			if (pos == end_pos) begin
				if (is_rd && addr_valid) pos <= 0;
				else begin on <= 1'b0; ack_t <= 0; end
			end
		end
	end

	if (reset || !selected) begin
		pos        <= 0;
		on         <= 1'b1;
		bitcnt     <= 0;
		dat_q      <= 1'b1;
		ack_n_q    <= 1'b1;
		ack_t      <= 0;
		ack_hold   <= 1'b0;
		write_ok   <= 1'b0;
		addr_valid <= 1'b0;
	end
end

// DDR3 and SD card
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

// sector buffer, one byte lane (Quartus ignores ramstyle in a generate loop)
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
