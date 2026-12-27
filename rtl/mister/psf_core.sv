// ---------------------------------------------------------------------------------------------
// psf_core : PS-FPGA system (ultraembedded CPU/DMA/peripherals + Laxer3a GPU/GTE) completed
//            with PSX_MiSTer (Robert Peip) SPU, MDEC, CD-ROM and display output, running on
//            the MiSTer DDR3 memory.
//
// Clocks : clk1x 33.8688 MHz (system), clk2x 67.7376 MHz (DDR3, parts of SPU/MDEC/video),
//          clkvid (video output, from the PSX_MiSTer video PLL)
//
// DDR3 map (byte offsets inside the core's 256MB window):
//   0x0000000 main RAM (2MB, mirrored by ps-fpga mem_remap)
//   0x1000000 expansion 1 / 0x1C00000 BIOS (512KB)
//   0x3000000 VRAM (1MB)
//   0x3480000 memory card 1 (128KB)
//   0x34A0000 memory card 2 (128KB)
//
// License: GPLv2 (PSX_MiSTer, PS-FPGA GPU/GTE), BSD (ultraembedded parts) - see README
// ---------------------------------------------------------------------------------------------
module psf_core
(
	input             clk1x,
	input             clk2x,
	input             clkvid,
	input             clk3x,          // 101.6 MHz, SDRAM for the Laxer SPU
	input             reset,          // clk1x domain, synchronous
	input             cpu_enable,     // release CPU (after BIOS was loaded)

	// options
	input             pal60,
	input             reverbOff,
	input             fixedVBlank,
	input             syncInterlace,
	input             hCrop,
	input             fastCD,
`ifdef PSF_RAM_SDRAM2
	input             SDRAM2_EN,
	output            SDRAM2_CLK,
	output     [12:0] SDRAM2_A,
	output      [1:0] SDRAM2_BA,
	inout      [15:0] SDRAM2_DQ,
	output            SDRAM2_nCS,
	output            SDRAM2_nCAS,
	output            SDRAM2_nRAS,
	output            SDRAM2_nWE,
`endif
	input       [1:0] bios_sel,       // which of the 4 loaded BIOS images is mapped to 1FC00000h

	// BIOS / memory loader (clk1x): one 16 bit word per ld_wr, ld_busy while writing
	input             ld_wr,
	input      [27:0] ld_addr,        // byte address in the DDR map above
	input      [15:0] ld_data,
	output            ld_busy,

	// EXE side-load (clk1x): exe_done pulses after the EXE file was written to 0x1001000
	// (expansion 1 at 1F001000h); exe_busy while the loader stub is written (hold reset)
	input             exe_done,
	output            exe_busy,

	// SDRAM module (sound RAM of the Laxer SPU)
	inout      [15:0] SDRAM_DQ,
	output     [12:0] SDRAM_A,
	output            SDRAM_DQML,
	output            SDRAM_DQMH,
	output      [1:0] SDRAM_BA,
	output            SDRAM_nCS,
	output            SDRAM_nWE,
	output            SDRAM_nRAS,
	output            SDRAM_nCAS,
	output            SDRAM_CKE,
	output            SDRAM_CLK,

	// pads (MiSTer joystick bits)
	input      [16:0] joy1,
	input      [16:0] joy2,
	input      [15:0] joy1_l, joy1_r,   // analog sticks (MiSTer signed X/Y)
	input      [15:0] joy2_l, joy2_r,
	input             pad1_ds,          // DualShock on port 1
	input             pad1_an,
	input             pad2_an,
	input             pad2_ds,
	input             pad1_on,
	input             pad2_on,

	// SNAC: real controllers and memory cards on the user port
	input             snac1_on,
	input             snac2_on,
	input             snac_mc_real,     // 1 = real memory card on the SNAC port
	input             snac_csync,
	input       [6:0] snac_in,
	output reg  [6:0] snac_out = 7'h7F,

	// memory card 1 (port 1), hps_io SD slot (clk1x signals)
	input       [1:0] mc_available,
	input       [1:0] mc_mounted,
	input       [1:0] mc_load,
	input       [1:0] mc_save,
	output      [1:0] mc_pending,
	output            mc_saving,
	output      [1:0] mc_loaded,
	output      [1:0] mc_sd_rd,
	output      [1:0] mc_sd_wr,
	output      [6:0] mc_sd_lba,
	input       [1:0] mc_sd_ack,
	input             mc_sd_buff_wr,
	input       [8:0] mc_sd_buff_addr,
	input      [15:0] mc_sd_buff_dout,
	output     [15:0] mc_sd_buff_din,

	output     [15:0] joy1_rumble,
	output     [15:0] joy2_rumble,

	// CD-ROM (HPS streaming, same protocol as the official PSX core)
	input             hasCD,
	input             LIDopen,
	input       [1:0] region,
	output      [1:0] region_out,
	output            cd_hps_req,
	output     [31:0] cd_hps_lba,
	input             cd_hps_ack,
	input             cd_hps_write,
	input      [15:0] cd_hps_data,
	input      [31:0] trackinfo_data,
	input       [8:0] trackinfo_addr,
	input             trackinfo_write,
	output            resetFromCD,

	// video (clkvid)
	output            video_hsync,
	output            video_vsync,
	output            video_hblank,
	output            video_vblank,
	output            video_ce,
	output            video_interlace,
	output      [7:0] video_r,
	output      [7:0] video_g,
	output      [7:0] video_b,
	output            video_isPal,
	output      [2:0] video_hResMode,
	output     [10:0] video_DisplayWidth,
	output      [9:0] video_DisplayHeight,

	// audio (clk1x)
	output     [15:0] sound_out_left,
	output     [15:0] sound_out_right,

	// MiSTer DDR3 (clk2x)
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

// ----------------------------------------------------------------------------- clocks / resets
reg clk1xToggle = 0, clk1xToggle2x = 0, clk2xIndex = 0;
always @(posedge clk1x) clk1xToggle <= ~clk1xToggle;
always @(posedge clk2x) begin
	clk1xToggle2x <= clk1xToggle;
	clk2xIndex    <= (clk1xToggle2x == clk1xToggle);
end

reg reset2x;
always @(posedge clk2x) reset2x <= reset;

wire main_clear_enabled;
reg main_clear_req = 0;
wire main_clear_ack;
reg [1:0] main_clear_ack_sync = 0;
reg main_clear_pending = 1;
always @(posedge clk1x) begin
	main_clear_ack_sync <= {main_clear_ack_sync[0], main_clear_ack};
	if (reset) main_clear_pending <= 1'b1;
	else if (!main_clear_enabled) main_clear_pending <= 1'b0;
	else if (main_clear_pending && (main_clear_req == main_clear_ack_sync[1])) begin
		main_clear_req <= ~main_clear_req;
		main_clear_pending <= 1'b0;
	end
end
wire system_reset = reset || (main_clear_enabled &&
    (main_clear_pending || (main_clear_req != main_clear_ack_sync[1])));
wire exe_take;        // EXE side-load hook used (see EXE side-load below)
reg  exe_armed = 0;
reg system_reset2x = 1;
always @(posedge clk2x) system_reset2x <= system_reset;

// ----------------------------------------------------------------------------- DDR arbiter
localparam NCL = 6;   // 0 video, 1 SPU, 2 VRAM (GPU), 3 main (CPU/DMA), 4 loader, 5 memory card
wire [NCL-1:0]    c_req, c_gnt, c_rd, c_we, c_ready;
wire [NCL*28-1:0] c_addr;
wire [NCL*8-1:0]  c_burst, c_be;
wire [NCL*64-1:0] c_din;
wire [63:0]       c_dout;
wire              c_busy;
wire              mc_sector_urgent;

ddr_arb #(.N(NCL)) u_arb
(
	.clk(clk2x), .reset(reset2x),
	.c_req(c_req), .card_urgent(mc_sector_urgent), .c_gnt(c_gnt), .c_addr(c_addr), .c_burst(c_burst), .c_rd(c_rd), .c_we(c_we),
	.c_din(c_din), .c_be(c_be), .c_dout(c_dout), .c_dout_ready(c_ready), .c_busy(c_busy),
	.DDRAM_BUSY(DDRAM_BUSY), .DDRAM_BURSTCNT(DDRAM_BURSTCNT), .DDRAM_ADDR(DDRAM_ADDR),
	.DDRAM_DOUT(DDRAM_DOUT), .DDRAM_DOUT_READY(DDRAM_DOUT_READY), .DDRAM_RD(DDRAM_RD),
	.DDRAM_DIN(DDRAM_DIN), .DDRAM_BE(DDRAM_BE), .DDRAM_WE(DDRAM_WE)
);

// video client never writes
assign c_we[0]       = 1'b0;
assign c_din[0*64 +: 64] = 64'd0;
assign c_be [0*8  +: 8]  = 8'hFF;

// ----------------------------------------------------------------------------- PS-FPGA system
// AXI main
wire          axi_awready, axi_wready, axi_bvalid, axi_arready, axi_rvalid, axi_rlast;
wire  [1:0]   axi_bresp, axi_rresp;
wire  [3:0]   axi_bid, axi_rid;
wire [255:0]  axi_rdata;
wire          axi_awvalid, axi_wvalid, axi_wlast, axi_bready, axi_arvalid, axi_rready;
wire [31:0]   axi_awaddr, axi_araddr, axi_wstrb;
wire  [3:0]   axi_awid, axi_arid;
wire  [7:0]   axi_awlen, axi_arlen;
wire  [1:0]   axi_awburst, axi_arburst;
wire [255:0]  axi_wdata;
// AXI VRAM
wire          vaxi_awready, vaxi_wready, vaxi_bvalid, vaxi_arready, vaxi_rvalid, vaxi_rlast;
wire  [1:0]   vaxi_bresp, vaxi_rresp;
wire  [3:0]   vaxi_bid, vaxi_rid;
wire [255:0]  vaxi_rdata;
wire          vaxi_awvalid, vaxi_wvalid, vaxi_wlast, vaxi_bready, vaxi_arvalid, vaxi_rready;
wire [31:0]   vaxi_awaddr, vaxi_araddr, vaxi_wstrb;
wire  [3:0]   vaxi_awid, vaxi_arid;
wire  [7:0]   vaxi_awlen, vaxi_arlen;
wire  [1:0]   vaxi_awburst, vaxi_arburst;
wire [255:0]  vaxi_wdata;

// timing
wire          tm_hblank, tm_vblank, tm_field, tm_dotclk, tm_pal, tm_stat31, tm_stat13;

// pads
wire          joy1_sel, joy1_clk, joy1_cmd, joy1_dat, joy1_ack;
wire          joy2_sel, joy2_clk, joy2_cmd, joy2_dat, joy2_ack;
wire          mc_tx_hold;
reg           snac_irq10 = 0;

// GP1 snoop
wire          gp1_write;
wire        ram_awvalid, ram_wvalid, ram_wlast, ram_bready, ram_arvalid, ram_rready;
wire [31:0] ram_awaddr, ram_araddr, ram_wdata, ram_rdata;
wire  [3:0] ram_awid, ram_arid, ram_wstrb, ram_bid, ram_rid;
wire  [7:0] ram_awlen, ram_arlen;
wire        ram_awready, ram_wready, ram_bvalid, ram_arready, ram_rvalid, ram_rlast;
`ifdef PSF_RAM_SDRAM1
wire        ram2_en = 1'b1;                                // main RAM always in the (shared) SDRAM module
`elsif PSF_RAM_SDRAM2
reg         ram2_en = 0;
always @(posedge clk1x) if (reset) ram2_en <= SDRAM2_EN;   // decided at reset, never in the middle of a transaction
`else
wire        ram2_en = 1'b0;
`endif
assign main_clear_enabled = ram2_en;
wire [31:0]   dbg_pc;
wire          dbg_inhibit;
wire [31:0]   dbg_io_addr, dbg_io_data;
wire  [4:0]   dbg_dma;
wire [21:0]   dbg_irq;
wire [31:0]   gp1_data;

// devices
wire [31:0] spu_cfg_addr, spu_cfg_data_wr, spu_cfg_data_rd, spu_m2p_data, spu_p2m_data;
wire  [3:0] spu_cfg_sel;
wire        spu_cfg_stb, spu_cfg_cyc, spu_cfg_we, spu_cfg_stall, spu_cfg_ack, spu_cfg_err, spu_irq;
wire        spu_m2p_valid, spu_m2p_accept, spu_m2p_dreq, spu_p2m_accept, spu_p2m_dreq, spu_p2m_valid;

wire [31:0] mdec_cfg_addr, mdec_cfg_data_wr, mdec_cfg_data_rd, mdec_m2p_data, mdec_p2m_data;
wire        mdec_cfg_stb, mdec_cfg_we, mdec_cfg_stall, mdec_cfg_ack;
wire        mdec_m2p_valid, mdec_m2p_accept, mdec_m2p_dreq, mdec_p2m_accept, mdec_p2m_dreq, mdec_p2m_valid;

wire [31:0] cd_cfg_addr, cd_cfg_data_wr, cd_cfg_data_rd, cd_p2m_data, cd_dma_bs;
wire  [3:0] cd_cfg_sel;
wire        cd_cfg_stb, cd_cfg_cyc, cd_cfg_we, cd_cfg_stall, cd_cfg_ack, cd_cfg_err, cd_irq;
wire        cd_p2m_accept, cd_dma_en, cd_p2m_dreq, cd_p2m_valid;

`ifndef PSF_NOCORE
psf_top
#(
	 .CLK_FREQ(33868800)
	,.BAUDRATE(1000000)
	,.UART_SPEED(1000000)
	,.VRAM_BASE(32'h3000000)
)
u_psf
(
	 .clk_i(clk1x)
	,.clk_gpu_i(clk2x)
	,.gpu_timing_pal_i(region == 2'b10)
	,.rst_gpu_i(system_reset2x)
	,.gpu_bus_slot_i(clk2xIndex)
	,.rst_i(system_reset)
	,.ram_en_i(ram2_en)
	,.ram_awvalid_o(ram_awvalid), .ram_awaddr_o(ram_awaddr), .ram_awid_o(ram_awid), .ram_awlen_o(ram_awlen)
	,.ram_wvalid_o(ram_wvalid), .ram_wdata_o(ram_wdata), .ram_wstrb_o(ram_wstrb), .ram_wlast_o(ram_wlast), .ram_bready_o(ram_bready)
	,.ram_arvalid_o(ram_arvalid), .ram_araddr_o(ram_araddr), .ram_arid_o(ram_arid), .ram_arlen_o(ram_arlen), .ram_rready_o(ram_rready)
	,.ram_awready_i(ram_awready), .ram_wready_i(ram_wready), .ram_bvalid_i(ram_bvalid), .ram_bid_i(ram_bid)
	,.ram_arready_i(ram_arready), .ram_rvalid_i(ram_rvalid), .ram_rdata_i(ram_rdata), .ram_rid_i(ram_rid), .ram_rlast_i(ram_rlast)
	,.dbg_txd_i(1'b1)
	,.uart_rx_i(1'b1)

	,.axi_awready_i(axi_awready), .axi_wready_i(axi_wready), .axi_bvalid_i(axi_bvalid), .axi_bresp_i(axi_bresp), .axi_bid_i(axi_bid)
	,.axi_arready_i(axi_arready), .axi_rvalid_i(axi_rvalid), .axi_rdata_i(axi_rdata), .axi_rresp_i(axi_rresp), .axi_rid_i(axi_rid), .axi_rlast_i(axi_rlast)
	,.axi_awvalid_o(axi_awvalid), .axi_awaddr_o(axi_awaddr), .axi_awid_o(axi_awid), .axi_awlen_o(axi_awlen), .axi_awburst_o(axi_awburst)
	,.axi_wvalid_o(axi_wvalid), .axi_wdata_o(axi_wdata), .axi_wstrb_o(axi_wstrb), .axi_wlast_o(axi_wlast), .axi_bready_o(axi_bready)
	,.axi_arvalid_o(axi_arvalid), .axi_araddr_o(axi_araddr), .axi_arid_o(axi_arid), .axi_arlen_o(axi_arlen), .axi_arburst_o(axi_arburst), .axi_rready_o(axi_rready)

	,.axi_vram_awready_i(vaxi_awready), .axi_vram_wready_i(vaxi_wready), .axi_vram_bvalid_i(vaxi_bvalid), .axi_vram_bresp_i(vaxi_bresp), .axi_vram_bid_i(vaxi_bid)
	,.axi_vram_arready_i(vaxi_arready), .axi_vram_rvalid_i(vaxi_rvalid), .axi_vram_rdata_i(vaxi_rdata), .axi_vram_rresp_i(vaxi_rresp), .axi_vram_rid_i(vaxi_rid), .axi_vram_rlast_i(vaxi_rlast)
	,.axi_vram_awvalid_o(vaxi_awvalid), .axi_vram_awaddr_o(vaxi_awaddr), .axi_vram_awid_o(vaxi_awid), .axi_vram_awlen_o(vaxi_awlen), .axi_vram_awburst_o(vaxi_awburst)
	,.axi_vram_wvalid_o(vaxi_wvalid), .axi_vram_wdata_o(vaxi_wdata), .axi_vram_wstrb_o(vaxi_wstrb), .axi_vram_wlast_o(vaxi_wlast), .axi_vram_bready_o(vaxi_bready)
	,.axi_vram_arvalid_o(vaxi_arvalid), .axi_vram_araddr_o(vaxi_araddr), .axi_vram_arid_o(vaxi_arid), .axi_vram_arlen_o(vaxi_arlen), .axi_vram_arburst_o(vaxi_arburst), .axi_vram_rready_o(vaxi_rready)

	// unused CD-ROM AXI port (ps-fpga game store)
	,.axi_cdrom_awready_i(1'b1), .axi_cdrom_wready_i(1'b1), .axi_cdrom_bvalid_i(1'b0), .axi_cdrom_bresp_i(2'b0), .axi_cdrom_bid_i(4'b0)
	,.axi_cdrom_arready_i(1'b1), .axi_cdrom_rvalid_i(1'b0), .axi_cdrom_rdata_i(256'b0), .axi_cdrom_rresp_i(2'b0), .axi_cdrom_rid_i(4'b0), .axi_cdrom_rlast_i(1'b0)
	,.axi_cdrom_awvalid_o(), .axi_cdrom_awaddr_o(), .axi_cdrom_awid_o(), .axi_cdrom_awlen_o(), .axi_cdrom_awburst_o()
	,.axi_cdrom_wvalid_o(), .axi_cdrom_wdata_o(), .axi_cdrom_wstrb_o(), .axi_cdrom_wlast_o(), .axi_cdrom_bready_o()
	,.axi_cdrom_arvalid_o(), .axi_cdrom_araddr_o(), .axi_cdrom_arid_o(), .axi_cdrom_arlen_o(), .axi_cdrom_arburst_o(), .axi_cdrom_rready_o()

	,.joy1_dat_i(joy1_dat), .joy1_ack_i(joy1_ack), .joy2_dat_i(joy2_dat), .joy2_ack_i(joy2_ack)
	,.joy1_mc_hold_i(mc_tx_hold), .joy_snac_i({snac2_on, snac1_on}), .joy_irq10_i(snac_irq10)
	,.joy1_sel_o(joy1_sel), .joy1_clk_o(joy1_clk), .joy1_cmd_o(joy1_cmd)
	,.joy2_sel_o(joy2_sel), .joy2_clk_o(joy2_clk), .joy2_cmd_o(joy2_cmd)

	,.display_field_i(tm_field), .display_stat31_i(tm_stat31), .display_stat13_i(tm_stat13), .display_hblank_i(tm_hblank), .display_vblank_i(tm_vblank), .display_dotclk_i(tm_dotclk)
	,.display_res_x_o(), .display_res_y_o(), .display_x_o(), .display_y_o(), .display_interlaced_o(), .display_pal_o()

	,.gpio_in_i(32'b0)
	,.cdrom_ext_cfg_data_rd_i(32'b0), .cdrom_ext_cfg_ack_i(1'b0), .cdrom_ext_cfg_stall_i(1'b0), .cdrom_ext_irq_i(1'b0)
	,.dbg_rxd_o(), .uart_tx_o(), .i2s_sck_o(), .i2s_sdata_o(), .i2s_ws_o(), .cdrom_tx_o(), .gpio_out_o()
	,.cdrom_ext_cfg_addr_o(), .cdrom_ext_cfg_data_wr_o(), .cdrom_ext_cfg_stb_o(), .cdrom_ext_cfg_we_o()

	,.cpu_enable_i({31'b0, cpu_enable})
	,.exe_hook_i(exe_armed)
	,.exe_hook_take_o(exe_take)
	,.gpu_allow480i_i(1'b1)          // 480i: draw only the hidden field (hardware behaviour)
	,.dbg_pc_o(dbg_pc), .dbg_inhibit_o(dbg_inhibit)
	,.dbg_io_addr_o(dbg_io_addr), .dbg_io_data_o(dbg_io_data), .dbg_dma_o(dbg_dma), .dbg_irq_o(dbg_irq)
	,.gp1_write_o(gp1_write), .gp1_data_o(gp1_data)

	,.spu_cfg_addr_o(spu_cfg_addr), .spu_cfg_data_wr_o(spu_cfg_data_wr), .spu_cfg_stb_o(spu_cfg_stb), .spu_cfg_cyc_o(spu_cfg_cyc)
	,.spu_cfg_sel_o(spu_cfg_sel), .spu_cfg_we_o(spu_cfg_we), .spu_m2p_valid_o(spu_m2p_valid), .spu_m2p_data_o(spu_m2p_data)
	,.spu_p2m_accept_o(spu_p2m_accept), .spu_cfg_data_rd_i(spu_cfg_data_rd), .spu_cfg_stall_i(spu_cfg_stall), .spu_cfg_ack_i(spu_cfg_ack)
	,.spu_cfg_err_i(spu_cfg_err), .spu_irq_i(spu_irq), .spu_m2p_dreq_i(spu_m2p_dreq), .spu_m2p_accept_i(spu_m2p_accept)
	,.spu_p2m_dreq_i(spu_p2m_dreq), .spu_p2m_valid_i(spu_p2m_valid), .spu_p2m_data_i(spu_p2m_data)

	,.mdec_cfg_addr_o(mdec_cfg_addr), .mdec_cfg_data_wr_o(mdec_cfg_data_wr), .mdec_cfg_stb_o(mdec_cfg_stb), .mdec_cfg_we_o(mdec_cfg_we)
	,.mdec_m2p_valid_o(mdec_m2p_valid), .mdec_m2p_data_o(mdec_m2p_data), .mdec_p2m_accept_o(mdec_p2m_accept)
	,.mdec_cfg_data_rd_i(mdec_cfg_data_rd), .mdec_cfg_ack_i(mdec_cfg_ack), .mdec_cfg_stall_i(mdec_cfg_stall)
	,.mdec_m2p_dreq_i(mdec_m2p_dreq), .mdec_m2p_accept_i(mdec_m2p_accept), .mdec_p2m_dreq_i(mdec_p2m_dreq)
	,.mdec_p2m_valid_i(mdec_p2m_valid), .mdec_p2m_data_i(mdec_p2m_data)

	,.cdrom_cfg_addr_o(cd_cfg_addr), .cdrom_cfg_data_wr_o(cd_cfg_data_wr), .cdrom_cfg_stb_o(cd_cfg_stb), .cdrom_cfg_cyc_o(cd_cfg_cyc)
	,.cdrom_cfg_sel_o(cd_cfg_sel), .cdrom_cfg_we_o(cd_cfg_we), .cdrom_p2m_accept_o(cd_p2m_accept), .cdrom_p2m_dma_en_o(cd_dma_en)
	,.cdrom_p2m_dma_bs_o(cd_dma_bs), .cdrom_cfg_data_rd_i(cd_cfg_data_rd), .cdrom_cfg_stall_i(cd_cfg_stall), .cdrom_cfg_ack_i(cd_cfg_ack)
	,.cdrom_cfg_err_i(cd_cfg_err), .cdrom_irq_i(cd_irq), .cdrom_p2m_dreq_i(cd_p2m_dreq), .cdrom_p2m_valid_i(cd_p2m_valid)
	,.cdrom_p2m_data_i(cd_p2m_data)
);
`else
assign axi_awvalid = '0;
assign axi_awaddr = '0;
assign axi_awid = '0;
assign axi_awlen = '0;
assign axi_awburst = '0;
assign axi_wvalid = '0;
assign axi_wdata = '0;
assign axi_wstrb = '0;
assign axi_wlast = '0;
assign axi_bready = '0;
assign axi_arvalid = '0;
assign axi_araddr = '0;
assign axi_arid = '0;
assign axi_arlen = '0;
assign axi_arburst = '0;
assign axi_rready = '0;
assign vaxi_awvalid = '0;
assign vaxi_awaddr = '0;
assign vaxi_awid = '0;
assign vaxi_awlen = '0;
assign vaxi_awburst = '0;
assign vaxi_wvalid = '0;
assign vaxi_wdata = '0;
assign vaxi_wstrb = '0;
assign vaxi_wlast = '0;
assign vaxi_bready = '0;
assign vaxi_arvalid = '0;
assign vaxi_araddr = '0;
assign vaxi_arid = '0;
assign vaxi_arlen = '0;
assign vaxi_arburst = '0;
assign vaxi_rready = '0;
assign joy1_sel = '0;
assign joy1_clk = '0;
assign joy1_cmd = '0;
assign joy2_sel = '0;
assign joy2_clk = '0;
assign joy2_cmd = '0;
assign gp1_write = '0;
assign gp1_data = '0;
assign spu_cfg_addr = '0;
assign spu_cfg_data_wr = '0;
assign spu_cfg_stb = '0;
assign spu_cfg_cyc = '0;
assign spu_cfg_sel = '0;
assign spu_cfg_we = '0;
assign spu_m2p_valid = '0;
assign spu_m2p_data = '0;
assign spu_p2m_accept = '0;
assign mdec_cfg_addr = '0;
assign mdec_cfg_data_wr = '0;
assign mdec_cfg_stb = '0;
assign mdec_cfg_we = '0;
assign mdec_m2p_valid = '0;
assign mdec_m2p_data = '0;
assign mdec_p2m_accept = '0;
assign cd_cfg_addr = '0;
assign cd_cfg_data_wr = '0;
assign cd_cfg_stb = '0;
assign cd_cfg_cyc = '0;
assign cd_cfg_sel = '0;
assign cd_cfg_we = '0;
assign cd_p2m_accept = '0;
assign cd_dma_en = '0;
assign cd_dma_bs = '0;
`endif

// ----------------------------------------------------------------------------- memory bridges
// BIOS images are stored at 0x1C00000 + n*0x80000 (n = region slot), reads of the BIOS
// window are redirected to the selected image
wire [31:0] axi_araddr_bios = (axi_araddr[27:19] == 9'h038) ? {axi_araddr[31:21], bios_sel, axi_araddr[18:0]} : axi_araddr;

`ifdef PSF_RAM_SDRAM1

// main RAM and SPU sound RAM in the one SDRAM module (second module not needed)
sdram_shared u_axi_ram
(
	.clk_axi(clk1x), .rst_axi(system_reset),
	.axi_awvalid_i(ram_awvalid), .axi_awaddr_i(ram_awaddr), .axi_awid_i(ram_awid), .axi_awlen_i(ram_awlen),
	.axi_wvalid_i(ram_wvalid), .axi_wdata_i(ram_wdata), .axi_wstrb_i(ram_wstrb), .axi_wlast_i(ram_wlast), .axi_bready_i(ram_bready),
	.axi_arvalid_i(ram_arvalid), .axi_araddr_i(ram_araddr), .axi_arid_i(ram_arid), .axi_arlen_i(ram_arlen), .axi_rready_i(ram_rready),
	.axi_awready_o(ram_awready), .axi_wready_o(ram_wready), .axi_bvalid_o(ram_bvalid), .axi_bid_o(ram_bid),
	.axi_arready_o(ram_arready), .axi_rvalid_o(ram_rvalid), .axi_rdata_o(ram_rdata), .axi_rid_o(ram_rid), .axi_rlast_o(ram_rlast),
	.spu_reset(system_reset), .clear_req(main_clear_req), .clear_ack(main_clear_ack),
	.spu_adr(spuram_adr), .spu_rd(spuram_rd), .spu_wr(spuram_wr), .spu_wdata(spuram_wdata), .spu_rdata(spuram_rdata),
	.spu_idle_win(spuram_idle),
	.clk3x(clk3x),
	.SDRAM_DQ(SDRAM_DQ), .SDRAM_A(SDRAM_A), .SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH), .SDRAM_BA(SDRAM_BA),
	.SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE), .SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nCAS(SDRAM_nCAS),
	.SDRAM_CKE(SDRAM_CKE), .SDRAM_CLK(SDRAM_CLK)
);

`elsif PSF_RAM_SDRAM2

wire [12:0] r2_a;
wire  [1:0] r2_ba;
wire        r2_clk, r2_ncs, r2_nwe, r2_nras, r2_ncas;
axi32_sdram u_axi_ram
(
	.clk_axi(clk1x), .rst_axi(system_reset),
	.axi_awvalid_i(ram_awvalid), .axi_awaddr_i(ram_awaddr), .axi_awid_i(ram_awid), .axi_awlen_i(ram_awlen),
	.axi_wvalid_i(ram_wvalid), .axi_wdata_i(ram_wdata), .axi_wstrb_i(ram_wstrb), .axi_wlast_i(ram_wlast), .axi_bready_i(ram_bready),
	.axi_arvalid_i(ram_arvalid), .axi_araddr_i(ram_araddr), .axi_arid_i(ram_arid), .axi_arlen_i(ram_arlen), .axi_rready_i(ram_rready),
	.axi_awready_o(ram_awready), .axi_wready_o(ram_wready), .axi_bvalid_o(ram_bvalid), .axi_bid_o(ram_bid),
	.axi_arready_o(ram_arready), .axi_rvalid_o(ram_rvalid), .axi_rdata_o(ram_rdata), .axi_rid_o(ram_rid), .axi_rlast_o(ram_rlast),
	.clk3x(clk3x), .sd_en(SDRAM2_EN), .clear_req(main_clear_req), .clear_ack(main_clear_ack),
	.SDRAM_DQ(SDRAM2_DQ), .SDRAM_A(r2_a), .SDRAM_BA(r2_ba),
	.SDRAM_nCS(r2_ncs), .SDRAM_nWE(r2_nwe), .SDRAM_nRAS(r2_nras), .SDRAM_nCAS(r2_ncas),
	.SDRAM_CLK(r2_clk)
);
// no module (SDRAM2_EN = 0): all SDRAM2 pins high-Z, as sys/emu_ports.vh asks (DQ: see sd_en)
assign SDRAM2_A    = SDRAM2_EN ? r2_a    : 13'hZZZZ;
assign SDRAM2_BA   = SDRAM2_EN ? r2_ba   : 2'bZZ;
assign SDRAM2_CLK  = r2_clk;          // altddio_out .oe(sd_en) tristates it
assign SDRAM2_nCS  = SDRAM2_EN ? r2_ncs  : 1'bZ;
assign SDRAM2_nWE  = SDRAM2_EN ? r2_nwe  : 1'bZ;
assign SDRAM2_nRAS = SDRAM2_EN ? r2_nras : 1'bZ;
assign SDRAM2_nCAS = SDRAM2_EN ? r2_ncas : 1'bZ;
`else
assign main_clear_ack = main_clear_req;
assign ram_awready = 1'b0; assign ram_wready = 1'b0; assign ram_bvalid = 1'b0; assign ram_bid = 4'd0;
assign ram_arready = 1'b0; assign ram_rvalid = 1'b0; assign ram_rdata = 32'd0; assign ram_rid = 4'd0; assign ram_rlast = 1'b0;
`endif

axi256_ddr u_axi_main
(
	.clk_axi(clk1x), .rst_axi(system_reset),
	.axi_awvalid_i(axi_awvalid), .axi_awaddr_i(axi_awaddr), .axi_awid_i(axi_awid), .axi_awlen_i(axi_awlen), .axi_awburst_i(axi_awburst),
	.axi_wvalid_i(axi_wvalid), .axi_wdata_i(axi_wdata), .axi_wstrb_i(axi_wstrb), .axi_wlast_i(axi_wlast), .axi_bready_i(axi_bready),
	.axi_arvalid_i(axi_arvalid), .axi_araddr_i(axi_araddr_bios), .axi_arid_i(axi_arid), .axi_arlen_i(axi_arlen), .axi_arburst_i(axi_arburst),
	.axi_rready_i(axi_rready),
	.axi_awready_o(axi_awready), .axi_wready_o(axi_wready), .axi_bvalid_o(axi_bvalid), .axi_bresp_o(axi_bresp), .axi_bid_o(axi_bid),
	.axi_arready_o(axi_arready), .axi_rvalid_o(axi_rvalid), .axi_rdata_o(axi_rdata), .axi_rresp_o(axi_rresp), .axi_rid_o(axi_rid),
	.axi_rlast_o(axi_rlast),
	.clk_ddr(clk2x), .rst_ddr(system_reset2x),
	.c_req(c_req[3]), .c_gnt(c_gnt[3]), .c_addr(c_addr[3*28 +: 28]), .c_burst(c_burst[3*8 +: 8]), .c_rd(c_rd[3]), .c_we(c_we[3]),
	.c_din(c_din[3*64 +: 64]), .c_be(c_be[3*8 +: 8]), .c_dout(c_dout), .c_dout_ready(c_ready[3]), .c_busy(c_busy)
);

axi256_vram_fast u_axi_vram
(
	.clk_axi(clk2x), .rst_axi(system_reset2x),
	.axi_awvalid_i(vaxi_awvalid), .axi_awaddr_i(vaxi_awaddr), .axi_awid_i(vaxi_awid), .axi_awlen_i(vaxi_awlen), .axi_awburst_i(vaxi_awburst),
	.axi_wvalid_i(vaxi_wvalid), .axi_wdata_i(vaxi_wdata), .axi_wstrb_i(vaxi_wstrb), .axi_wlast_i(vaxi_wlast), .axi_bready_i(vaxi_bready),
	.axi_arvalid_i(vaxi_arvalid), .axi_araddr_i(vaxi_araddr), .axi_arid_i(vaxi_arid), .axi_arlen_i(vaxi_arlen), .axi_arburst_i(vaxi_arburst),
	.axi_rready_i(vaxi_rready),
	.axi_awready_o(vaxi_awready), .axi_wready_o(vaxi_wready), .axi_bvalid_o(vaxi_bvalid), .axi_bresp_o(vaxi_bresp), .axi_bid_o(vaxi_bid),
	.axi_arready_o(vaxi_arready), .axi_rvalid_o(vaxi_rvalid), .axi_rdata_o(vaxi_rdata), .axi_rresp_o(vaxi_rresp), .axi_rid_o(vaxi_rid),
	.axi_rlast_o(vaxi_rlast),
	.c_req(c_req[2]), .c_gnt(c_gnt[2]), .c_addr(c_addr[2*28 +: 28]), .c_burst(c_burst[2*8 +: 8]), .c_rd(c_rd[2]), .c_we(c_we[2]),
	.c_din(c_din[2*64 +: 64]), .c_be(c_be[2*8 +: 8]), .c_dout(c_dout), .c_dout_ready(c_ready[2]), .c_busy(c_busy)
);

reg        ld_tgl = 0, ld_ack_tgl = 0, ld_seen = 0;
reg [27:0] ld_addr_q;
reg [15:0] ld_data_q;
reg        ld_req = 0, ld_we = 0;
reg        ld_ack_s1;
reg        ld_pending = 0;
reg [15:0] ld_wd = 0;
reg        ld_timeout = 0;   // sticky: a loader write timed out (diagnostics)

// ----------------------------------------------------------------------------- EXE side-load
// After an EXE download the loader stub (sim/exe/stub.S) is written to 0x1000100 (expansion 1,
// 1F000100h). The next I-cache refill of the BIOS shell entry 80030000h is served from the
// stub trampoline (mem_remap); the stub copies the EXE text to t_addr, clears the BSS, sets
// gp/sp/fp from the header, flushes the I-cache and jumps to pc0. One shot per EXE download.
localparam EXE_STUB_N = 7'd80;   // 16 bit words
function [15:0] exe_rom(input [6:0] a);
	case (a)
		7'd0: exe_rom = 16'h9F00;
		7'd1: exe_rom = 16'h3C08;
		7'd2: exe_rom = 16'h0110;
		7'd3: exe_rom = 16'h3508;
		7'd4: exe_rom = 16'h0008;
		7'd5: exe_rom = 16'h0100;
		7'd6: exe_rom = 16'h0000;
		7'd7: exe_rom = 16'h0000;
		7'd8: exe_rom = 16'hBF00;
		7'd9: exe_rom = 16'h3C08;
		7'd10: exe_rom = 16'h1000;
		7'd11: exe_rom = 16'h3508;
		7'd12: exe_rom = 16'h0018;
		7'd13: exe_rom = 16'h8D09;
		7'd14: exe_rom = 16'h001C;
		7'd15: exe_rom = 16'h8D0A;
		7'd16: exe_rom = 16'h0800;
		7'd17: exe_rom = 16'h250B;
		7'd18: exe_rom = 16'h0007;
		7'd19: exe_rom = 16'h1940;
		7'd20: exe_rom = 16'h0000;
		7'd21: exe_rom = 16'h0000;
		7'd22: exe_rom = 16'h0000;
		7'd23: exe_rom = 16'h8D6C;
		7'd24: exe_rom = 16'h0004;
		7'd25: exe_rom = 16'h256B;
		7'd26: exe_rom = 16'hFFFC;
		7'd27: exe_rom = 16'h254A;
		7'd28: exe_rom = 16'h0000;
		7'd29: exe_rom = 16'hAD2C;
		7'd30: exe_rom = 16'hFFF9;
		7'd31: exe_rom = 16'h1000;
		7'd32: exe_rom = 16'h0004;
		7'd33: exe_rom = 16'h2529;
		7'd34: exe_rom = 16'h0028;
		7'd35: exe_rom = 16'h8D09;
		7'd36: exe_rom = 16'h002C;
		7'd37: exe_rom = 16'h8D0A;
		7'd38: exe_rom = 16'h0000;
		7'd39: exe_rom = 16'h0000;
		7'd40: exe_rom = 16'h0005;
		7'd41: exe_rom = 16'h1940;
		7'd42: exe_rom = 16'h0000;
		7'd43: exe_rom = 16'h0000;
		7'd44: exe_rom = 16'h0000;
		7'd45: exe_rom = 16'hA120;
		7'd46: exe_rom = 16'hFFFF;
		7'd47: exe_rom = 16'h254A;
		7'd48: exe_rom = 16'hFFFB;
		7'd49: exe_rom = 16'h1000;
		7'd50: exe_rom = 16'h0001;
		7'd51: exe_rom = 16'h2529;
		7'd52: exe_rom = 16'h0030;
		7'd53: exe_rom = 16'h8D09;
		7'd54: exe_rom = 16'h0034;
		7'd55: exe_rom = 16'h8D0A;
		7'd56: exe_rom = 16'h0014;
		7'd57: exe_rom = 16'h8D1C;
		7'd58: exe_rom = 16'h0003;
		7'd59: exe_rom = 16'h1120;
		7'd60: exe_rom = 16'h4821;
		7'd61: exe_rom = 16'h012A;
		7'd62: exe_rom = 16'hE825;
		7'd63: exe_rom = 16'h0120;
		7'd64: exe_rom = 16'hF025;
		7'd65: exe_rom = 16'h0120;
		7'd66: exe_rom = 16'h0010;
		7'd67: exe_rom = 16'h8D10;
		7'd68: exe_rom = 16'h00A0;
		7'd69: exe_rom = 16'h240A;
		7'd70: exe_rom = 16'hF809;
		7'd71: exe_rom = 16'h0140;
		7'd72: exe_rom = 16'h0044;
		7'd73: exe_rom = 16'h2409;
		7'd74: exe_rom = 16'h2025;
		7'd75: exe_rom = 16'h0000;
		7'd76: exe_rom = 16'h0008;
		7'd77: exe_rom = 16'h0200;
		7'd78: exe_rom = 16'h2825;
		7'd79: exe_rom = 16'h0000;
		default: exe_rom = 16'h0000;
	endcase
endfunction

reg        exe_act = 0, exe_wr = 0;
reg  [6:0] exe_pos = 0;
reg [27:0] exe_wa;
reg [15:0] exe_wd;
always @(posedge clk1x) begin
	exe_wr <= 1'b0;
	if (exe_done) begin
		exe_act   <= 1'b1;
		exe_pos   <= 7'd0;
		exe_armed <= 1'b0;
	end else if (exe_act && !exe_wr && !ld_pending && !ld_wr) begin
		if (exe_pos == EXE_STUB_N) begin
			exe_act   <= 1'b0;
			exe_armed <= 1'b1;
		end else begin
			exe_wr  <= 1'b1;
			exe_wa  <= 28'h1000100 + {20'd0, exe_pos, 1'b0};
			exe_wd  <= exe_rom(exe_pos);
			exe_pos <= exe_pos + 1'd1;
		end
	end
	if (exe_take) exe_armed <= 1'b0;
`ifdef VERILATOR
	if (exe_take) $display("EXE hook: shell entry fetch redirected to the loader stub");
`endif
end
assign exe_busy = exe_act;
wire        ld_wr_m   = ld_wr | exe_wr;
wire [27:0] ld_addr_m = exe_wr ? exe_wa : ld_addr;
wire [15:0] ld_data_m = exe_wr ? exe_wd : ld_data;


always @(posedge clk1x) begin
	ld_ack_s1 <= ld_ack_tgl;
	if (ld_wr_m) begin
		ld_addr_q  <= ld_addr_m;
		ld_data_q  <= ld_data_m;
		ld_tgl     <= ~ld_tgl;
		ld_pending <= 1'b1;
	end else if (ld_pending && ld_ack_s1 == ld_tgl) begin
		ld_pending <= 1'b0;
	end else if (ld_pending && &ld_wd) begin
		ld_pending <= 1'b0;
		ld_timeout <= 1'b1;
	end
	if (ld_wr_m || !ld_pending) ld_wd <= 0;
	else if (!(&ld_wd)) ld_wd <= ld_wd + 1'd1;
end
assign ld_busy = ld_pending | ld_wr | exe_act;


always @(posedge clk2x) begin
	if (ld_seen != ld_tgl && !ld_req) begin
		ld_seen <= ld_tgl;
		ld_req  <= 1'b1;
	end else if (ld_req && c_gnt[4] && !ld_we) begin
		ld_we   <= 1'b1;
	end else if (ld_we && c_gnt[4] && !c_busy) begin   // grant can be withdrawn by the arbiter reset
		ld_we      <= 1'b0;
		ld_req     <= 1'b0;
		ld_ack_tgl <= ~ld_ack_tgl;
	end
end
assign c_req[4]            = ld_req;
assign c_addr[4*28 +: 28]  = {ld_addr_q[27:3], 3'b000};
assign c_burst[4*8 +: 8]   = 8'd1;
assign c_rd[4]             = 1'b0;
assign c_we[4]             = ld_we;
assign c_din[4*64 +: 64]   = {4{ld_data_q}};
assign c_be[4*8 +: 8]      = 8'b11 << {ld_addr_q[2:1], 1'b0};

// ----------------------------------------------------------------------------- SPU
wire        spu_tick;
wire [15:0] cd_left, cd_right;
`ifdef PSF_RAM_SDRAM1
// sound RAM port of the shared SDRAM controller (no SPU: never accessed, refresh any time)
wire [17:0] spuram_adr;
wire        spuram_rd, spuram_wr, spuram_idle;
wire [15:0] spuram_wdata, spuram_rdata;
`endif

`ifdef PSF_FULL
// Laxer3a SPU (default), sound RAM in the SDRAM module -> not a DDR3 client
psf_spu_laxer u_spu
(
	.clk1x(clk1x), .clk3x(clk3x), .reset(system_reset),
	.reverb_off_i(reverbOff),
	.cfg_addr_i(spu_cfg_addr), .cfg_data_wr_i(spu_cfg_data_wr), .cfg_stb_i(spu_cfg_stb), .cfg_cyc_i(spu_cfg_cyc),
	.cfg_sel_i(spu_cfg_sel), .cfg_we_i(spu_cfg_we), .cfg_data_rd_o(spu_cfg_data_rd), .cfg_stall_o(spu_cfg_stall),
	.cfg_ack_o(spu_cfg_ack), .cfg_err_o(spu_cfg_err), .irq_o(spu_irq),
	.m2p_dreq_o(spu_m2p_dreq), .m2p_valid_i(spu_m2p_valid), .m2p_data_i(spu_m2p_data), .m2p_accept_o(spu_m2p_accept),
	.p2m_dreq_o(spu_p2m_dreq), .p2m_valid_o(spu_p2m_valid), .p2m_data_o(spu_p2m_data), .p2m_accept_i(spu_p2m_accept),
	.spu_tick(spu_tick), .cd_left(cd_left), .cd_right(cd_right),
	.sound_out_left(sound_out_left), .sound_out_right(sound_out_right),
`ifdef PSF_RAM_SDRAM1
	.ram_adr_o(spuram_adr), .ram_rd_o(spuram_rd), .ram_wr_o(spuram_wr), .ram_wdata_o(spuram_wdata),
	.ram_rdata_i(spuram_rdata), .ram_idle_win_o(spuram_idle)
`else
	.SDRAM_DQ(SDRAM_DQ), .SDRAM_A(SDRAM_A), .SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH), .SDRAM_BA(SDRAM_BA),
	.SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE), .SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nCAS(SDRAM_nCAS),
	.SDRAM_CKE(SDRAM_CKE), .SDRAM_CLK(SDRAM_CLK)
`endif
);
assign c_req[1] = 1'b0;
assign c_addr[1*28 +: 28] = 28'd0;
assign c_burst[1*8 +: 8] = 8'd1;
assign c_rd[1] = 1'b0;
assign c_we[1] = 1'b0;
assign c_din[1*64 +: 64] = 64'd0;
assign c_be[1*8 +: 8] = 8'hFF;

// ----------------------------------------------------------------------------- MDEC
// MDEC: Laxer3a
psf_mdec_laxer u_mdec
(
	.clk1x(clk1x), .reset(system_reset),
	.cfg_addr_i(mdec_cfg_addr), .cfg_data_wr_i(mdec_cfg_data_wr), .cfg_stb_i(mdec_cfg_stb), .cfg_we_i(mdec_cfg_we),
	.cfg_data_rd_o(mdec_cfg_data_rd), .cfg_ack_o(mdec_cfg_ack), .cfg_stall_o(mdec_cfg_stall),
	.m2p_dreq_o(mdec_m2p_dreq), .m2p_valid_i(mdec_m2p_valid), .m2p_data_i(mdec_m2p_data), .m2p_accept_o(mdec_m2p_accept),
	.p2m_dreq_o(mdec_p2m_dreq), .p2m_valid_o(mdec_p2m_valid), .p2m_data_o(mdec_p2m_data), .p2m_accept_i(mdec_p2m_accept)
);

`else
`ifdef PSF_RAM_SDRAM1
assign spuram_adr = 18'd0; assign spuram_rd = 1'b0; assign spuram_wr = 1'b0; assign spuram_wdata = 16'd0;
assign spuram_idle = 1'b1;
`else
assign {SDRAM_DQ, SDRAM_A, SDRAM_BA, SDRAM_CLK, SDRAM_CKE, SDRAM_DQML, SDRAM_DQMH, SDRAM_nWE, SDRAM_nCAS, SDRAM_nRAS, SDRAM_nCS} = 'Z;
`endif
psf_spu_dummy u_spu
(
	.clk1x(clk1x), .reset(system_reset),
	.cfg_addr_i(spu_cfg_addr), .cfg_data_wr_i(spu_cfg_data_wr), .cfg_stb_i(spu_cfg_stb), .cfg_cyc_i(spu_cfg_cyc),
	.cfg_sel_i(spu_cfg_sel), .cfg_we_i(spu_cfg_we), .cfg_data_rd_o(spu_cfg_data_rd), .cfg_stall_o(spu_cfg_stall),
	.cfg_ack_o(spu_cfg_ack), .cfg_err_o(spu_cfg_err), .irq_o(spu_irq),
	.m2p_dreq_o(spu_m2p_dreq), .m2p_valid_i(spu_m2p_valid), .m2p_data_i(spu_m2p_data), .m2p_accept_o(spu_m2p_accept),
	.p2m_dreq_o(spu_p2m_dreq), .p2m_valid_o(spu_p2m_valid), .p2m_data_o(spu_p2m_data), .p2m_accept_i(spu_p2m_accept),
	.spu_tick(spu_tick),
	.sound_out_left(sound_out_left), .sound_out_right(sound_out_right)
);
assign c_req[1] = 1'b0;
assign c_addr[1*28 +: 28] = 28'd0;
assign c_burst[1*8 +: 8] = 8'd1;
assign c_rd[1] = 1'b0;
assign c_we[1] = 1'b0;
assign c_din[1*64 +: 64] = 64'd0;
assign c_be[1*8 +: 8] = 8'hFF;

psf_mdec_dummy u_mdec
(
	.clk1x(clk1x), .reset(system_reset),
	.cfg_addr_i(mdec_cfg_addr), .cfg_data_wr_i(mdec_cfg_data_wr), .cfg_stb_i(mdec_cfg_stb), .cfg_we_i(mdec_cfg_we),
	.cfg_data_rd_o(mdec_cfg_data_rd), .cfg_ack_o(mdec_cfg_ack), .cfg_stall_o(mdec_cfg_stall),
	.m2p_dreq_o(mdec_m2p_dreq), .m2p_valid_i(mdec_m2p_valid), .m2p_data_i(mdec_m2p_data), .m2p_accept_o(mdec_m2p_accept),
	.p2m_dreq_o(mdec_p2m_dreq), .p2m_valid_o(mdec_p2m_valid), .p2m_data_o(mdec_p2m_data), .p2m_accept_i(mdec_p2m_accept)
);
`endif

// ----------------------------------------------------------------------------- CD-ROM
psf_cdrom u_cdrom
(
	.clk1x(clk1x), .reset(system_reset),
	.cfg_addr_i(cd_cfg_addr), .cfg_data_wr_i(cd_cfg_data_wr), .cfg_stb_i(cd_cfg_stb), .cfg_cyc_i(cd_cfg_cyc),
	.cfg_sel_i(cd_cfg_sel), .cfg_we_i(cd_cfg_we), .cfg_data_rd_o(cd_cfg_data_rd), .cfg_stall_o(cd_cfg_stall),
	.cfg_ack_o(cd_cfg_ack), .cfg_err_o(cd_cfg_err), .irq_o(cd_irq),
	.p2m_dma_en_i(cd_dma_en), .p2m_dma_bs_i(cd_dma_bs),
	.p2m_dreq_o(cd_p2m_dreq), .p2m_valid_o(cd_p2m_valid), .p2m_data_o(cd_p2m_data), .p2m_accept_i(cd_p2m_accept),
	.hasCD(hasCD), .LIDopen(LIDopen), .fastCD(fastCD), .region(region), .region_out(region_out),
	.spu_tick(spu_tick), .cd_left(cd_left), .cd_right(cd_right),
	.cd_hps_req(cd_hps_req), .cd_hps_lba(cd_hps_lba), .cd_hps_ack(cd_hps_ack), .cd_hps_write(cd_hps_write), .cd_hps_data(cd_hps_data),
	.trackinfo_data(trackinfo_data), .trackinfo_addr(trackinfo_addr), .trackinfo_write(trackinfo_write),
	.resetFromCD(resetFromCD)
);

// ----------------------------------------------------------------------------- display
psf_video u_video
(
	.clk1x(clk1x), .clk2x(clk2x), .clkvid(clkvid), .reset(system_reset),
	.pal60(pal60), .hCrop(hCrop), .fixedVBlank(fixedVBlank), .syncInterlace(syncInterlace),
	.gp1_write(gp1_write), .gp1_data(gp1_data),
	.timing_hblank(tm_hblank), .timing_vblank(tm_vblank), .timing_field(tm_field), .timing_stat31(tm_stat31), .timing_stat13(tm_stat13), .timing_dotclock(tm_dotclk), .timing_isPal(tm_pal),
	.c_req(c_req[0]), .c_gnt(c_gnt[0]), .c_addr(c_addr[0*28 +: 28]), .c_burst(c_burst[0*8 +: 8]), .c_rd(c_rd[0]),
	.c_dout(c_dout), .c_dout_ready(c_ready[0]), .c_busy(c_busy),
	.video_hsync(video_hsync), .video_vsync(video_vsync), .video_hblank(video_hblank), .video_vblank(video_vblank),
	.video_ce(video_ce), .video_interlace(video_interlace), .video_r(video_r), .video_g(video_g), .video_b(video_b),
	.video_isPal(video_isPal), .video_hResMode(video_hResMode),
	.video_DisplayWidth(video_DisplayWidth), .video_DisplayHeight(video_DisplayHeight)
);


// ----------------------------------------------------------------------------- pads
// port 1: pad and memory card share SEL/CLK/CMD, DAT and ACK are open drain (wired AND)
wire pad1_dat, pad1_ack, mc1_dat, mc1_ack;
psx_pad_emu u_pad1 (.clk(clk1x), .reset(system_reset), .enable(pad1_on), .dualshock(pad1_ds), .analog_pad(pad1_an), .joy(joy1), .stick_l(joy1_l), .stick_r(joy1_r),
	.sel_n(joy1_sel), .pclk(joy1_clk), .cmd(joy1_cmd), .dat(pad1_dat), .ack_n(pad1_ack), .rumble(joy1_rumble));
wire [1:0] snac_dat, snac_ack;
assign joy1_dat = pad1_dat & mc1_dat & snac_dat[0];
assign joy1_ack = pad1_ack & mc1_ack & snac_ack[0];

// Shared memory-card engine; independent image and state per selected port.
reg [1:0] mc_load2 = 0, mc_save2 = 0, mc_ld_q = 0, mc_sv_q = 0;
always @(posedge clk2x) begin
	mc_ld_q <= mc_load;  mc_load2 <= mc_load & ~mc_ld_q;
	mc_sv_q <= mc_save;  mc_save2 <= mc_save & ~mc_sv_q;
end
wire pad2_dat, pad2_ack, mc2_dat, mc2_ack;
wire mc_slot = joy1_sel && !joy2_sel;
wire mc_dat, mc_ack;
// Only one physical SIO port is selected at once.
assign mc1_dat = (joy1_sel || mc_slot) ? 1'b1 : mc_dat;
assign mc1_ack = (joy1_sel || mc_slot) ? 1'b1 : mc_ack;
assign mc2_dat = (joy2_sel || !mc_slot) ? 1'b1 : mc_dat;
assign mc2_ack = (joy2_sel || !mc_slot) ? 1'b1 : mc_ack;
psx_memcard #(.BASE(28'h3480000)) u_mc
(
	.clk(clk2x), .reset(reset2x),
	.available(mc_available & ~({snac2_on, snac1_on} & {2{snac_mc_real}})), .mounted(mc_mounted), .load(mc_load2), .save(mc_save2),
	.change_pending(mc_pending), .sector_urgent(mc_sector_urgent), .saving(mc_saving), .loaded(mc_loaded),
	.slot(mc_slot), .sel_n(joy1_sel & joy2_sel),
	.pclk(mc_slot ? joy2_clk : joy1_clk), .cmd(mc_slot ? joy2_cmd : joy1_cmd),
	.dat(mc_dat), .ack_n(mc_ack), .tx_hold(mc_tx_hold),
	.c_req(c_req[5]), .c_gnt(c_gnt[5]), .c_addr(c_addr[5*28 +: 28]), .c_burst(c_burst[5*8 +: 8]), .c_rd(c_rd[5]), .c_we(c_we[5]),
	.c_din(c_din[5*64 +: 64]), .c_be(c_be[5*8 +: 8]), .c_busy(c_busy), .c_dout(c_dout), .c_dout_ready(c_ready[5]),
	.sd_rd(mc_sd_rd), .sd_wr(mc_sd_wr), .sd_lba(mc_sd_lba), .sd_ack(mc_sd_ack),
	.sd_buff_wr(mc_sd_buff_wr), .sd_buff_addr(mc_sd_buff_addr), .sd_buff_dout(mc_sd_buff_dout), .sd_buff_din(mc_sd_buff_din)
);
psx_pad_emu u_pad2 (.clk(clk1x), .reset(system_reset), .enable(pad2_on), .dualshock(pad2_ds), .analog_pad(pad2_an), .joy(joy2), .stick_l(joy2_l), .stick_r(joy2_r),
	.sel_n(joy2_sel), .pclk(joy2_clk), .cmd(joy2_cmd), .dat(pad2_dat), .ack_n(pad2_ack), .rumble(joy2_rumble));
assign joy2_dat = pad2_dat & mc2_dat & snac_dat[1];
assign joy2_ack = pad2_ack & mc2_ack & snac_ack[1];

// ----------------------------------------------------------------------------- SNAC
// The port signals go straight to the connector, so any controller works as on the console.
// USER_IO: 0 SEL2, 1 SEL1, 2 CMD, 3 ACK, 4 DAT, 5 CLK, 6 IRQ10 (csync for a GunCon)
wire [1:0] sn_on    = {snac2_on, snac1_on};
wire [1:0] sn_sel_n = {joy2_sel, joy1_sel} | ~sn_on;
reg  [1:0] sn_ack = 2'b11, sn_dat = 2'b11;
reg  [2:0] sn_irq = 3'b111;
reg        sn_clk_q = 1;
reg  [2:0] sn_bit = 0;
reg  [1:0] sn_byte = 0;
reg  [6:0] sn_cmd_sh, sn_dat_sh;
reg        sn_pad = 0;          // address 01h
reg        sn_hide = 0;         // virtual card selected, keep a real one off the bus
reg  [1:0] sn_guncon = 0, sn_justif = 0;
wire       sn_csync = |sn_guncon && !(|sn_justif);

assign snac_dat = sn_sel_n | {2{sn_dat[1] | sn_hide}};
assign snac_ack = sn_sel_n | {2{sn_ack[1] | sn_hide}};

always @(posedge clk1x) begin
	sn_ack   <= {sn_ack[0], snac_in[3]};
	sn_dat   <= {sn_dat[0], snac_in[4]};
	sn_irq   <= {sn_irq[1:0], snac_in[6]};
	sn_clk_q <= joy1_clk;

	if (&sn_sel_n) begin
		sn_bit  <= 0;
		sn_byte <= 0;
		sn_pad  <= 0;
		sn_hide <= 0;
	end else if (joy1_clk && !sn_clk_q) begin
		sn_cmd_sh <= {joy1_cmd, sn_cmd_sh[6:1]};
		sn_dat_sh <= {sn_dat[1], sn_dat_sh[6:1]};
		sn_bit    <= sn_bit + 1'd1;
		if (sn_bit == 3'd7) begin
			if (sn_byte != 2'd3) sn_byte <= sn_byte + 1'd1;
			if (sn_byte == 2'd0) begin
				sn_pad  <= ({joy1_cmd, sn_cmd_sh} == 8'h01);
				sn_hide <= ({joy1_cmd, sn_cmd_sh} == 8'h81) && !snac_mc_real;
			end
			if (sn_byte == 2'd1 && sn_pad) begin
				sn_guncon[sn_sel_n[0]] <= ({sn_dat[1], sn_dat_sh} == 8'h63);
				sn_justif[sn_sel_n[0]] <= ({sn_dat[1], sn_dat_sh} == 8'h31);
			end
		end
	end
	if (!snac1_on) begin sn_guncon[0] <= 0; sn_justif[0] <= 0; end
	if (!snac2_on) begin sn_guncon[1] <= 0; sn_justif[1] <= 0; end

	snac_irq10 <= |sn_on && !sn_csync && sn_irq[2] && !sn_irq[1];

	if (|sn_on)
		snac_out <= {~(sn_csync & snac_csync), joy1_clk, 2'b11, joy1_cmd, sn_sel_n[0] | sn_hide, sn_sel_n[1] | sn_hide};
	else
		snac_out <= 7'h7F;
end

endmodule
