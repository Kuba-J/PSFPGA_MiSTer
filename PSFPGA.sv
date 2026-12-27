//============================================================================
//  PSX (PS-FPGA based) for MiSTer
//
//  System      : PS-FPGA (https://github.com/PS-FPGA/ps-fpga)
//                CPU, timers, IRQ, SIO, pad port, L2 cache       - ultraembedded
//                GPU, GTE, SPU, MDEC                            - Laxer3a (Romain Piquois)
//  Added from PSX_MiSTer (https://github.com/MiSTer-devel/PSX_MiSTer, Robert Peip):
//                DMA controller, CD-ROM (cd_top), video output (gpu_videoout),
//                rewritten in Verilog
//  MiSTer port : SDRAM / DDR3 controllers, device adapters, pad emulation, memory cards,
//                this top level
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

wire [63:0] reconfig_to_pll;
wire [63:0] reconfig_from_pll;
wire        cfg_waitrequest;
reg         cfg_write;
reg   [5:0] cfg_address;
reg  [31:0] cfg_data;

pll_cfg pll_cfg
(
	.mgmt_clk(CLK_50M),
	.mgmt_reset(0),
	.mgmt_waitrequest(cfg_waitrequest),
	.mgmt_read(0),
	.mgmt_readdata(),
	.mgmt_write(cfg_write),
	.mgmt_address(cfg_address),
	.mgmt_writedata(cfg_data),
	.reconfig_to_pll(reconfig_to_pll),
	.reconfig_from_pll(reconfig_from_pll)
);

// video clock: NTSC / PAL (same values as PSX_MiSTer)
always @(posedge CLK_50M) begin : cfg_block
	reg pald = 0, pald2 = 0;
	reg [3:0] state = 0;

	pald  <= isPal;
	pald2 <= pald;

	cfg_write <= 0;
	if(pald2 != pald) state <= 1;

	if(!cfg_waitrequest) begin
		if(state) state<=state+1'd1;
		case(state)
			1: begin cfg_address <= 0; cfg_data <= 0;    cfg_write <= 1; end
			3: begin cfg_address <= 5; cfg_data <= 1028; cfg_write <= 1; end
			5: begin cfg_address <= 7; cfg_data <= pald2 ? 2201376898 : 2537930535; cfg_write <= 1; end
			7: begin cfg_address <= 2; cfg_data <= 0;    cfg_write <= 1; end
		endcase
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
// This is read-only and bypasses the PSX videoout/linebuffer. The game runs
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
reg   [31:0] sd_lba1;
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

// region / BIOS selection (same scheme as PSX_MiSTer)
wire [1:0] region_out;
reg  [1:0] region;
reg  [1:0] bios_sel;
always @(posedge clk_1x) begin
	case(status[40:39])
		0: case(region_out)
				1:       begin region <= 2'b01; isPal <= 0; end   // JP
				3:       begin region <= 2'b10; isPal <= 1; end   // EU
				default: begin region <= 2'b00; isPal <= 0; end   // US / unknown
			endcase
		1: begin region <= 2'b00; isPal <= 0; end
		2: begin region <= 2'b01; isPal <= 0; end
		3: begin region <= 2'b10; isPal <= 1; end
	endcase
	if (cdbios)                    bios_sel <= 2'b11;
	else if (bios_slots[region])   bios_sel <= region;
	else                           bios_sel <= 2'b00;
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

wire hs, vs, hbl, vbl, video_interlace, video_isPal;

wire [2:0] video_hResMode;

wire ce_pix;
wire [7:0] r,g,b;

wire hack_480p = 1'b0;

typedef struct {
	logic [7:0] red;
	logic [7:0] green;
	logic [7:0] blue;
	logic       hs;
	logic       vs;
	logic       hb;
	logic       vb;
	logic       interlace;
} vid_info;

vid_info video_aspect;
vid_info video_gamma;

assign CE_PIXEL = ce_pix;
assign VGA_R    = video_gamma.red;
assign VGA_G    = video_gamma.green;
assign VGA_B    = video_gamma.blue;
assign VGA_VS   = video_gamma.vs;
assign VGA_HS   = video_gamma.hs;
assign VGA_DE   = ~(video_gamma.vb | video_gamma.hb);
assign VGA_F1   =  video_aspect.interlace;
assign VGA_SL = 0;
logic [11:0] aspect_x, aspect_y;

wire [1:0] ar = status[33:32];
video_freak video_freak
(
	.*,
	.VGA_DE_IN(VGA_DE),
	.VGA_DE(),

	.ARX((!ar) ? ((status[54:53] == 1) ? 3 : (status[54:53] == 2) ? 5 : (status[54:53] == 3) ? 16 : aspect_x) : (ar - 1'd1)),
	.ARY((!ar) ? ((status[54:53] == 1) ? 2 : (status[54:53] == 2) ? 3 : (status[54:53] == 3) ?  9 : aspect_y) : 12'd0),
	.CROP_SIZE(0),
	.CROP_OFF(0),
	.SCALE(status[35:34])
);

// Res  Div Padding
// 256  10  +25
// 320  8   +32
// 368  7   +37
// 512  5   +51
// 640  4   +64

localparam reg [23:0] aspect_ratio_lut_ntsc[128] = '{
    24'h37015B, 24'h2B4113, 24'h1A10A7, 24'hEB45EF, 24'hA00411, 24'hF8365B, 24'hA31435, 24'h6A42C3,
    24'h85D381, 24'hF8F691, 24'h581257, 24'h1860A7, 24'hFD56D4, 24'h6EF303, 24'h497202, 24'hDA1601,
    24'hF8D6E6, 24'h8513B7, 24'hB014F3, 24'h3C51B5, 24'h3971A3, 24'hC02583, 24'hD09606, 24'h4E1245,
    24'hFEF776, 24'hC555D0, 24'hBD559D, 24'hE686E1, 24'hF7C771, 24'hC4F5F4, 24'h655315, 24'hB5158B,
    24'h2C015B, 24'h1750B9, 24'hC74637, 24'hF857CB, 24'h89B459, 24'h800411, 24'hC87668, 24'hA21536,
    24'hFB3820, 24'h443238, 24'hE17761, 24'hFD3856, 24'h207113, 24'h204113, 24'h3941EB, 24'hE6F7C8,
    24'h28015B, 24'hD55745, 24'hD21733, 24'hE9F810, 24'hC0A6AD, 24'h99955A, 24'hA0359D, 24'h7FF482,
    24'hD5B792, 24'hE5C82F, 24'hF558C9, 24'h35D1F0, 24'h6EF404, 24'h93155A, 24'h5BF35D, 24'h9F75DD,
    24'h6E0411, 24'h2DF1B5, 24'h44D292, 24'h1160A7, 24'hB4F6D4, 24'hD49810, 24'hD057F1, 24'h91B595,
    24'hB006C7, 24'hF959A6, 24'hE338D6, 24'hC1378D, 24'hC557C0, 24'hF579B0, 24'h7E1500, 24'hABD6D9,
    24'hFE3A2E, 24'hD3D886, 24'h54736A, 24'hFF3A5E, 24'hE19935, 24'hF42A03, 24'h356233, 24'hFEBA8B,
    24'h957637, 24'hEFAA03, 24'h43F2DA, 24'hA6F70A, 24'h20015B, 24'h24D191, 24'h72E4E9, 24'hC1E853,
    24'hDC097D, 24'hD09909, 24'hFE8B13, 24'hD5E959, 24'hFEFB31, 24'h2B81EB, 24'h8A5620, 24'h2B91F0,
    24'h2AF1EB, 24'hD3F982, 24'hED9AB4, 24'h163101, 24'h724531, 24'hDCBA12, 24'hC50907, 24'hFB7B92,
    24'h580411, 24'hFDDBC7, 24'hAA77F1, 24'hD259D7, 24'h2ED233, 24'h2431B5, 24'hC1992B, 24'h20F191,
    24'h7665A7, 24'h42D334, 24'hD09A0A, 24'hF17BAB, 24'hFFFC6B, 24'h6B653B, 24'h5153FA, 24'hFD9C73
};

localparam reg [23:0] aspect_ratio_lut_pal[160] = '{
    24'hE8F4D9, 24'h41015D, 24'h40815D, 24'h8EB30A, 24'hF8D557, 24'h1C009B, 24'h1CB0A0, 24'h473190,
    24'h711280, 24'hCEF49C, 24'hD734D4, 24'hCAC495, 24'h4791A1, 24'hF695A7, 24'hC7549A, 24'hC31489,
    24'hAEB417, 24'hB8C45B, 24'hA2C3DD, 24'hBCF484, 24'hD2E513, 24'hC2A4B7, 24'hEFF5DA, 24'h85D349,
    24'h18809B, 24'h0C9050, 24'hF59626, 24'hE595C9, 24'h35C15D, 24'hF81655, 24'h0EC061, 24'hEA160D,
    24'h68D2BA, 24'hD735A2, 24'h4731E0, 24'hE9A631, 24'hDC35DF, 24'h6D12ED, 24'h96D412, 24'hB87502,
    24'hCFF5AE, 24'h73732C, 24'hF1D6AF, 24'h7CA377, 24'h30C15D, 24'hA7A4B7, 24'h5C629D, 24'h3941A1,
    24'h4A221F, 24'hF5B712, 24'hD5F631, 24'h8ED428, 24'h8BC417, 24'hE236A8, 24'hA854FB, 24'hEAE6FD,
    24'hD73670, 24'hD5666B, 24'hFD97AB, 24'hA8751F, 24'hCDA649, 24'hCE1655, 24'h5C92DC, 24'h3BC1DB,
    24'hAEB574, 24'hB5A5B3, 24'hFE8807, 24'h2B015D, 24'h13009B, 24'hB6F5DC, 24'hA5E557, 24'hC7D677,
    24'hD1A6D1, 24'h099050, 24'hEF37DB, 24'hB8C619, 24'h25B140, 24'h4FD2A9, 24'hE1978E, 24'hD7373E,
    24'h28515D, 24'hE437C1, 24'hD35737, 24'hF4D866, 24'hF97899, 24'h42724D, 24'h5572F9, 24'h27015D,
    24'hCF0745, 24'h6D83DD, 24'hFFB910, 24'hE35818, 24'hEB2869, 24'hB1565F, 24'hF3F8CE, 24'hE05822,
    24'h10A09B, 24'hEFF8C7, 24'h9E35D0, 24'h87B502, 24'hBAF6EE, 24'hD7D809, 24'hD7380C, 24'hF59939,
    24'h2E31BE, 24'hE0B883, 24'h6B8417, 24'h93F5A7, 24'h09E061, 24'hE3B8C6, 24'hBCE74F, 24'h2FC1DB,
    24'h22F15D, 24'h818513, 24'h5ED3BB, 24'hFF3A15, 24'h5AB399, 24'hB52737, 24'hF0199A, 24'hEE5992,
    24'hBDB7A6, 24'hC74811, 24'h3FD298, 24'h77F4E5, 24'h4552D7, 24'h1390CE, 24'hE4D973, 24'h25B190,
    24'h91960F, 24'hBBD7D9, 24'h20815D, 24'h788513, 24'h20415D, 24'h9BF69E, 24'h8EB614, 24'h8435A7,
    24'hF8DAAE, 24'h9B26AF, 24'h0E009B, 24'h8EA631, 24'h1CB140, 24'h1B112F, 24'hD05925, 24'hD1F940,
    24'h89060F, 24'hD7098B, 24'h88060F, 24'h4172ED, 24'hD739A8, 24'hDBE9E7, 24'h656495, 24'hFF8B97,
    24'hD1A98B, 24'hA6D79F, 24'hB4E84B, 24'hEC7AE1, 24'hFF1BC7, 24'h5C944A, 24'hC31912, 24'hEE8B21
};

logic [11:0] h_pos, v_pos, vb_pos, v_total;
logic [11:0] hb_start_lut[8];
logic [11:0] hb_end_lut[8];
logic [11:0] hb_start, hb_end;

// FIXME: this should be adjusted if hsync changes size to maintain center
assign hb_start_lut = '{12'd63,  12'd50,  12'd36,  12'd31,  12'd24,  12'd0, 12'd0, 12'd0};
assign hb_end_lut =   '{12'd767, 12'd613, 12'd441, 12'd383, 12'd305, 12'd0, 12'd0, 12'd0};

always_comb begin
	hb_start = hb_start_lut[video_hResMode];
	hb_end = hb_end_lut[video_hResMode];
end

always_ff @(posedge CLK_VIDEO) if (CE_PIXEL) begin
	logic old_vb;
	old_vb <= vbl;
	video_aspect.hs <= hs;
	video_aspect.vs <= vs;
	video_aspect.vb <= vbl;
	video_aspect.interlace <= video_interlace;
	video_aspect.red <= (vbl || hbl) ? 8'd0 : r;
	video_aspect.green <= (vbl || hbl) ? 8'd0 : g;
	video_aspect.blue <= (vbl || hbl) ? 8'd0 : b;
	{aspect_x, aspect_y} <= video_isPal ? aspect_ratio_lut_pal[v_total] : aspect_ratio_lut_ntsc[v_total];


	h_pos <= h_pos + 1'd1;
	if (~old_vb && vbl)
		vb_pos <= 0;

	if (video_aspect.hs && ~hs) begin
		h_pos <= 0;
		if (~vbl)
			v_pos <= v_pos + 1'd1;
		else
			vb_pos <= vb_pos + 1'd1;
	end

	if (~video_aspect.vs && vs) begin
		v_pos <= 0;

		if (v_pos < 128)
			v_total <= 6'd0;
		else if (video_isPal && v_pos > 287)
			v_total <= 8'd159;
		else if (~video_isPal && v_pos > 255)
			v_total <= 7'd127;
		else
			v_total <= v_pos - 8'd128;
	end

	if (vb_pos > (video_isPal ? 161 : 135))
		video_aspect.vb <= 0;

	if (h_pos == hb_start)
		video_aspect.hb <= 0;
	if (h_pos == hb_end)
		video_aspect.hb <= 1;
	if (hack_480p || (status[54:53] > 0))   // Fixed HBlank: fixed On (OSD option removed)
		video_aspect.hb <= hbl;

end

assign gamma_bus[21] = 1;
gamma_corr gamma(
	.clk_sys(gamma_bus[20]),
	.clk_vid(CLK_VIDEO),
	.ce_pix(CE_PIXEL),

	.gamma_en(gamma_bus[19]),
	.gamma_wr(gamma_bus[18]),
	.gamma_wr_addr(gamma_bus[17:8]),
	.gamma_value(gamma_bus[7:0]),

	.HSync(video_aspect.hs),
	.VSync(video_aspect.vs),
	.HBlank(video_aspect.hb),
	.VBlank(video_aspect.vb),
	.RGB_in({video_aspect.red,video_aspect.green,video_aspect.blue}),

	.HSync_out(video_gamma.hs),
	.VSync_out(video_gamma.vs),
	.HBlank_out(video_gamma.hb),
	.VBlank_out(video_gamma.vb),
	.RGB_out({video_gamma.red,video_gamma.green,video_gamma.blue})
);





//////////////////////////  CORE  ///////////////////////////////////////

wire [15:0] sound_l, sound_r;
wire [10:0] DisplayWidth;
wire  [9:0] DisplayHeight;

psf_core psf_core
(
	.clk1x(clk_1x),
	.clk2x(clk_2x),
	.clkvid(clk_vid),
	.reset(reset),
	.cpu_enable(cpu_enable),

	.pal60(1'b0),            // PAL 60Hz hack: removed
	.reverbOff(status[30]),
	.syncInterlace(status[60]),
	.fixedVBlank(1'b1),      // Fixed VBlank: fixed On (OSD option removed)
	.hCrop(1'b1),            // Horizontal crop: fixed On (OSD option removed)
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
	.video_DisplayWidth(DisplayWidth),
	.video_DisplayHeight(DisplayHeight),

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
