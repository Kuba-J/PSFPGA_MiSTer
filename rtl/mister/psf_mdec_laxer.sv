// ---------------------------------------------------------------------------------------------
// psf_mdec_laxer : Laxer3a MDEC (github.com/Laxer3a/MDEC, hdlMDEC) on the PS-FPGA peripheral bus
//
//  config bus : pipelined wishbone, never stalls, ack exactly 1 cycle after the request
//               (MDEC register reads have 1 cycle latency, so the data is valid with the ack)
//  DMA0 (m2p) : memory -> MDEC (commands / parameters), one word every 2 cycles
//  DMA1 (p2m) : MDEC -> memory (decoded pixels), 1-word output buffer
//  CPU accesses have priority: no DMA handshake is issued in a cycle with a CPU request.
// ---------------------------------------------------------------------------------------------
module psf_mdec_laxer
(
	input             clk1x,
	input             reset,
	input      [31:0] cfg_addr_i,
	input      [31:0] cfg_data_wr_i,
	input             cfg_stb_i,
	input             cfg_we_i,
	output     [31:0] cfg_data_rd_o,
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

wire        dma0req, dma1req;
wire [31:0] mdec_out;

localparam AW = 9;                        // 512 words (PSX_MiSTer: 512)
localparam [AW:0] DEPTH = 10'd512;
localparam [AW:0] ROOM  = 10'd448;        // request a block only with >= 64 free words

wire cpu_wr0 = cfg_stb_i & cfg_we_i & ~cfg_addr_i[2];
wire cpu_wr1 = cfg_stb_i & cfg_we_i &  cfg_addr_i[2];

wire        core_wait;
reg  [15:0] skip_q = 16'd0;           // parameter words still to discard
function automatic bad_cmd(input [31:0] w);
	bad_cmd = (w[31:29] != 3'd1) && (w[31:29] != 3'd2) && (w[31:29] != 3'd3);
endfunction

reg  dreq0_q = 0;

reg  [32:0]   fmem [0:(1<<AW)-1];         // bit 32: word written by the CPU
reg  [AW-1:0] wp = 0, rp = 0;
reg  [AW:0]   cnt = 0;
reg  [AW:0]   cnt_rd = 0;                 // count visible to the read side (RAM write latency)
reg  [32:0]   fdout;
reg           pop_q = 0;

wire flush   = reset | (cpu_wr1 & cfg_data_wr_i[31]);
always @(posedge clk1x) dreq0_q <= flush ? 1'b0 : (dma0req & ~cfg_stb_i);
wire cpu_buf = cpu_wr0 & ((cnt != 0) | (skip_q != 0) | (core_wait & bad_cmd(cfg_data_wr_i)));
wire dpush   = m2p_valid_i & ~cfg_stb_i & (cnt != DEPTH);
wire push    = dpush | (cpu_buf & (cnt != DEPTH));
wire [32:0] pdat = cpu_buf ? {1'b1, cfg_data_wr_i} : {1'b0, m2p_data_i};
wire eat_cond = (skip_q != 0) | (core_wait & bad_cmd(fdout[31:0]));
wire eat     = (cnt_rd != 0) & ~cfg_stb_i & ~pop_q & eat_cond;
wire pop_core= (cnt_rd != 0) & ~cfg_stb_i & ~pop_q & (fdout[32] | dreq0_q) & ~eat_cond;
wire pop     = pop_core | eat;
wire dma0ack = pop_core;
wire [AW-1:0] rp_next = rp + {{(AW-1){1'b0}}, pop};

always @(posedge clk1x) begin
	if (push) fmem[wp] <= pdat;
	fdout <= fmem[rp_next];
end

always @(posedge clk1x) begin
	pop_q <= pop;
	if (flush) begin
		pop_q <= 0;
		wp <= 0; rp <= 0; cnt <= 0; cnt_rd <= 0;
		skip_q <= 16'd0;
	end else begin
		if (eat) skip_q <= (skip_q != 0) ? skip_q - 16'd1 : fdout[15:0];
		if (push) wp <= wp + 1'd1;
		rp     <= rp_next;
		cnt    <= cnt + (push ? 1'd1 : 1'd0) - (pop ? 1'd1 : 1'd0);
		cnt_rd <= cnt - (pop ? 1'd1 : 1'd0);
	end
end

assign m2p_dreq_o   = (dreq0_q | (skip_q != 0)) & (cnt <= ROOM);
assign m2p_accept_o = ~cfg_stb_i & (cnt != DEPTH);

// ---------------------------------------------------------------- DMA1 (data out)
reg        dreq1_q = 0;
reg        rd1_inflight = 0;
reg        buf_valid = 0;
reg [31:0] buf_data;
wire       dma1ack = dreq1_q & ~buf_valid & ~rd1_inflight & ~cfg_stb_i & ~pop_core;

always @(posedge clk1x) begin
	if (flush) begin
		dreq1_q      <= 1'b0;
		rd1_inflight <= 1'b0;
		buf_valid    <= 1'b0;
	end else begin
		dreq1_q      <= dma1req & ~dma1ack;
		rd1_inflight <= dma1ack;
		if (rd1_inflight) begin
			buf_data  <= mdec_out;     // read data: 1 cycle after the DMA1 acknowledge
			buf_valid <= 1'b1;
		end else if (buf_valid && p2m_accept_i) begin
			buf_valid <= 1'b0;
		end
	end
end

assign p2m_dreq_o  = ~flush & (buf_valid | dreq1_q | rd1_inflight);
assign p2m_valid_o = ~flush & buf_valid;
assign p2m_data_o  = buf_data;

// ---------------------------------------------------------------- CPU side
reg rd1_q = 0, buf_busy_q = 0;
always @(posedge clk1x) begin
	cfg_ack_o  <= reset ? 1'b0 : cfg_stb_i;
	rd1_q      <= cfg_stb_i & ~cfg_we_i & cfg_addr_i[2];
	buf_busy_q <= (cnt != 0) | (skip_q != 0);
end
assign cfg_stall_o   = 1'b0;
assign cfg_data_rd_o = rd1_q ? { mdec_out[31:30], mdec_out[29] | buf_busy_q, mdec_out[28:0] } : mdec_out;

MDEC_laxer u_mdec
(
	.DIP_ditherActive (1'b0),
	.i_clk            (clk1x),
	.i_nrst           (~reset),

	.o_DMA0REQ        (dma0req),
	.i_DMA0ACK        (dma0ack),
	.o_DMA1REQ        (dma1req),
	.i_DMA1ACK        (dma1ack),

	.i_CS             (cfg_stb_i & ~cpu_buf),
	.i_regSelect      (cfg_stb_i ? cfg_addr_i[2] : 1'b0),
	.i_write          (cfg_stb_i &  cfg_we_i & ~cpu_buf),
	.i_read           (cfg_stb_i & ~cfg_we_i),
	.i_valueIn        (pop_core ? fdout[31:0] : cfg_data_wr_i),
	.o_valueOut       (mdec_out),
	.o_waitCmd        (core_wait)
);

endmodule
