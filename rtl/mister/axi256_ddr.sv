// ---------------------------------------------------------------------------------------------
// axi256_ddr : AXI4 slave (256 bit, single beat bursts = 32 bytes, as used by ps-fpga's
//              l2_cache and gpu_mem_fetch) -> ddr_arb client (64 bit Avalon, 4 beat bursts).
//
// AXI side runs on clk_axi (clk1x), the DDR side on clk_ddr (clk2x, same PLL, 2:1 related).
// Crossing is done with toggle handshakes on registers that stay stable for the whole
// transaction, so no single cycle pulse has to cross the clock boundary.
// ---------------------------------------------------------------------------------------------
module axi256_ddr #(parameter [27:0] ADDR_MASK = 28'hFFFFFFF)
(
	input             clk_axi,
	input             rst_axi,

	input             axi_awvalid_i,
	input  [ 31:0]    axi_awaddr_i,
	input  [  3:0]    axi_awid_i,
	input  [  7:0]    axi_awlen_i,
	input  [  1:0]    axi_awburst_i,
	input             axi_wvalid_i,
	input  [255:0]    axi_wdata_i,
	input  [ 31:0]    axi_wstrb_i,
	input             axi_wlast_i,
	input             axi_bready_i,
	input             axi_arvalid_i,
	input  [ 31:0]    axi_araddr_i,
	input  [  3:0]    axi_arid_i,
	input  [  7:0]    axi_arlen_i,
	input  [  1:0]    axi_arburst_i,
	input             axi_rready_i,

	output            axi_awready_o,
	output            axi_wready_o,
	output reg        axi_bvalid_o,
	output [  1:0]    axi_bresp_o,
	output reg [3:0]  axi_bid_o,
	output            axi_arready_o,
	output reg        axi_rvalid_o,
	output reg [255:0] axi_rdata_o,
	output [  1:0]    axi_rresp_o,
	output reg [3:0]  axi_rid_o,
	output            axi_rlast_o,

	// ddr_arb client (clk_ddr)
	input             clk_ddr,
	input             rst_ddr,
	output reg        c_req,
	input             c_gnt,
	output reg [27:0] c_addr,
	output     [7:0]  c_burst,
	output reg        c_rd,
	output reg        c_we,
	output reg [63:0] c_din,
	output reg [7:0]  c_be,
	input      [63:0] c_dout,
	input             c_dout_ready,
	input             c_busy
);

assign axi_bresp_o = 2'b00;
assign axi_rresp_o = 2'b00;
assign axi_rlast_o = 1'b1;
assign c_burst     = 8'd4;

// ----------------------------------------------------------------- AXI side (clk_axi)
localparam S_IDLE = 2'd0, S_BUSY = 2'd1, S_RESP = 2'd2;
reg [1:0]   state;
reg         is_write;
reg         req_tgl;
reg [27:0]  cmd_addr;
reg [255:0] cmd_wdata;
reg [31:0]  cmd_wstrb;
reg         cmd_write;
reg         ack_tgl_s1;     // ack toggle seen in AXI domain
wire        ack_tgl;        // from DDR side

// AW and W are captured independently (ps-fpga's gpu_mem_fetch makes awvalid depend on
// wready and wvalid on awready, so ready must not depend on valid here).
reg  aw_got, w_got;
wire idle     = (state == S_IDLE);
wire aw_take  = idle & ~aw_got & axi_awvalid_i;
wire w_take   = idle & ~w_got  & axi_wvalid_i;
wire do_read  = idle & ~aw_got & ~w_got & ~axi_awvalid_i & ~axi_wvalid_i & axi_arvalid_i;

assign axi_awready_o = idle & ~aw_got;
assign axi_wready_o  = idle & ~w_got;
assign axi_arready_o = idle & ~aw_got & ~w_got & ~axi_awvalid_i & ~axi_wvalid_i;

reg [255:0] rdata_ddr;      // written by DDR side, stable while ack_tgl differs

always @(posedge clk_axi) begin
	if (rst_axi) begin
		state        <= S_IDLE;
		aw_got       <= 1'b0;
		w_got        <= 1'b0;
		req_tgl      <= 1'b0;
		ack_tgl_s1   <= 1'b0;
		axi_bvalid_o <= 1'b0;
		axi_rvalid_o <= 1'b0;
	end else begin
		ack_tgl_s1 <= ack_tgl;
		case (state)
			S_IDLE: begin
				if (aw_take) begin
					cmd_addr  <= axi_awaddr_i[27:0] & ADDR_MASK;
					axi_bid_o <= axi_awid_i;
					aw_got    <= 1'b1;
				end
				if (w_take) begin
					cmd_wdata <= axi_wdata_i;
					cmd_wstrb <= axi_wstrb_i;
					w_got     <= 1'b1;
				end
				if ((aw_got | aw_take) & (w_got | w_take)) begin
					cmd_write <= 1'b1;
					req_tgl   <= ~req_tgl;
					aw_got    <= 1'b0;
					w_got     <= 1'b0;
					state     <= S_BUSY;
				end else if (do_read) begin
					cmd_addr  <= axi_araddr_i[27:0] & ADDR_MASK;
					cmd_write <= 1'b0;
					axi_rid_o <= axi_arid_i;
					req_tgl   <= ~req_tgl;
					state     <= S_BUSY;
				end
			end
			S_BUSY: begin
				if (ack_tgl_s1 == req_tgl) begin
					if (cmd_write) axi_bvalid_o <= 1'b1;
					else begin
						axi_rvalid_o <= 1'b1;
						axi_rdata_o  <= rdata_ddr;
					end
					state <= S_RESP;
				end
			end
			S_RESP: begin
				if (axi_bvalid_o & axi_bready_i) axi_bvalid_o <= 1'b0;
				if (axi_rvalid_o & axi_rready_i) axi_rvalid_o <= 1'b0;
				if ((axi_bvalid_o & axi_bready_i) | (axi_rvalid_o & axi_rready_i)) state <= S_IDLE;
			end
			default: state <= S_IDLE;
		endcase
	end
end

// ----------------------------------------------------------------- DDR side (clk_ddr)
reg        req_seen;
reg        ack_tgl_r;
reg [1:0]  beat;
reg [1:0]  dstate;
localparam D_IDLE = 2'd0, D_WAITGNT = 2'd1, D_XFER = 2'd2, D_READ = 2'd3;
assign ack_tgl = ack_tgl_r;

always @(posedge clk_ddr) begin
	if (rst_ddr) begin
		req_seen  <= 1'b0;
		ack_tgl_r <= 1'b0;
		c_req     <= 1'b0;
		c_rd      <= 1'b0;
		c_we      <= 1'b0;
		dstate    <= D_IDLE;
	end else begin
		case (dstate)
			D_IDLE: begin
				if (req_seen != req_tgl) begin
					req_seen <= req_tgl;
					c_req    <= 1'b1;
					c_addr   <= {cmd_addr[27:5], 5'b0};
					dstate   <= D_WAITGNT;
				end
			end
			D_WAITGNT: begin
				if (c_gnt) begin
					beat <= 2'd0;
					if (cmd_write) begin
						c_we  <= 1'b1;
						c_din <= cmd_wdata[63:0];
						c_be  <= cmd_wstrb[7:0];
					end else begin
						c_rd  <= 1'b1;
					end
					dstate <= cmd_write ? D_XFER : D_READ;
				end
			end
			D_XFER: begin // write beats
				if (!c_busy) begin
					if (beat == 2'd3) begin
						c_we      <= 1'b0;
						c_req     <= 1'b0;
						ack_tgl_r <= ~ack_tgl_r;
						dstate    <= D_IDLE;
					end else begin
						beat  <= beat + 1'd1;
						c_din <= cmd_wdata[64*(beat+1) +: 64];
						c_be  <= cmd_wstrb[8*(beat+1) +: 8];
					end
				end
			end
			D_READ: begin
				if (!c_busy) c_rd <= 1'b0;
				if (c_dout_ready) begin
					rdata_ddr[64*beat +: 64] <= c_dout;
					beat <= beat + 1'd1;
					if (beat == 2'd3) begin
						c_req     <= 1'b0;
						ack_tgl_r <= ~ack_tgl_r;
						dstate    <= D_IDLE;
					end
				end
			end
		endcase
	end
end

endmodule
