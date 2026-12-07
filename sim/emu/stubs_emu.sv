// Stubs for an emu-level (PSX.sv) simulation: clocks and HPS come from the testbench top
module pll(input refclk, input rst, output outclk_0, output outclk_1, output outclk_2, output locked);
assign outclk_0 = emu_tb.tb_clk1x; assign outclk_1 = emu_tb.tb_clk2x; assign outclk_2 = emu_tb.tb_clk3x; assign locked = 1'b1;
endmodule
module pll2(input refclk, input rst, output outclk_0, input [63:0] reconfig_to_pll, output [63:0] reconfig_from_pll);
assign outclk_0 = emu_tb.tb_clkvid; assign reconfig_from_pll = 0;
endmodule
module pll_cfg(input mgmt_clk, input mgmt_reset, output mgmt_waitrequest, input mgmt_read, output [31:0] mgmt_readdata, input mgmt_write, input [5:0] mgmt_address, input [31:0] mgmt_writedata, output [63:0] reconfig_to_pll, input [63:0] reconfig_from_pll);
assign mgmt_waitrequest = 0; assign mgmt_readdata = 0; assign reconfig_to_pll = 0;
endmodule

module hps_io #(parameter CONF_STR="", WIDE=0, VDNUM=1, BLKSZ=2)
(
	input             clk_sys,
	inout      [45:0] HPS_BUS,
	inout      [35:0] EXT_BUS,
	output     [1:0]  buttons,
	output            forced_scandoubler,
	output     [31:0] joystick_0,
	output     [31:0] joystick_1,
	output     [15:0] joystick_l_analog_0, joystick_r_analog_0, joystick_l_analog_1, joystick_r_analog_1,
	output    [127:0] status,
	input      [15:0] status_menumask,
	output     [26:0] ioctl_addr,
	output     [15:0] ioctl_dout,
	output            ioctl_wr,
	output            ioctl_download,
	output     [15:0] ioctl_index,
	input             ioctl_wait,
	input      [31:0] sd_lba[VDNUM],
	input       [5:0] sd_blk_cnt[VDNUM],
	input   [VDNUM-1:0] sd_rd,
	input   [VDNUM-1:0] sd_wr,
	output  [VDNUM-1:0] sd_ack,
	output      [8:0] sd_buff_addr,
	output     [15:0] sd_buff_dout,
	input      [15:0] sd_buff_din[VDNUM],
	output            sd_buff_wr,
	output  [VDNUM-1:0] img_mounted,
	output            img_readonly,
	output     [63:0] img_size,
	inout      [21:0] gamma_bus
);
assign buttons = 0; assign forced_scandoubler = 0;
assign joystick_0 = 0; assign joystick_1 = 0;
assign joystick_l_analog_0 = 0; assign joystick_r_analog_0 = 0; assign joystick_l_analog_1 = 0; assign joystick_r_analog_1 = 0;
assign status = emu_tb.tb_status;
assign ioctl_addr = emu_tb.tb_ioctl_addr; assign ioctl_dout = emu_tb.tb_ioctl_dout;
assign ioctl_wr = emu_tb.tb_ioctl_wr; assign ioctl_download = emu_tb.tb_ioctl_download; assign ioctl_index = emu_tb.tb_ioctl_index;
assign sd_ack = 0; assign sd_buff_addr = 0; assign sd_buff_dout = 0; assign sd_buff_wr = 0;
assign img_mounted = 0; assign img_readonly = 0; assign img_size = 0;
assign gamma_bus[20:0] = {1'b0, clk_sys, 19'd0};   // [20]=clk_sys, gamma disabled
endmodule

module emu_tb
(
	input             tb_clk1x, tb_clk2x, tb_clkvid, tb_clk3x,
	input     [127:0] tb_status,
	input      [26:0] tb_ioctl_addr,
	input      [15:0] tb_ioctl_dout,
	input             tb_ioctl_wr, tb_ioctl_download,
	input      [15:0] tb_ioctl_index,
	output            tb_ioctl_wait,
	output            tb_hbl, tb_vbl, tb_hs, tb_ce,
	output     [23:0] tb_ov,
	output            CLK_VIDEO, CE_PIXEL,
	output      [7:0] VGA_R, VGA_G, VGA_B,
	output            VGA_HS, VGA_VS, VGA_DE,
	output            LED_USER,
	output      [1:0] LED_POWER, LED_DISK,
	input             DDRAM_BUSY,
	output      [7:0] DDRAM_BURSTCNT,
	output     [28:0] DDRAM_ADDR,
	input      [63:0] DDRAM_DOUT,
	input             DDRAM_DOUT_READY,
	output            DDRAM_RD,
	output     [63:0] DDRAM_DIN,
	output      [7:0] DDRAM_BE,
	output            DDRAM_WE
);
wire [45:0] HPS_BUS;
emu u_emu
(
	.CLK_50M(tb_clk1x), .RESET(1'b0), .HPS_BUS(HPS_BUS),
	.CLK_VIDEO(CLK_VIDEO), .CE_PIXEL(CE_PIXEL), .VIDEO_ARX(), .VIDEO_ARY(),
	.VGA_R(VGA_R), .VGA_G(VGA_G), .VGA_B(VGA_B), .VGA_HS(VGA_HS), .VGA_VS(VGA_VS), .VGA_DE(VGA_DE),
	.VGA_F1(), .VGA_SL(), .VGA_SCALER(), .VGA_DISABLE(),
	.HDMI_WIDTH(12'd1920), .HDMI_HEIGHT(12'd1080), .HDMI_FREEZE(), .HDMI_BLACKOUT(), .HDMI_BOB_DEINT(),
	.LED_USER(LED_USER), .LED_POWER(LED_POWER), .LED_DISK(LED_DISK), .BUTTONS(),
	.CLK_AUDIO(tb_clk1x), .AUDIO_L(), .AUDIO_R(), .AUDIO_S(), .AUDIO_MIX(),
	.ADC_BUS(), .SD_SCK(), .SD_MOSI(), .SD_MISO(1'b1), .SD_CS(), .SD_CD(1'b1),
	.DDRAM_CLK(), .DDRAM_BUSY(DDRAM_BUSY), .DDRAM_BURSTCNT(DDRAM_BURSTCNT), .DDRAM_ADDR(DDRAM_ADDR),
	.DDRAM_DOUT(DDRAM_DOUT), .DDRAM_DOUT_READY(DDRAM_DOUT_READY), .DDRAM_RD(DDRAM_RD),
	.DDRAM_DIN(DDRAM_DIN), .DDRAM_BE(DDRAM_BE), .DDRAM_WE(DDRAM_WE),
	.SDRAM_CLK(), .SDRAM_CKE(), .SDRAM_A(), .SDRAM_BA(), .SDRAM_DQ(), .SDRAM_DQML(), .SDRAM_DQMH(),
	.SDRAM_nCS(), .SDRAM_nCAS(), .SDRAM_nRAS(), .SDRAM_nWE(),
	.UART_CTS(1'b0), .UART_RTS(), .UART_RXD(1'b1), .UART_TXD(), .UART_DTR(), .UART_DSR(1'b0),
	.USER_IN(7'h7F), .USER_OUT(), .OSD_STATUS(1'b0)
);
assign tb_ioctl_wait = u_emu.ioctl_wait;
assign tb_hbl = u_emu.hbl; assign tb_vbl = u_emu.vbl; assign tb_hs = u_emu.hs; assign tb_ce = u_emu.ce_pix; assign tb_ov = {u_emu.r, u_emu.g, u_emu.b};
endmodule
