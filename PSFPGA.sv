//============================================================================
//  PSFPGA for MiSTer, top level
//  Modified by: Kuba-J, 2026-2027
//
//  Based on PSX.sv from PSX_MiSTer
//  Copyright (C) 2019 Robert Peip
//  Port to MiSTer, Copyright (C) 2019 Sorgelig
//
//  Core: PS-FPGA (https://github.com/PS-FPGA/ps-fpga)
//    CPU, DMA, timers, IRQ, SIO, pad port, L2 cache - ultraembedded
//    GPU, GTE, SPU, MDEC                            - Laxer3a (Romain Piquois)
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//============================================================================

module emu
(
	`include "sys/emu_ports.vh"
);

assign HDMI_FREEZE    = 1'b0;
assign HDMI_BOB_DEINT = status[41];
assign HDMI_BLACKOUT  = 1'b1;          // Black Transitions: fixed On (OSD option removed)

assign ADC_BUS  = 'Z;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
// SDRAM: sound RAM of the Laxer SPU (driven inside psf_core)

assign AUDIO_S   = 1;
assign AUDIO_MIX = status[8:7];

// LED_USER: on until a BIOS (boot.rom) has been loaded, and while the memory card is saved
assign LED_DISK  = 2'b00;
assign LED_POWER = 2'b00;
assign BUTTONS   = 0;
assign VGA_SCALER= 0;

///////////////////////  CLOCK/RESET  ///////////////////////////////////

reg  isPal = 0;
wire bios_download, bios_loaded;

wire pll_locked;
wire clk_1x;
wire clk_2x;
wire clk_3x;
wire clk_vid;

pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_1x),
	.outclk_1(clk_2x),
	.outclk_2(clk_3x),
	.locked(pll_locked)
);

pll2 pll2
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_vid),
	.reconfig_to_pll(reconfig_to_pll),
	.reconfig_from_pll(reconfig_from_pll)
);

// Video clock: 53.693175 MHz NTSC, 53.203425 MHz PAL.
// VCO = 8x that from 50 MHz, so M = 8 and the fraction is (f * 8 / 50 - 8) * 2^32.
localparam [31:0] VID_FRAC_NTSC = 32'd2537930535;
localparam [31:0] VID_FRAC_PAL  = 32'd2201376898;

wire [63:0] reconfig_to_pll, reconfig_from_pll;
wire        vcfg_busy;
reg         vcfg_wr = 0;
reg   [5:0] vcfg_reg;
reg  [31:0] vcfg_val;

pll_cfg pll_cfg
(
	.mgmt_clk(CLK_50M),
	.mgmt_reset(0),
	.mgmt_waitrequest(vcfg_busy),
	.mgmt_read(0),
	.mgmt_readdata(),
	.mgmt_write(vcfg_wr),
	.mgmt_address(vcfg_reg),
	.mgmt_writedata(vcfg_val),
	.reconfig_to_pll(reconfig_to_pll),
	.reconfig_from_pll(reconfig_from_pll)
);

// Four register writes, each followed by a pause, whenever the region changes.
reg [1:0] pal_50 = 0;
reg       pal_set = 0;
reg [2:0] vcfg_step = 0;        // 0 = idle, 1..4 = next write
reg       vcfg_gap = 0;
always @(posedge CLK_50M) begin
	pal_50  <= {pal_50[0], isPal};
	vcfg_wr <= 0;
	if (pal_50[1] != pal_set) begin
		pal_set   <= pal_50[1];
		vcfg_step <= 3'd1;
		vcfg_gap  <= 0;
	end else if (vcfg_step != 0 && !vcfg_busy) begin
		vcfg_gap <= ~vcfg_gap;
		if (!vcfg_gap) begin
			vcfg_wr <= 1;
			case (vcfg_step)
				3'd1:    begin vcfg_reg <= 6'd0; vcfg_val <= 32'd0; end        // wait request mode
				3'd2:    begin vcfg_reg <= 6'd5; vcfg_val <= 32'h00404; end    // output divider 4 + 4
				3'd3:    begin vcfg_reg <= 6'd7; vcfg_val <= pal_set ? VID_FRAC_PAL : VID_FRAC_NTSC; end
				default: begin vcfg_reg <= 6'd2; vcfg_val <= 32'd0; end        // start
			endcase
		end else
			vcfg_step <= (vcfg_step == 3'd4) ? 3'd0 : vcfg_step + 1'd1;
	end
end

assign DDRAM_CLK = clk_2x;

//////////////////////////////////  HPS  ////////////////////////////////

// 0123456789ABCDEFGHIJKLMNOPQRSTUV 0123456789ABCDEFGHIJKLMNOPQRSTUV
`include "build_id.v"
parameter CONF_STR = {
	"PSFPGA;;",
	"S1,CUECHD,Load CD;",
	"F1,EXE,Load EXE;",
	"-;",
	"P3,Memory Cards;",
	"P3-;",
	"P3SC2,SAVMCD,Mount Memory Card 1;",
	"P3SC3,SAVMCD,Mount Memory Card 2;",
	"P3-;",
	"P3O[72],Memory Card 1,On,Off;",
	"P3O[73],Memory Card 2,On,Off;",
	"P3O[71],Memory Card Autosave,On,Off;",
	"P3O[66],SNAC Memory Card,Virtual,Real;",
	"P3-;",
	"P3RD,Save Memory Cards;",
	"-;",
	"O[40:39],System Type,Auto,NTSC-U,NTSC-J,PAL;",
	"O[47:45],Pad 1,DualShock,Digital,Analog,Off,SNAC;",
	"O[51:49],Pad 2,DualShock,Digital,Analog,Off,SNAC;",
	"-;",
	"P1,Video & Audio;",
	"P1-;",
	"P1O[33:32],Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	"P1O[35:34],Scale,Normal,V-Integer,Narrower HV-Integer,Wider HV-Integer;",
	"P1-;",
	"P1O[41],Deinterlacing,Weave,Bob;",
	"P1O[60],Sync 480i for HDMI,Off,On;",
	"P1-;",
	"P1O[8:7],Stereo Mix,None,25%,50%,100%;",
	"P1O[30],Reverb,On,Off;",
	"P2,Miscellaneous;",
	"P2-;",
	"P2O[42],CD Lid,Closed,Open;",
	"P2O[21],CD Fast Seek,Off,On;",
	`ifdef MISTER_FB
	"P2O[95:94],VRAM Viewer,Off,16-bit,24-bit;",
	`endif
	"-;",
	"R0,Reset;",
	"J1,Triangle,Circle,Cross,Square,Select,Start,L1,R1,L2,R2,L3,R3,Analog;",
	"jn,X,A,B,Y,Select,Start,L,R;",
	"V,v",`BUILD_DATE
};

wire  [35:0] EXT_BUS;
hps_ext hps_ext(.clk_sys(clk_1x), .EXT_BUS(EXT_BUS), .heartbeat());

wire   [1:0] buttons;
wire [127:0] status;

// Diagnostic VRAM viewer: the DDR arbiter prefixes the local byte address
// 0x03000000 with the 0x30000000 core window, giving physical 0x33000000.
// This is read-only and bypasses the display output. The game runs
// normally; the MiSTer scaler reads the live VRAM through its own DDR port.
`ifdef MISTER_FB
wire vram_view_24 = (status[95:94] == 2'd2);
assign FB_EN = (status[95:94] == 2'd1) || vram_view_24;
assign FB_BASE = 32'h33000000;
assign FB_FORMAT = vram_view_24 ? 5'b00101 : 5'b01100;
// 2048 bytes per row: 1024 RGB555 words or 682 complete RGB24 pixels.
// Do not display a partial pixel or cross into the next row in RGB24.
assign FB_WIDTH = vram_view_24 ? 12'd682 : 12'd1024;
assign FB_HEIGHT = 12'd512;
assign FB_STRIDE = 14'd2048;
assign FB_FORCE_BLANK = 1'b0;
`endif
wire         forced_scandoubler;
wire  [31:0] cd_hps_lba;
wire         cd_hps_req;
wire   [3:0] sd_ack;
wire   [6:0] mc_sd_lba;
wire   [1:0] mc_sd_rd, mc_sd_wr;
wire  [15:0] mc_sd_buff_din;
wire  [15:0] joy1_rumble, joy2_rumble;
wire   [8:0] sd_buff_addr;
wire  [15:0] sd_buff_dout;
wire         sd_buff_wr;
wire   [3:0] img_mounted;
wire         img_readonly;
wire  [63:0] img_size;
wire         ioctl_download;
wire  [26:0] ioctl_addr;
wire  [15:0] ioctl_dout;
wire         ioctl_wr;
wire   [7:0] ioctl_index;
wire         ioctl_wait;
wire  [21:0] gamma_bus;
wire  [31:0] joy0, joy1;
wire  [15:0] joy0_l, joy0_r, joy1_l, joy1_r;

hps_io #(.CONF_STR(CONF_STR), .WIDE(1), .VDNUM(4), .BLKSZ(3)) hps_io
(
	.clk_sys(clk_1x),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(EXT_BUS),

	.buttons(buttons),
	.forced_scandoubler(forced_scandoubler),

	.joystick_0(joy0),
	.joystick_1(joy1),
	.joystick_l_analog_0(joy0_l),
	.joystick_r_analog_0(joy0_r),
	.joystick_l_analog_1(joy1_l),
	.joystick_r_analog_1(joy1_r),

	.status(status),
	.status_menumask(16'd0),
	.joystick_0_rumble(joy1_rumble),
	.joystick_1_rumble(joy2_rumble),

	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wr(ioctl_wr),
	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),
	.ioctl_wait(ioctl_wait),

	.sd_lba('{32'd0, cd_hps_lba, {25'd0, mc_sd_lba}, {25'd0, mc_sd_lba}}),
	.sd_blk_cnt('{0, 0, 0, 0}),
	.sd_rd({mc_sd_rd, cd_hps_req, 1'b0}),
	.sd_wr({mc_sd_wr, 2'b00}),
	.sd_ack(sd_ack),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_din('{16'd0, 16'd0, mc_sd_buff_din, mc_sd_buff_din}),
	.sd_buff_wr(sd_buff_wr),

	.img_mounted(img_mounted),
	.img_readonly(img_readonly),
	.img_size(img_size),

	.gamma_bus(gamma_bus)
);

//////////////////////////  DOWNLOADS  //////////////////////////////////

// index 0 (+ region in bits 7:6) : BIOS, 1 : EXE, 251 : CD track info (sent by Main_MiSTer)
assign bios_download = ioctl_download & (ioctl_index[5:0] == 0);
wire exe_download = ioctl_download & (ioctl_index == 1);
reg  exe_download_1 = 0;
always @(posedge clk_1x) exe_download_1 <= exe_download;
wire exe_done = exe_download_1 & ~exe_download;
wire exe_busy;
wire cdinfo_download = ioctl_download & (ioctl_index == 251);

reg  [3:0] bios_slots = 0;     // which BIOS slots were loaded
assign     bios_loaded = |bios_slots;
reg        cdbios = 0, cdbios_new = 0;
reg        bios_download_1 = 0, cdinfo_download_1 = 0;

reg [31:0] cdinfo_data;
reg [26:0] cdinfo_addr;
reg        cdinfo_wr;

wire ld_busy;
assign ioctl_wait = ld_busy & (bios_download | exe_download);

always @(posedge clk_1x) begin
	bios_download_1   <= bios_download;
	cdinfo_download_1 <= cdinfo_download;
	cdinfo_wr         <= 0;

	if (bios_download && ioctl_wr) begin
		bios_slots[ioctl_index[7:6]] <= 1'b1;
		if (ioctl_index[7:6] == 2'b11) cdbios_new <= 1'b1;
	end

	if (cdinfo_download_1 & ~cdinfo_download) begin
		cdbios     <= cdbios_new;
		cdbios_new <= 1'b0;
	end

	if (cdinfo_download && ioctl_wr) begin
		if (~ioctl_addr[1]) begin
			cdinfo_data[15:0] <= ioctl_dout;
			cdinfo_addr       <= ioctl_addr;
		end else begin
			cdinfo_data[31:16] <= ioctl_dout;
			cdinfo_wr          <= 1;
		end
	end
end

wire [27:0] ld_addr = 28'h1C00000 + {7'd0, ioctl_index[7:6], ioctl_addr[18:0]};
// EXE file (with header) to expansion 1 1F001000h = DDR 0x1001000, at most 0xBFF000 bytes (BIOS at 0x1C00000)
wire [27:0] ld_addr_exe = 28'h1001000 + {4'd0, ioctl_addr[23:0]};
wire        ld_exe   = exe_download & ioctl_wr & (ioctl_addr[26:0] < 27'hBFF000);
wire        ld_wr    = (bios_download & ioctl_wr) | ld_exe;

// CD image
reg hasCD = 0;
always @(posedge clk_1x) if (img_mounted[1]) hasCD <= (img_size > 0);

// Two independent images; one mount settle timer and one autosave timer.
reg [1:0] mc_mounted = 0, mc_available = 0, mc_load = 0, mc_save = 0;
reg [24:0] mc_cnt = 0;
reg [26:0] mc_idle = 0;
reg        mc_osd_q = 0;
wire [1:0] mc_pending, mc_loaded;
wire       mc_saving;
reg  [1:0] mc_loaded1 = 0;
wire [1:0] mc_off = {status[73], status[72]};
always @(posedge clk_1x) begin
    mc_load <= 2'b00;
    mc_save <= 2'b00;
    mc_loaded1 <= mc_loaded;
    // One shared delay; mounting card 2 must not eject an already inserted card 1.
    if (|img_mounted[3:2]) mc_cnt <= 25'd0;
    else if ((|(mc_mounted & ~mc_available & ~mc_off)) && !(&mc_cnt)) mc_cnt <= mc_cnt + 1'd1;
    for (integer m = 0; m < 2; m = m + 1) begin
        if (img_mounted[m+2]) begin
            mc_available[m] <= 1'b0;
            mc_mounted[m] <= (img_size > 0);
            mc_load[m] <= (img_size > 0);
        end else if (mc_off[m] || !mc_mounted[m] || !mc_loaded1[m])
            mc_available[m] <= 1'b0;
        else if (&mc_cnt) mc_available[m] <= 1'b1;
    end
    mc_osd_q <= status[13];
    if (!(|mc_pending) || mc_saving || status[71]) mc_idle <= 27'd0;
    else if (&mc_idle) begin mc_save <= mc_pending; mc_idle <= 27'd0; end
    else mc_idle <= mc_idle + 1'd1;
    if (status[13] & ~mc_osd_q) mc_save <= 2'b11;
end

// Region: 0 = US, 1 = Japan, 2 = Europe. Auto takes it from the disc licence (1 = JP, 3 = EU).
wire [1:0] region_out;
wire [1:0] region_sel = (status[40:39] != 0) ? status[40:39] - 2'd1 :
                        (region_out == 2'd3) ? 2'd2 :
                        (region_out == 2'd1) ? 2'd1 : 2'd0;
reg  [1:0] region;
reg  [1:0] bios_sel;
always @(posedge clk_1x) begin
	region   <= region_sel;
	isPal    <= region_sel[1];
	// a BIOS in the game folder first, then the one of the region, then the US one
	bios_sel <= cdbios ? 2'd3 : bios_slots[region] ? region : 2'd0;
end

//////////////////////////  RESET  //////////////////////////////////////

wire resetFromCD;

reg        cd_reset_pend = 0;
reg [24:0] cd_reset_to   = 0;
reg        cd_mount_reset = 0;
always @(posedge clk_1x) begin
	cd_mount_reset <= 1'b0;
	if (cdinfo_download_1 & ~cdinfo_download & resetFromCD) begin
		cd_reset_pend <= 1'b1;
		cd_reset_to   <= 0;
	end else if (cd_reset_pend) begin
		cd_reset_to <= cd_reset_to + 1'd1;
		if (img_mounted[1] || &cd_reset_to) begin
			cd_reset_pend  <= 1'b0;
			cd_mount_reset <= 1'b1;
		end
	end
end
reg  [11:0] rst_cnt = 12'hFFF;
always @(posedge clk_1x) begin
	if (RESET | status[0] | buttons[1] | ~pll_locked |
	    (bios_download_1 & ~bios_download) | exe_done | exe_busy |
	    cd_mount_reset)
		rst_cnt <= 12'hFFF;
	else if (rst_cnt) rst_cnt <= rst_cnt - 1'd1;
end
wire reset      = |rst_cnt;
wire cpu_enable = bios_loaded & ~bios_download;

////////////////////////////  VIDEO  ////////////////////////////////////

assign CLK_VIDEO = clk_vid;
assign VGA_DISABLE = 1'b0;

wire       hs, vs, hbl, vbl, video_interlace, video_isPal;
wire [2:0] video_hResMode;         // 640, 512, 368, 320, 256
wire       ce_pix;
wire [7:0] r, g, b;

assign CE_PIXEL = ce_pix;
assign VGA_SL   = 0;

// Window of 1.1 x the nominal width, at a fixed place after hsync, so the picture keeps its
// size and position when a game moves the display area.
reg [9:0] win_first, win_last;
always @(*) case (video_hResMode)
	3'd0:    begin win_first = 10'd63; win_last = 10'd63 + 10'd704; end
	3'd1:    begin win_first = 10'd50; win_last = 10'd50 + 10'd563; end
	3'd2:    begin win_first = 10'd36; win_last = 10'd36 + 10'd405; end
	3'd3:    begin win_first = 10'd31; win_last = 10'd31 + 10'd352; end
	3'd4:    begin win_first = 10'd24; win_last = 10'd24 + 10'd281; end
	default: begin win_first = 10'd0;  win_last = 10'd0; end
endcase

// A longer vertical blank than this is shown as black lines, the scaler needs a stable picture.
wire [7:0] vb_limit  = video_isPal ? 8'd161 : 8'd135;
wire [8:0] lines_max = video_isPal ? 9'd287 : 9'd255;

reg [11:0] px = 0;                 // pixels since hsync
reg  [8:0] ln_cnt = 0;             // visible lines so far
reg  [8:0] ln_frame = 9'd240;      // visible lines of the last frame
reg  [7:0] vb_cnt = 0;             // blanked lines so far
reg        win_hs, win_vs, win_hb, win_vb, win_field, vbl_q;
reg [23:0] win_rgb;
wire       line_end = win_hs & ~hs;

always @(posedge CLK_VIDEO) if (ce_pix) begin
	win_hs    <= hs;
	win_vs    <= vs;
	win_field <= video_interlace;
	win_rgb   <= (hbl | vbl) ? 24'd0 : {r, g, b};
	vbl_q     <= vbl;
	win_vb    <= vbl && (vb_cnt <= vb_limit);

	px <= line_end ? 12'd0 : px + 1'd1;
	if (px == win_last)       win_hb <= 1;
	else if (px == win_first) win_hb <= 0;

	if (line_end && vbl)     begin if (!(&vb_cnt)) vb_cnt <= vb_cnt + 1'd1; end
	else if (vbl && ~vbl_q)  vb_cnt <= 0;

	if (vs & ~win_vs) begin
		ln_cnt   <= 0;
		ln_frame <= (ln_cnt < 9'd128) ? 9'd128 : (ln_cnt > lines_max) ? lines_max : ln_cnt;
	end else if (line_end && !vbl && !(&ln_cnt))
		ln_cnt <= ln_cnt + 1'd1;
end

// The window is 4:3 with 243.5 lines on NTSC and 288.3 on PAL. Fewer lines give a wider picture:
// ratio = (4/3 * 243.5) / lines, both sides times 8.
reg [11:0] aspect_x, aspect_y;
always @(posedge CLK_VIDEO) begin
	aspect_x <= video_isPal ? 12'd3075 : 12'd2597;
	aspect_y <= {ln_frame, 3'd0};
end

wire [1:0] ar = status[33:32];
video_freak video_freak
(
	.*,
	.VGA_DE_IN(VGA_DE),
	.VGA_DE(),

	.ARX((ar == 0) ? aspect_x : 12'(ar - 1'd1)),
	.ARY((ar == 0) ? aspect_y : 12'd0),
	.CROP_SIZE(0),
	.CROP_OFF(0),
	.SCALE(status[35:34])
);

wire gam_hb, gam_vb;
assign VGA_DE = ~(gam_hb | gam_vb);
assign VGA_F1 = win_field;

assign gamma_bus[21] = 1;
gamma_corr gamma
(
	.clk_sys(gamma_bus[20]),
	.clk_vid(CLK_VIDEO),
	.ce_pix(CE_PIXEL),

	.gamma_en(gamma_bus[19]),
	.gamma_wr(gamma_bus[18]),
	.gamma_wr_addr(gamma_bus[17:8]),
	.gamma_value(gamma_bus[7:0]),

	.HSync(win_hs),
	.VSync(win_vs),
	.HBlank(win_hb),
	.VBlank(win_vb),
	.RGB_in(win_rgb),

	.HSync_out(VGA_HS),
	.VSync_out(VGA_VS),
	.HBlank_out(gam_hb),
	.VBlank_out(gam_vb),
	.RGB_out({VGA_R, VGA_G, VGA_B})
);

//////////////////////////  CORE  ///////////////////////////////////////

wire [15:0] sound_l, sound_r;

psf_core psf_core
(
	.clk1x(clk_1x),
	.clk2x(clk_2x),
	.clkvid(clk_vid),
	.reset(reset),
	.cpu_enable(cpu_enable),

	.reverbOff(status[30]),
	.syncInterlace(status[60]),
	.fastCD(status[21]),
	.bios_sel(bios_sel),

	.ld_wr(ld_wr),
	.ld_addr(exe_download ? ld_addr_exe : ld_addr),
	.ld_data(ioctl_dout),
	.ld_busy(ld_busy),
	.exe_done(exe_done),
	.exe_busy(exe_busy),
	.clk3x(clk_3x),
	.SDRAM_DQ(SDRAM_DQ), .SDRAM_A(SDRAM_A), .SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH), .SDRAM_BA(SDRAM_BA),
	.SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE), .SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nCAS(SDRAM_nCAS),
	.SDRAM_CKE(SDRAM_CKE), .SDRAM_CLK(SDRAM_CLK),
`ifdef PSF_RAM_SDRAM2
	.SDRAM2_EN(SDRAM2_EN), .SDRAM2_CLK(SDRAM2_CLK), .SDRAM2_A(SDRAM2_A), .SDRAM2_BA(SDRAM2_BA), .SDRAM2_DQ(SDRAM2_DQ),
	.SDRAM2_nCS(SDRAM2_nCS), .SDRAM2_nCAS(SDRAM2_nCAS), .SDRAM2_nRAS(SDRAM2_nRAS), .SDRAM2_nWE(SDRAM2_nWE),
`endif

	.joy1(joy0[16:0]),
	.joy2(joy1[16:0]),
	.joy1_l(joy0_l), .joy1_r(joy0_r),
	.joy2_l(joy1_l), .joy2_r(joy1_r),
	.pad1_ds(status[47:45] == 3'd0),
	.pad1_an(status[47:45] == 3'd2),
	.pad2_an(status[51:49] == 3'd2),
	.pad2_ds(status[51:49] == 3'd0),
	.pad1_on(status[47:45] < 3'd3),
	.pad2_on(status[51:49] < 3'd3),
	.snac1_on(status[47:45] == 3'd4),
	.snac2_on(status[51:49] == 3'd4),
	.snac_mc_real(status[66]),
	.snac_csync(VGA_HS ^ VGA_VS),
	.snac_in(USER_IN),
	.snac_out(USER_OUT),

	.mc_available(mc_available),
	.mc_mounted(mc_mounted),
	.mc_load(mc_load),
	.mc_save(mc_save),
	.mc_pending(mc_pending),
	.mc_saving(mc_saving),
	.mc_loaded(mc_loaded),
	.mc_sd_rd(mc_sd_rd),
	.mc_sd_wr(mc_sd_wr),
	.mc_sd_lba(mc_sd_lba),
	.mc_sd_ack(sd_ack[3:2]),
	.mc_sd_buff_wr(sd_buff_wr),
	.mc_sd_buff_addr(sd_buff_addr),
	.mc_sd_buff_dout(sd_buff_dout),
	.mc_sd_buff_din(mc_sd_buff_din),
	.joy1_rumble(joy1_rumble),
	.joy2_rumble(joy2_rumble),

	.hasCD(hasCD),
	.LIDopen(status[42]),
	.region(region),
	.region_out(region_out),
	.cd_hps_req(cd_hps_req),
	.cd_hps_lba(cd_hps_lba),
	.cd_hps_ack(sd_ack[1]),
	.cd_hps_write(sd_buff_wr),
	.cd_hps_data(sd_buff_dout),
	.trackinfo_data(cdinfo_data),
	.trackinfo_addr(cdinfo_addr[10:2]),
	.trackinfo_write(cdinfo_wr),
	.resetFromCD(resetFromCD),

	.video_hsync(hs),
	.video_vsync(vs),
	.video_hblank(hbl),
	.video_vblank(vbl),
	.video_ce(ce_pix),
	.video_interlace(video_interlace),
	.video_r(r),
	.video_g(g),
	.video_b(b),
	.video_isPal(video_isPal),
	.video_hResMode(video_hResMode),

	.sound_out_left(sound_l),
	.sound_out_right(sound_r),

	.DDRAM_BUSY(DDRAM_BUSY),
	.DDRAM_BURSTCNT(DDRAM_BURSTCNT),
	.DDRAM_ADDR(DDRAM_ADDR),
	.DDRAM_DOUT(DDRAM_DOUT),
	.DDRAM_DOUT_READY(DDRAM_DOUT_READY),
	.DDRAM_RD(DDRAM_RD),
	.DDRAM_DIN(DDRAM_DIN),
	.DDRAM_BE(DDRAM_BE),
	.DDRAM_WE(DDRAM_WE)
);

assign LED_USER = bios_download | ~bios_loaded | mc_saving;
assign AUDIO_L = sound_l;
assign AUDIO_R = sound_r;

endmodule
