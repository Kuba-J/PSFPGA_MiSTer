// ---------------------------------------------------------------------------------------------
// psx_pad_emu : emulates a PSX controller on the serial pad lines that ps-fpga's controller port
//               (ctrl_mc_io) drives (SEL/CLK/CMD out, DAT/ACK in).
//
// Digital pad : host 01 42 00 00 00             pad FF 41 5A btnL btnH
// DualShock   : like PSX_MiSTer joypad_pad.vhd (digital mode ID 41h, analog mode ID 73h with 4 stick
//               bytes, config mode ID F3h with commands 43h/44h/45h/46h/47h/4Ch/4Dh). Starts in digital
//               mode like a real DualShock; the game (cmd 44h) or the Analog button switches the mode.
// /ACK low pulse after every byte except the last. Memory card accesses (81h) are left to psx_memcard.
//
// joy bits (MiSTer, CONF_STR J1 order):
//   0 R,1 L,2 D,3 U,4 Triangle,5 Circle,6 Cross,7 Square,8 Select,9 Start,10 L1,11 R1,12 L2,13 R2,
//   14 L3,15 R3,16 Analog
// ---------------------------------------------------------------------------------------------
module psx_pad_emu #(parameter ACK_DELAY = 550, parameter ACK_LEN = 100)   // ACK ~16 us after the byte (PSX_MiSTer: 550 clk1x)
(
	input             clk,
	input             reset,
	input             enable,
	input             dualshock,      // 1 = DualShock, 0 = digital pad
	input             analog_pad,

	input      [16:0] joy,
	input      [15:0] stick_l,        // MiSTer analog: [7:0] X, [15:8] Y, signed -128..127
	input      [15:0] stick_r,

	input             sel_n,
	input             pclk,
	input             cmd,
	output reg        dat,
	output reg        ack_n,
	output     [15:0] rumble
);

// PSX button word, active low
// low byte : Select L3 R3 Start Up Right Down Left
// high byte: L2 R2 L1 R1 Triangle Circle Cross Square
wire [15:0] buttons = ~{ joy[7], joy[6], joy[5], joy[4], joy[11], joy[10], joy[13], joy[12],
                         joy[1], joy[2], joy[0], joy[3], joy[9], joy[15] & (dualshock | analog_pad), joy[14] & (dualshock | analog_pad), joy[8] };

function automatic [7:0] stick8(input [7:0] v);
	reg signed [8:0] a;
	reg signed [8:0] q;
	begin
		a = {v[7], v};
		q = (a < 0) ? -((-a) >>> 3) : (a >>> 3);
		a = a + q;
		if (a > 9'sd127) a = 9'sd127;
		else if (a < -9'sd128) a = -9'sd128;
		stick8 = {~a[7], a[6:0]};
	end
endfunction
wire [7:0] lx  = stick8(stick_l[7:0]);
wire [7:0] ly  = stick8(stick_l[15:8]);
wire [7:0] rx_ = stick8(stick_r[7:0]);
wire [7:0] ry  = stick8(stick_r[15:8]);

reg  [2:0]  bitcnt;
reg  [3:0]  bytecnt;
reg  [7:0]  rx;
reg  [7:0]  tx;
reg         active;
reg         clk_q;
reg  [9:0]  ackcnt;
reg  [1:0]  ackstate;

// DualShock state (kept across transactions)
reg         ds_analog = 0;
reg         ds_config = 0;
reg         ds_lock   = 0;
reg         an_q      = 0;

reg         ds_rmode  = 0;           // rumble mode: set by 43h, cleared by a manual analog/digital switch
reg  [47:0] ds_rcfg   = 0;           // 4Dh configuration bytes (returned by the next 4Dh)
reg   [2:0] ds_ris    = 3'd7;        // 42h data byte driving the small motor (7 = none)
reg   [2:0] ds_ril    = 3'd7;        // 42h data byte driving the large motor (7 = none)
reg [7:0] motor_large = 0;
reg motor_small = 0;
// large motor starts at ~50h..60h and keeps spinning down to ~38h on a real DualShock
assign rumble = (!reset && enable && dualshock && ds_rmode) ?
                {(motor_large < 8'h38) ? 8'h00 : motor_large, {8{motor_small}}} : 16'd0;

// per transaction
reg  [7:0]  pcmd;            // host command (byte 1)
reg  [7:0]  p0;              // first parameter (byte 3)
reg         t_cfg, t_analog; // mode at the start of the transaction

wire        cfg_now    = dualshock & ds_config;
wire        analog_now = (dualshock & ds_analog) | analog_pad;
wire [7:0]  id_now     = cfg_now ? 8'hF3 : analog_now ? 8'h73 : 8'h41;
wire        long_t     = t_cfg | t_analog;                 // 6 data bytes
wire [3:0]  last_byte  = long_t ? 4'd8 : 4'd4;
wire [2:0]  k          = bytecnt[2:0] - 3'd3;              // data byte index (bytecnt 3..8)
wire        is_read    = (pcmd == 8'h42) || (pcmd == 8'h43 && !t_cfg) || !dualshock;
wire [7:0]  rxb        = {cmd, rx[7:1]};                   // byte just received

reg  [7:0]  resp;
always @* begin
	resp = 8'hFF;
	if (bytecnt == 4'd0)      resp = 8'hFF;
	else if (bytecnt == 4'd1) resp = id_now;
	else if (bytecnt == 4'd2) resp = 8'h5A;
	else if (is_read) begin
		case (k)
			3'd0: resp = buttons[7:0];
			3'd1: resp = buttons[15:8];
			3'd2: resp = rx_;
			3'd3: resp = ry;
			3'd4: resp = lx;
			default: resp = ly;
		endcase
	end else begin
		resp = 8'h00;
		case (pcmd)
			8'h45: case (k) 3'd0: resp = 8'h01; 3'd1: resp = 8'h02; 3'd2: resp = {7'd0, ds_analog}; 3'd3: resp = 8'h02; 3'd4: resp = 8'h01; default: resp = 8'h00; endcase
			8'h46: if (p0 == 8'h00) case (k) 3'd2: resp = 8'h01; 3'd3: resp = 8'h02; 3'd5: resp = 8'h0A; default: resp = 8'h00; endcase
			       else             case (k) 3'd2: resp = 8'h01; 3'd3: resp = 8'h01; 3'd4: resp = 8'h01; 3'd5: resp = 8'h14; default: resp = 8'h00; endcase
			8'h47: case (k) 3'd2: resp = 8'h02; 3'd4: resp = 8'h01; default: resp = 8'h00; endcase
			8'h4C: case (k) 3'd3: resp = (p0 == 8'h00) ? 8'h04 : 8'h07; default: resp = 8'h00; endcase
			8'h4D: case (k)
                3'd0: resp = ds_rcfg[0 +: 8];
                3'd1: resp = ds_rcfg[8 +: 8];
                3'd2: resp = ds_rcfg[16 +: 8];
                3'd3: resp = ds_rcfg[24 +: 8];
                3'd4: resp = ds_rcfg[32 +: 8];
                3'd5: resp = ds_rcfg[40 +: 8];
                default: resp = 8'hFF;
            endcase
			default: resp = 8'h00;
		endcase
	end
end

always @(posedge clk) begin
	clk_q <= pclk;

	// Analog button toggles the mode (unless the game locked it)
	an_q <= joy[16];
	if (joy[16] & ~an_q & dualshock & ~ds_lock) begin ds_analog <= ~ds_analog; ds_rmode <= 1'b0; end
	if (dualshock & ~ds_lock & joy[10] & joy[11] & joy[12] & joy[13] & joy[3]) begin ds_analog <= 1'b1; ds_rmode <= 1'b0; end
	if (dualshock & ~ds_lock & joy[10] & joy[11] & joy[12] & joy[13] & joy[2]) begin ds_analog <= 1'b0; ds_rmode <= 1'b0; end
	// Stop inactive/unmapped motors, including after a manual mode switch.
	if (!ds_rmode || ds_ris == 3'd7) motor_small <= 1'b0;
	if (!ds_rmode || ds_ril == 3'd7) motor_large <= 8'h00;

	if (reset | sel_n | ~enable) begin
		bitcnt   <= 3'd0;
		bytecnt  <= 4'd0;
		active   <= 1'b1;            // armed for the next transaction
		dat      <= 1'b1;
		ack_n    <= 1'b1;
		ackstate <= 2'd0;
		tx       <= 8'hFF;
		if (reset | ~dualshock) begin ds_analog <= 1'b0; ds_config <= 1'b0; ds_lock <= 1'b0;
			ds_rmode <= 1'b0; ds_rcfg <= 48'd0; ds_ris <= 3'd7; ds_ril <= 3'd7; motor_small <= 1'b0; motor_large <= 8'd0; end
		if (~enable) begin motor_small <= 1'b0; motor_large <= 8'd0; end
	end else begin
		// falling edge : put next bit on DAT
		if (clk_q & ~pclk) begin
			if (active) begin
				if (bitcnt == 3'd0) begin
					if (ackstate == 2'd1) ackstate <= 2'd0;   // never ACK into a running byte
					tx  <= {1'b1, resp[7:1]};
					dat <= resp[0];
					if (bytecnt == 4'd1) begin t_cfg <= cfg_now; t_analog <= analog_now; end
				end else begin
					dat <= tx[0];
					tx  <= {1'b1, tx[7:1]};
				end
			end else begin
				dat <= 1'b1;
			end
		end

		// rising edge : sample CMD
		if (~clk_q & pclk) begin
			rx     <= rxb;
			bitcnt <= bitcnt + 1'd1;
			if (bitcnt == 3'd7) begin
				// byte complete
				if (active) begin
					if (bytecnt == 4'd0 && rxb != 8'h01)
						active <= 1'b0;                                   // not for a pad
					else if (bytecnt == 4'd1 && dualshock && !t_cfg && rxb != 8'h42 && rxb != 8'h43)
						active <= 1'b0;                                   // DualShock: only 42h/43h outside config mode
					else if (bytecnt == 4'd1 && !dualshock && rxb != 8'h42)
						active <= 1'b0;
					else begin
						if (bytecnt != last_byte) begin
							ackstate <= 2'd1;
							ackcnt   <= ACK_DELAY[9:0];
						end else
							active <= 1'b0;
						if (bytecnt == 4'd1) begin
							pcmd <= rxb;
							if (dualshock && t_cfg && rxb == 8'h44) begin ds_rcfg <= {48{1'b1}}; ds_ris <= 3'd7; ds_ril <= 3'd7; end
							if (dualshock && t_cfg && rxb == 8'h4D) begin ds_ris <= 3'd7; ds_ril <= 3'd7; end
						end
						if (dualshock && bytecnt >= 4'd3 && bytecnt <= 4'd8) begin
							if (pcmd == 8'h42 && ds_rmode) begin
								if (ds_ris == k) motor_small <= rxb[0];
								if (ds_ril == k) motor_large <= rxb;
							end
							if (pcmd == 8'h4D && t_cfg) begin
								case (k)
                                    3'd0: ds_rcfg[0 +: 8] <= rxb;
                                    3'd1: ds_rcfg[8 +: 8] <= rxb;
                                    3'd2: ds_rcfg[16 +: 8] <= rxb;
                                    3'd3: ds_rcfg[24 +: 8] <= rxb;
                                    3'd4: ds_rcfg[32 +: 8] <= rxb;
                                    3'd5: ds_rcfg[40 +: 8] <= rxb;
                                    default: ;
                                endcase
								if (rxb == 8'h00) ds_ris <= k;
								if (rxb == 8'h01) ds_ril <= k;
							end
						end
						if (bytecnt == 4'd3 && dualshock && pcmd == 8'h43) ds_rmode <= 1'b1;
						if (bytecnt == 4'd3) begin
							p0 <= rxb;
							// mode changes take effect for the next transaction
							if (dualshock && pcmd == 8'h43) ds_config <= rxb[0];
							if (dualshock && pcmd == 8'h44 && t_cfg) ds_analog <= rxb[0];
						end
						if (bytecnt == 4'd4 && dualshock && pcmd == 8'h44 && t_cfg)
							ds_lock <= (rxb == 8'h03);
					end
				end
				bytecnt <= bytecnt + 1'd1;
			end
		end

		// ACK pulse
		case (ackstate)
			2'd1: if (ackcnt == 0) begin ack_n <= 1'b0; ackcnt <= ACK_LEN[9:0]; ackstate <= 2'd2; end else ackcnt <= ackcnt - 1'd1;
			2'd2: if (ackcnt == 0) begin ack_n <= 1'b1; ackstate <= 2'd0; end else ackcnt <= ackcnt - 1'd1;
			default: ;
		endcase
	end
end

endmodule
