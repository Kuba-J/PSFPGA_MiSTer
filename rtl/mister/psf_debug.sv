// ---------------------------------------------------------------------------------------------
// psf_debug : on-screen diagnostics (OSD "Debug Overlay"). Pure observer: it only reads signals,
//             nothing in the core depends on it. Measured on the real hardware, latched once per
//             frame (start of vblank) or once per 60 frames. 7 lines x 24 characters (fits 256 wide
//             modes). Numbers are hex except FPS.
//
// 1 "PC pppppppp FPS ff #n"   CPU fetch PC at vblank / display flips (GP1 05h, new address) in the
//                              last 60 frames (decimal) / frame counter (alive indicator)
// 2 "ST ss DM dd DMA cc"       ST: CPU cycles without a new fetch PC per frame / 4096 (frame = 89)
//                              DM: CPU cycles held by DMA per frame / 4096
//                              DMA: channels that moved data in the last frame
//                                   bit0 MDEC in, bit1 MDEC out, bit2 GPU, bit3 CD, bit4 SPU
// 3 "IO aaaaaaaa"              address of the last CPU I/O read (what a wait loop polls)
// 4 "=  dddddddd"              data returned by that read
// 5 "IRQ mmm/sss"              I_MASK / I_STAT (bit0 VBL, 1 GPU, 2 CD, 3 DMA, 4-6 timers, 7 card,
//                              8 SIO, 9 SPU)
// 6 "L2 rrrr/wwww MWmmmm"      L2 line reads / write-backs to DDR3 per frame; MW: clk1x cycles the
//                              CPU side waited for the DDR3 grant per frame / 16
// 7 "GWggg MXxxx CDllllll ss"  GW: same for the GPU / 16, MX: longest CPU side DDR3 transaction
//                              in the last 60 frames, CD: last LBA asked from the HPS (5 digits) and
//                              sectors in the last 60 frames / 4
// License: GPLv2
// ---------------------------------------------------------------------------------------------
module psf_debug
(
	input             clk1x,
	input             reset,

	input      [31:0] pc,
	input             dma_inhibit,
	input       [4:0] dma_xfer,
	input      [31:0] io_addr,
	input      [31:0] io_data,
	input      [21:0] irq,            // {I_MASK, I_STAT}
	input             vblank,
	input             gp1_write,
	input      [31:0] gp1_data,

	input             l2_rd,
	input             l2_wr,
	input       [5:0] c_req,          // ddr_arb clients (clk2x registers, sampled in clk1x)
	input       [5:0] c_gnt,

	input             cd_req,
	input      [31:0] cd_lba,

	output reg [0:7*192-1] text
);

function [7:0] hx(input [3:0] n);
	hx = (n < 4'd10) ? (8'h30 + {4'd0, n}) : (8'h37 + {4'd0, n});
endfunction

reg        vb_q = 0;
wire       vb_rise = vblank & ~vb_q;
reg [31:0] pc_q;
reg [19:0] st_cnt, dm_cnt;
reg [15:0] rd_cnt, wr_cnt;
reg [19:0] mw_cnt, gw_cnt;
reg  [4:0] dma_acc;
reg        req3_q = 0, cdreq_q = 0;
reg [11:0] m_len, m_max, m_max_s;
reg [11:0] cd_sec, cd_sec_s;
reg  [7:0] fps_bcd, fps_cnt;
reg  [5:0] frame60;
reg [18:0] last05;
reg  [3:0] fcount;

reg [31:0] L_pc, L_io_a, L_io_d;
reg  [7:0] L_st, L_dm;
reg  [4:0] L_dma;
reg [21:0] L_irq;
reg [15:0] L_rd, L_wr, L_mw, L_gw;
reg [19:0] L_lba;

always @(posedge clk1x) begin
	vb_q    <= vblank;
	pc_q    <= pc;
	req3_q  <= c_req[3];
	cdreq_q <= cd_req;

	if (pc == pc_q)            st_cnt <= st_cnt + 1'd1;
	if (dma_inhibit)           dm_cnt <= dm_cnt + 1'd1;
	if (l2_rd)                 rd_cnt <= rd_cnt + 1'd1;
	if (l2_wr)                 wr_cnt <= wr_cnt + 1'd1;
	if (c_req[3] & ~c_gnt[3])  mw_cnt <= mw_cnt + 1'd1;
	if (c_req[2] & ~c_gnt[2])  gw_cnt <= gw_cnt + 1'd1;
	dma_acc <= dma_acc | dma_xfer;

	if (c_req[3]) begin if (~&m_len) m_len <= m_len + 1'd1; end
	else if (req3_q) begin if (m_len > m_max) m_max <= m_len; m_len <= 0; end

	if (cd_req & ~cdreq_q) cd_sec <= cd_sec + 1'd1;

	if (gp1_write && gp1_data[29:24] == 6'h05 && gp1_data[18:0] != last05) begin
		last05 <= gp1_data[18:0];
		if (fps_cnt[3:0] == 4'd9) begin
			fps_cnt[3:0] <= 0;
			if (fps_cnt[7:4] != 4'd9) fps_cnt[7:4] <= fps_cnt[7:4] + 1'd1;
		end else fps_cnt[3:0] <= fps_cnt[3:0] + 1'd1;
	end

	if (vb_rise) begin
		L_pc   <= pc;
		L_st   <= st_cnt[19:12];
		L_dm   <= dm_cnt[19:12];
		L_dma  <= dma_acc;
		L_io_a <= io_addr;
		L_io_d <= io_data;
		L_irq  <= irq;
		L_rd   <= rd_cnt;
		L_wr   <= wr_cnt;
		L_mw   <= mw_cnt[19:4];
		L_gw   <= gw_cnt[19:4];
		L_lba  <= cd_lba[19:0];
		fcount <= fcount + 1'd1;
		st_cnt <= 0; dm_cnt <= 0; rd_cnt <= 0; wr_cnt <= 0; mw_cnt <= 0; gw_cnt <= 0; dma_acc <= 0;
		if (frame60 == 6'd59) begin
			frame60  <= 0;
			fps_bcd  <= fps_cnt;  fps_cnt <= 0;
			m_max_s  <= m_max;    m_max   <= 0;
			cd_sec_s <= cd_sec;   cd_sec  <= 0;
		end else frame60 <= frame60 + 1'd1;
	end

	if (reset) begin
		fps_cnt <= 0; frame60 <= 0; m_max <= 0; cd_sec <= 0;
	end
end

always @(posedge clk1x) begin
	text <= {
		// 1
		"PC ", hx(L_pc[31:28]), hx(L_pc[27:24]), hx(L_pc[23:20]), hx(L_pc[19:16]), hx(L_pc[15:12]), hx(L_pc[11:8]), hx(L_pc[7:4]), hx(L_pc[3:0]),
		" FPS ", hx(fps_bcd[7:4]), hx(fps_bcd[3:0]), " #", hx(fcount), "   ",
		// 2
		"ST ", hx(L_st[7:4]), hx(L_st[3:0]), " DM ", hx(L_dm[7:4]), hx(L_dm[3:0]), " DMA ", hx({3'd0, L_dma[4]}), hx(L_dma[3:0]), "      ",
		// 3
		"IO ", hx(L_io_a[31:28]), hx(L_io_a[27:24]), hx(L_io_a[23:20]), hx(L_io_a[19:16]), hx(L_io_a[15:12]), hx(L_io_a[11:8]), hx(L_io_a[7:4]), hx(L_io_a[3:0]), "             ",
		// 4
		"=  ", hx(L_io_d[31:28]), hx(L_io_d[27:24]), hx(L_io_d[23:20]), hx(L_io_d[19:16]), hx(L_io_d[15:12]), hx(L_io_d[11:8]), hx(L_io_d[7:4]), hx(L_io_d[3:0]), "             ",
		// 5
		"IRQ ", hx({1'b0, L_irq[21:19]}), hx(L_irq[18:15]), hx(L_irq[14:11]), "/", hx({1'b0, L_irq[10:8]}), hx(L_irq[7:4]), hx(L_irq[3:0]), "             ",
		// 6
		"L2 ", hx(L_rd[15:12]), hx(L_rd[11:8]), hx(L_rd[7:4]), hx(L_rd[3:0]), "/", hx(L_wr[15:12]), hx(L_wr[11:8]), hx(L_wr[7:4]), hx(L_wr[3:0]),
		" MW", hx(L_mw[15:12]), hx(L_mw[11:8]), hx(L_mw[7:4]), hx(L_mw[3:0]), "     ",
		// 7
		"GW", hx(L_gw[11:8]), hx(L_gw[7:4]), hx(L_gw[3:0]), " MX", hx(m_max_s[11:8]), hx(m_max_s[7:4]), hx(m_max_s[3:0]),
		" CD", hx(L_lba[19:16]), hx(L_lba[15:12]), hx(L_lba[11:8]), hx(L_lba[7:4]), hx(L_lba[3:0]), " ", hx(cd_sec_s[9:6]), hx(cd_sec_s[5:2]), "  "
	};
end

endmodule
