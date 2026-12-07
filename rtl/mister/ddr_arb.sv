// ---------------------------------------------------------------------------------------------
// ddr_arb : grant based arbiter for the MiSTer DDR3 port (Avalon-MM, 64 bit, DDRAM_CLK domain)
//
// Client protocol (all signals in clk domain):
//   - raise req and keep it high for the whole transaction (incl. all read beats)
//   - wait for gnt; while gnt=1 the client drives an Avalon master directly
//     (rd/we/burst/addr/din/be, honouring busy)
//   - drop req when finished. Grant is released in that cycle, a new grant is given next cycle.
//   - dout_ready[i] only pulses for the granted client.
// Fixed priority: client 0 has highest priority. Addresses are byte addresses inside the
// 256MB core window (DDRAM_ADDR = {4'b0011, addr[27:3]}).
// ---------------------------------------------------------------------------------------------
module ddr_arb #(parameter N = 5, parameter CARD_CLIENT = N-1)
(
	input                 clk,
	input                 reset,

	input      [N-1:0]    c_req,
	input                 card_urgent,
	output reg [N-1:0]    c_gnt,
	input      [N*28-1:0] c_addr,
	input      [N*8-1:0]  c_burst,
	input      [N-1:0]    c_rd,
	input      [N-1:0]    c_we,
	input      [N*64-1:0] c_din,
	input      [N*8-1:0]  c_be,
	output     [63:0]     c_dout,
	output     [N-1:0]    c_dout_ready,
	output                c_busy,

	// MiSTer DDRAM
	input                 DDRAM_BUSY,
	output     [7:0]      DDRAM_BURSTCNT,
	output     [28:0]     DDRAM_ADDR,
	input      [63:0]     DDRAM_DOUT,
	input                 DDRAM_DOUT_READY,
	output                DDRAM_RD,
	output     [63:0]     DDRAM_DIN,
	output     [7:0]      DDRAM_BE,
	output                DDRAM_WE
);

integer i;

// grant
reg [N-1:0] pick;
always @* begin
	pick = '0;
	for (i = N-1; i >= 0; i = i - 1)
		if (c_req[i]) pick = (N'(1) << i);
	// Serial card sectors have a protocol deadline; keep video and SPU first.
	// Only choose a new grant. Never preempt an in-flight DDR transaction.
	if (card_urgent && c_req[CARD_CLIENT] && !c_req[0] && !c_req[1])
		pick = (N'(1) << CARD_CLIENT);
end

// The core reset (Main_MiSTer holds status[0] while it loads files, the core resets itself at
// the end of a BIOS download) must never touch a DDR3 transaction in flight: withdrawing a command
// while DDRAM_BUSY is high, or leaving a write burst unfinished, locks the HPS SDRAM controller and
// with it the whole DE10-Nano. The arbiter therefore ignores the core reset, keeps the grant until
// every read beat has returned and finishes an abandoned write burst with byte-enable-0 beats.
reg [63:0] r_dout;
reg        r_ready = 0;
reg [9:0] rd_out = 0;        // outstanding read beats
reg [7:0] wr_left = 0;       // beats still owed to the current write burst
wire      busy_any;          // defined below
always @(posedge clk) begin
	if (c_gnt == '0) c_gnt <= pick;
	else if ((c_gnt & c_req) == '0 && !busy_any) c_gnt <= '0;
end

// mux of the granted client
reg [27:0] m_addr;
reg [7:0]  m_burst;
reg        m_rd, m_we;
reg [63:0] m_din;
reg [7:0]  m_be;
always @* begin
	m_addr = '0; m_burst = 8'd1; m_rd = 1'b0; m_we = 1'b0; m_din = '0; m_be = '0;
	for (i = 0; i < N; i = i + 1) begin
		if (c_gnt[i]) begin
			m_addr  = c_addr [i*28 +: 28];
			m_burst = c_burst[i*8  +: 8];
			m_rd    = c_rd[i] & c_req[i];
			m_we    = c_we[i] & c_req[i];
			m_din   = c_din[i*64 +: 64];
			m_be    = c_be [i*8  +: 8];
		end
	end
end

reg        o_rd = 0, o_we = 0;
reg [27:0] o_addr;
reg  [7:0] o_burst = 8'd1;
reg [63:0] o_din;
reg  [7:0] o_be;
wire       o_valid = o_rd | o_we;
wire       o_free  = ~o_valid | ~DDRAM_BUSY;
wire       o_acc   = o_valid & ~DDRAM_BUSY;            // current command/beat accepted now
wire       fill    = (wr_left != 0) & ~(|(c_gnt & c_req)); // granted client gone (reset) inside a write burst

always @(posedge clk) begin
	if (o_free) begin
		if (fill && !(o_acc && o_we && wr_left == 8'd1)) begin
			// abandoned write burst: send the remaining beats with no byte enabled
			o_rd <= 1'b0;
			o_we <= 1'b1;
			o_be <= 8'h00;
		end else if (wr_left != 0 && !(o_acc && o_we && wr_left == 8'd1)) begin
			o_rd    <= 1'b0;
			o_we    <= m_we;
			o_din   <= m_din;
			o_be    <= m_be;
		end else begin
			o_rd    <= m_rd;
			o_we    <= m_we;
			o_addr  <= m_addr;
			o_burst <= (m_burst == 8'd0) ? 8'd1 : m_burst;
			o_din   <= m_din;
			o_be    <= m_rd ? 8'hFF : m_be;   // byte enables all set on reads (as in MiSTer ddram.sv)
		end
	end

	// write burst bookkeeping
	if (o_acc && o_we) begin
		if (wr_left == 0) wr_left <= o_burst - 8'd1;
		else              wr_left <= wr_left - 8'd1;
	end

	// read beats in flight
	rd_out <= rd_out + ((o_acc && o_rd) ? {2'b00, o_burst} : 10'd0) - (r_ready ? 10'd1 : 10'd0);
end
assign busy_any = o_valid | (wr_left != 0) | (rd_out != 0) | r_ready;

assign DDRAM_ADDR     = {4'b0011, o_addr[27:3]};
assign DDRAM_BURSTCNT = o_burst;
assign DDRAM_RD       = o_rd;
assign DDRAM_WE       = o_we;
assign DDRAM_DIN      = o_din;
assign DDRAM_BE       = o_be;

always @(posedge clk) begin
	r_dout  <= DDRAM_DOUT;
	r_ready <= DDRAM_DOUT_READY;
end

assign c_dout         = r_dout;
assign c_dout_ready   = {N{r_ready}} & c_gnt;
assign c_busy         = ~o_free;

endmodule
