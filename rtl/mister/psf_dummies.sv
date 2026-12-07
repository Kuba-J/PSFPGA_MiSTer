// ---------------------------------------------------------------------------------------------
// Minimal build: dummy SPU and MDEC (like the stubs in the original PS-FPGA tree)
//  - config bus: pipelined wishbone, never stalls, ack exactly 1 cycle after the request
//  - DMA streams always ready (a DMA to these devices completes immediately, data is dropped/zero)
//  - SPU: register file, SPUSTAT[5:0] mirrors SPUCNT[5:0] (the BIOS polls this), no sound,
//         spu_tick (44.1 kHz) still generated for the CD unit
//  - MDEC: status reads 0x80040000 (idle, output FIFO empty)
// ---------------------------------------------------------------------------------------------
module psf_spu_dummy
(
	input             clk1x,
	input             reset,
	input      [31:0] cfg_addr_i,
	input      [31:0] cfg_data_wr_i,
	input             cfg_stb_i,
	input             cfg_cyc_i,
	input       [3:0] cfg_sel_i,
	input             cfg_we_i,
	output reg [31:0] cfg_data_rd_o,
	output            cfg_stall_o,
	output reg        cfg_ack_o,
	output            cfg_err_o,
	output            irq_o,
	output            m2p_dreq_o,
	input             m2p_valid_i,
	input      [31:0] m2p_data_i,
	output            m2p_accept_o,
	output            p2m_dreq_o,
	output            p2m_valid_o,
	output     [31:0] p2m_data_o,
	input             p2m_accept_i,
	output reg        spu_tick,
	output     [15:0] sound_out_left,
	output     [15:0] sound_out_right
);

reg [15:0] regs [0:255];   // 0x1F801C00..0x1F801DFF, 16 bit registers
reg [15:0] spucnt;

wire [7:0] idx_lo = {cfg_addr_i[8:2], 1'b0};
wire [7:0] idx_hi = {cfg_addr_i[8:2], 1'b1};
localparam [7:0] IDX_SPUCNT  = 8'hD5;   // 0x1DAA
localparam [7:0] IDX_SPUSTAT = 8'hD7;   // 0x1DAE

function [15:0] rd16(input [7:0] i);
	if (i == IDX_SPUSTAT) rd16 = {10'd0, spucnt[5:0]};
	else if (i == IDX_SPUCNT) rd16 = spucnt;
	else rd16 = regs[i];
endfunction

always @(posedge clk1x) begin
	cfg_ack_o <= 1'b0;
	if (reset) spucnt <= 16'd0;
	if (cfg_stb_i) begin
		cfg_ack_o     <= 1'b1;
		cfg_data_rd_o <= {rd16(idx_hi), rd16(idx_lo)};
		if (cfg_we_i) begin
			if (|cfg_sel_i[1:0]) begin
				regs[idx_lo] <= cfg_data_wr_i[15:0];
				if (idx_lo == IDX_SPUCNT) spucnt <= cfg_data_wr_i[15:0];
			end
			if (|cfg_sel_i[3:2]) begin
				regs[idx_hi] <= cfg_data_wr_i[31:16];
				if (idx_hi == IDX_SPUCNT) spucnt <= cfg_data_wr_i[31:16];
			end
		end
	end
end

assign cfg_stall_o = 1'b0;
assign cfg_err_o   = 1'b0;
assign irq_o       = 1'b0;

assign m2p_dreq_o   = 1'b1;
assign m2p_accept_o = 1'b1;
assign p2m_dreq_o   = 1'b1;
assign p2m_valid_o  = 1'b1;
assign p2m_data_o   = 32'd0;

// 33.8688 MHz / 768 = 44.1 kHz
reg [9:0] tick_cnt = 0;
always @(posedge clk1x) begin
	spu_tick <= 1'b0;
	if (tick_cnt == 10'd767) begin tick_cnt <= 0; spu_tick <= 1'b1; end
	else tick_cnt <= tick_cnt + 1'd1;
end

assign sound_out_left  = 16'd0;
assign sound_out_right = 16'd0;

endmodule


module psf_mdec_dummy
(
	input             clk1x,
	input             reset,
	input      [31:0] cfg_addr_i,
	input      [31:0] cfg_data_wr_i,
	input             cfg_stb_i,
	input             cfg_we_i,
	output reg [31:0] cfg_data_rd_o,
	output reg        cfg_ack_o,
	output            cfg_stall_o,
	output            m2p_dreq_o,
	input             m2p_valid_i,
	input      [31:0] m2p_data_i,
	output            m2p_accept_o,
	output            p2m_dreq_o,
	output            p2m_valid_o,
	output     [31:0] p2m_data_o,
	input             p2m_accept_i
);

always @(posedge clk1x) begin
	cfg_ack_o <= cfg_stb_i;
	cfg_data_rd_o <= cfg_addr_i[2] ? 32'h80040000 : 32'h00000000;
end

assign cfg_stall_o  = 1'b0;
assign m2p_dreq_o   = 1'b1;
assign m2p_accept_o = 1'b1;
assign p2m_dreq_o   = 1'b1;
assign p2m_valid_o  = 1'b1;
assign p2m_data_o   = 32'd0;

endmodule
