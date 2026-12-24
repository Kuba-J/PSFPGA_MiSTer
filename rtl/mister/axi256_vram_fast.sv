// Dedicated GPU VRAM adapter. The GPU and DDR arbiter now share clk2x.
// This GPU's master issues aligned 256-bit transactions: single writes with AW and W
// paired, reads of 1 to 4 lines. The CPU RAM bridge remains the original axi256_ddr.
// FIFO entries remain live until all four 64-bit beats are accepted. Adjacent
// writes are combined into bursts of up to 16 beats, without copying a batch
// into a second register array. Reads never pass an earlier write.
// A B response is returned for each 32-byte write after the arbiter releases
// its grant (including the last buffered DDR beat). No new timing exceptions.
module axi256_vram_fast #(parameter [27:0] ADDR_MASK = 28'hFFFFFFF)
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
	output            axi_bvalid_o,
	output [  1:0]    axi_bresp_o,
	output reg [3:0]  axi_bid_o,
	output            axi_arready_o,
	output reg        axi_rvalid_o,
	output reg [255:0] axi_rdata_o,
	output [  1:0]    axi_rresp_o,
	output reg [3:0]  axi_rid_o,
	output reg        axi_rlast_o,

	// ddr_arb client (clk_axi = clk2x)
	output reg        c_req,
	input             c_gnt,
	output reg [27:0] c_addr,
	output reg [7:0] c_burst,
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

reg [27:0] wr_addr [0:3];
reg [3:0] wr_id [0:3];
reg [1:0] wr_head, wr_tail;
reg [2:0] wr_count;
reg [3:0] b_count;
reg [2:0] batch_count, lines_left;
reg [3:0] batch_id;
reg batch_write;
reg [2:0] state;
wire in_write = (state == 3'd2);     // WRITE_BEATS
wire write_take;
reg [1:0] beat;
reg [1:0] rd_left;                   // lines still to read after this one
wire [1:0] head1 = wr_head + 2'd1;
wire [1:0] head2 = wr_head + 2'd2;
wire [1:0] head3 = wr_head + 2'd3;
wire [1:0] beat_next = beat + 2'd1;
// Write data and mask in MLAB, one memory per 64-bit beat. An entry is read at least two clocks
// after it was written. Beat 0 is read for the first line (GNT_W) or for the next one.
wire [1:0] rd_beat = in_write ? beat_next : 2'd0;
wire [71:0] lane [0:3];
genvar g;
generate for (g = 0; g < 4; g = g + 1) begin : g_wr
    (* ramstyle = "MLAB, no_rw_check" *) reg [71:0] m [0:3];
    wire [1:0] ra = (g == 0 && in_write) ? head1 : wr_head;
    always @(posedge clk_axi) if (write_take) m[wr_tail] <= {axi_wstrb_i[8*g +: 8], axi_wdata_i[64*g +: 64]};
    assign lane[g] = m[ra];
end endgenerate
wire [71:0] wr_word = lane[rd_beat];

localparam IDLE=3'd0, GNT_W=3'd1, WRITE_BEATS=3'd2,
           GNT_R=3'd3, READ_BEATS=3'd4, RELEASE=3'd5;

// Only the GPU connects to this port, so AW/W are always paired and IDs
// remain constant. Guard the batch boundary anyway.
wire room = !rst_axi && wr_count < 3'd4;
assign axi_awready_o = room;
assign axi_wready_o = room;
assign write_take = room && axi_awvalid_i && axi_wvalid_i;
wire write_pop = state == WRITE_BEATS && c_we && !c_busy && beat == 2'd3;
wire b_take = axi_bvalid_o && axi_bready_i;
assign axi_bvalid_o = b_count != 0;
wire write_complete = state == RELEASE && !c_gnt && batch_write;

wire [27:0] addr0 = wr_addr[wr_head];
wire cont1 = wr_count >= 2 && wr_addr[head1] == addr0 + 28'd32 &&
             wr_addr[head1][27:12] == addr0[27:12] && wr_id[head1] == wr_id[wr_head];
wire cont2 = wr_count >= 3 && wr_addr[head2] == addr0 + 28'd64 &&
             wr_addr[head2][27:12] == addr0[27:12] && wr_id[head2] == wr_id[wr_head];
wire cont3 = wr_count == 4 && wr_addr[head3] == addr0 + 28'd96 &&
             wr_addr[head3][27:12] == addr0[27:12] && wr_id[head3] == wr_id[wr_head];
wire [2:0] launch_count = !cont1 ? 3'd1 : !cont2 ? 3'd2 : !cont3 ? 3'd3 : 3'd4;
wire launch_write = state == IDLE && !c_gnt && !axi_rvalid_o && wr_count != 0 &&
                    (wr_count == 4 || !write_take) && b_count <= 4 &&
                    (b_count == 0 || axi_bid_o == wr_id[wr_head]);
assign axi_arready_o = !rst_axi && state == IDLE && !c_gnt && wr_count == 0 &&
                       b_count == 0 && !axi_rvalid_o && !axi_awvalid_i && !axi_wvalid_i;
wire read_take = axi_arvalid_i && axi_arready_o;

always @(posedge clk_axi) begin
    if (rst_axi) begin
        state <= IDLE;
        wr_head <= 0; wr_tail <= 0; wr_count <= 0;
        b_count <= 0;
        batch_count <= 0; lines_left <= 0; batch_id <= 0; batch_write <= 0;
        beat <= 0;
        c_req <= 0; c_rd <= 0; c_we <= 0; c_burst <= 4;
        axi_bid_o <= 0; axi_rid_o <= 0; axi_rvalid_o <= 0;
    end else begin
        if (write_take) begin
            wr_addr[wr_tail] <= (axi_awaddr_i[27:0] & ADDR_MASK) & 28'hFFFFFE0;
            wr_id[wr_tail] <= axi_awid_i;
            wr_tail <= wr_tail + 2'd1;
        end
        if (write_pop) wr_head <= wr_head + 2'd1;
        case ({write_take,write_pop})
            2'b10: wr_count <= wr_count + 3'd1;
            2'b01: wr_count <= wr_count - 3'd1;
            default: ;
        endcase
        b_count <= b_count + (write_complete ? {1'b0,batch_count} : 4'd0) - {3'd0,b_take};
        if (write_complete) axi_bid_o <= batch_id;
        if (axi_rvalid_o && axi_rready_i) axi_rvalid_o <= 0;

        case (state)
            IDLE: begin
                if (launch_write) begin
                    c_addr <= addr0;
                    c_burst <= {3'd0,launch_count,2'b00};
                    batch_count <= launch_count;
                    lines_left <= launch_count;
                    batch_id <= wr_id[wr_head];
                    batch_write <= 1;
                    c_req <= 1;
                    state <= GNT_W;
                end else if (read_take) begin
                    c_addr <= (axi_araddr_i[27:0] & ADDR_MASK) & 28'hFFFFFE0;
                    c_burst <= {3'd0, 3'd1 + {1'b0, axi_arlen_i[1:0]}, 2'b00};   // 1..4 lines
                    rd_left <= axi_arlen_i[1:0];
                    batch_write <= 0;
                    axi_rid_o <= axi_arid_i;
                    c_req <= 1;
                    state <= GNT_R;
                end
            end
            GNT_W: if (c_gnt) begin
                beat <= 0;
                {c_be, c_din} <= wr_word;
                c_we <= 1;
                state <= WRITE_BEATS;
            end
            WRITE_BEATS: if (!c_busy) begin
                if (beat == 2'd3) begin
                    if (lines_left == 3'd1) begin
                        c_we <= 0;
                        c_req <= 0;
                        state <= RELEASE;
                    end else begin
                        lines_left <= lines_left - 3'd1;
                        beat <= 0;
                        {c_be, c_din} <= wr_word;
                    end
                end else begin
                    beat <= beat_next;
                    {c_be, c_din} <= wr_word;
                end
            end
            GNT_R: if (c_gnt) begin
                beat <= 0;
                c_rd <= 1;
                state <= READ_BEATS;
            end
            READ_BEATS: begin
                if (!c_busy) c_rd <= 0;
                if (c_dout_ready) begin
                    axi_rdata_o[64*beat +: 64] <= c_dout;
                    beat <= beat_next;
                    if (beat == 2'd3) begin
                        // the cache takes a line at once (rready is always 1)
                        axi_rvalid_o <= 1;
                        axi_rlast_o <= (rd_left == 0);
                        rd_left <= rd_left - 2'd1;
                        if (rd_left == 0) begin
                            c_req <= 0;
                            c_rd <= 0;
                            state <= RELEASE;
                        end
                    end
                end
            end
            // Do not reclaim an old grant while the arbiter is still
            // forwarding the last buffered beat. This also makes B ordered.
            RELEASE: if (!c_gnt) state <= IDLE;
            default: state <= IDLE;
        endcase
    end
end
endmodule
