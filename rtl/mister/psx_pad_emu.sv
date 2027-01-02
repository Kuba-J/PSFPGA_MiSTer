// Digital pad / DualShock on the PS1 controller port
// Author: Kuba-J
//
// Protocol from "Controllers and Memory Cards" in psx-spx.
// License: GPLv2
module psx_pad_emu #(parameter ACK_DELAY = 550, parameter ACK_LEN = 100)
(
	input             clk,
	input             reset,
	input             enable,
	input             dualshock,      // 1 = DualShock, 0 = digital pad
	input             analog_pad,

	input      [16:0] joy,            // R L D U Tri Cir X Sq Sel Start L1 R1 L2 R2 L3 R3 Analog
	input      [15:0] stick_l,
	input      [15:0] stick_r,

	input             sel_n,
	input             pclk,
	input             cmd,
	output reg        dat,
	output reg        ack_n,
	output     [15:0] rumble
);

localparam [2:0] NO_MOTOR = 3'd7;
localparam [10:0] ACK_LOW = ACK_LEN + 1'd1, ACK_ALL = ACK_DELAY + ACK_LEN + 1'd1;

// stick range x 1.125
function automatic [7:0] axis(input signed [7:0] v);
	reg signed [12:0] s;
	begin
		s = v * 13'sd9;
		s = (s < 0) ? -((-s) >>> 3) : (s >>> 3);
		axis = ((s > 13'sd127) ? 8'h7F : (s < -13'sd128) ? 8'h80 : s[7:0]) ^ 8'h80;
	end
endfunction

wire        sticks = dualshock | analog_pad;
wire  [7:0] keys_l = ~{joy[1], joy[2], joy[0], joy[3], joy[9], joy[15] & sticks, joy[14] & sticks, joy[8]};
wire  [7:0] keys_h = ~{joy[7:4], joy[11:10], joy[13:12]};
wire [47:0] pad_data = {axis(stick_l[15:8]), axis(stick_l[7:0]), axis(stick_r[15:8]), axis(stick_r[7:0]), keys_h, keys_l};

// pad mode
reg         analog = 0, config_on = 0, locked = 0;
reg         joy_an_q = 0;
wire        combo    = &joy[13:10];
wire        now_cfg  = dualshock & config_on;
wire        now_an   = (dualshock & analog) | analog_pad;

// rumble
reg         rumble_on = 0;
reg  [47:0] map = 0;                  // command 4Dh
reg   [2:0] small_i = NO_MOTOR, large_i = NO_MOTOR;
reg         motor_s = 0;
reg   [7:0] motor_l = 0;
assign rumble = (reset | ~enable | ~dualshock | ~rumble_on) ? 16'd0 :
                {(motor_l >= 8'h38) ? motor_l : 8'h00, {8{motor_s}}};

// transfer
reg         clk_q;
reg         on;                       // pad is addressed
reg   [2:0] bits;
reg   [3:0] n;                        // byte number
reg   [7:0] in, out;
reg         cfg_t, an_t;              // mode for this transfer
reg   [7:0] op;
reg         par;                      // first parameter is not 0
reg  [10:0] ack_t;

wire  [7:0] in_w   = {cmd, in[7:1]};
wire        fall   = clk_q & ~pclk;
wire        rise   = ~clk_q & pclk;
wire        last   = (n == ((cfg_t | an_t) ? 4'd8 : 4'd4));
wire  [2:0] di     = n[2:0] - 3'd3;   // data byte

// answer to the command, first byte on the right
reg  [47:0] answer;
always @* begin
	case (op)
		8'h42:   answer = pad_data;
		8'h43:   answer = cfg_t ? 48'd0 : pad_data;
		8'h45:   answer = {8'h00, 8'h01, 8'h02, 7'd0, analog, 8'h02, 8'h01};
		8'h46:   answer = par ? 48'h14_01_01_01_00_00 : 48'h0A_00_02_01_00_00;
		8'h47:   answer = 48'h00_01_00_02_00_00;
		8'h4C:   answer = par ? 48'h00_00_07_00_00_00 : 48'h00_00_04_00_00_00;
		8'h4D:   answer = map;
		default: answer = 48'd0;
	endcase
	if (!dualshock) answer = pad_data;
end

wire [7:0] reply = (n == 4'd0) ? 8'hFF :
                   (n == 4'd1) ? (now_cfg ? 8'hF3 : now_an ? 8'h73 : 8'h41) :
                   (n == 4'd2) ? 8'h5A : answer[{di, 3'b000} +: 8];

wire known = (n == 4'd0) ? (in_w == 8'h01) :
             (n != 4'd1) ? 1'b1 :
             !dualshock  ? (in_w == 8'h42) :
                           (cfg_t || in_w == 8'h42 || in_w == 8'h43);

always @(posedge clk) begin
	clk_q    <= pclk;
	joy_an_q <= joy[16];

	if (dualshock & ~locked) begin
		if ((joy[16] & ~joy_an_q) | (combo & (joy[3] | joy[2]))) rumble_on <= 1'b0;
		if (joy[16] & ~joy_an_q) analog <= ~analog;
		if (combo & joy[3])      analog <= 1'b1;
		if (combo & joy[2])      analog <= 1'b0;
	end
	if (!rumble_on || small_i == NO_MOTOR) motor_s <= 1'b0;
	if (!rumble_on || large_i == NO_MOTOR) motor_l <= 8'h00;

	// ACK after every byte but the last
	if (ack_t != 0) ack_t <= ack_t - 1'd1;
	ack_n <= ~((ack_t != 0) && (ack_t <= ACK_LOW));

	if (fall) begin
		dat <= ~on | ((bits == 0) ? reply[0] : out[0]);
		out <= {1'b1, (bits == 0) ? reply[7:1] : out[7:1]};
		if (bits == 0) begin
			if (ack_t > ACK_LOW) ack_t <= 0;
			if (n == 4'd1) {cfg_t, an_t} <= {now_cfg, now_an};
		end
	end

	if (rise) begin
		in   <= in_w;
		bits <= bits + 1'd1;
		if (bits == 3'd7) begin
			n <= n + 1'd1;
			if (!known | last) on <= 1'b0;
			if (on & known) begin
				if (!last) ack_t <= ACK_ALL;
				if (n == 4'd1) begin
					op <= in_w;
					if (cfg_t && in_w == 8'h44) map <= '1;
					if (cfg_t && (in_w == 8'h44 || in_w == 8'h4D)) begin small_i <= NO_MOTOR; large_i <= NO_MOTOR; end
				end
				if (n == 4'd3) par <= |in_w;
				if (dualshock && n >= 4'd3) begin
					case (op)
						8'h42: if (rumble_on) begin
							if (small_i == di) motor_s <= in_w[0];
							if (large_i == di) motor_l <= in_w;
						end
						8'h43: if (n == 4'd3) begin config_on <= in_w[0]; rumble_on <= 1'b1; end
						8'h44: if (cfg_t) begin
							if (n == 4'd3) analog <= in_w[0];
							if (n == 4'd4) locked <= (in_w == 8'h03);
						end
						8'h4D: if (cfg_t) begin
							map[{di, 3'b000} +: 8] <= in_w;
							if (in_w == 8'h00) small_i <= di;
							if (in_w == 8'h01) large_i <= di;
						end
						default: ;
					endcase
				end
			end
		end
	end

	if (reset | sel_n | ~enable) begin
		on    <= 1'b1;
		bits  <= 0;
		n     <= 0;
		out   <= 8'hFF;
		dat   <= 1'b1;
		ack_n <= 1'b1;
		ack_t <= 0;
	end
	if (reset | ~dualshock) begin
		if (reset | sel_n | ~enable) begin
			analog <= 1'b0; config_on <= 1'b0; locked <= 1'b0; rumble_on <= 1'b0;
			map <= 0; small_i <= NO_MOTOR; large_i <= NO_MOTOR;
		end
	end
	if (reset | ~enable) begin motor_s <= 1'b0; motor_l <= 8'h00; end
end

endmodule
