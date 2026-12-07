module ram_split
(
     input           clk_i
    ,input           rst_i
    ,input           ram_en_i

    // from mem_remap
    ,input           in_awvalid_i
    ,input  [ 31:0]  in_awaddr_i
    ,input  [  3:0]  in_awid_i
    ,input  [  7:0]  in_awlen_i
    ,input  [  1:0]  in_awburst_i
    ,input  [  2:0]  in_awsize_i
    ,input           in_wvalid_i
    ,input  [ 31:0]  in_wdata_i
    ,input  [  3:0]  in_wstrb_i
    ,input           in_wlast_i
    ,input           in_bready_i
    ,input           in_arvalid_i
    ,input  [ 31:0]  in_araddr_i
    ,input  [  3:0]  in_arid_i
    ,input  [  7:0]  in_arlen_i
    ,input  [  1:0]  in_arburst_i
    ,input  [  2:0]  in_arsize_i
    ,input           in_rready_i
    ,output          in_awready_o
    ,output          in_wready_o
    ,output          in_bvalid_o
    ,output [  1:0]  in_bresp_o
    ,output [  3:0]  in_bid_o
    ,output          in_arready_o
    ,output          in_rvalid_o
    ,output [ 31:0]  in_rdata_o
    ,output [  1:0]  in_rresp_o
    ,output [  3:0]  in_rid_o
    ,output          in_rlast_o

    // slave A: L2 cache
    ,output          a_awvalid_o
    ,output [ 31:0]  a_awaddr_o
    ,output [  3:0]  a_awid_o
    ,output [  7:0]  a_awlen_o
    ,output [  1:0]  a_awburst_o
    ,output [  2:0]  a_awsize_o
    ,output          a_wvalid_o
    ,output [ 31:0]  a_wdata_o
    ,output [  3:0]  a_wstrb_o
    ,output          a_wlast_o
    ,output          a_bready_o
    ,output          a_arvalid_o
    ,output [ 31:0]  a_araddr_o
    ,output [  3:0]  a_arid_o
    ,output [  7:0]  a_arlen_o
    ,output [  1:0]  a_arburst_o
    ,output [  2:0]  a_arsize_o
    ,output          a_rready_o
    ,input           a_awready_i
    ,input           a_wready_i
    ,input           a_bvalid_i
    ,input  [  1:0]  a_bresp_i
    ,input  [  3:0]  a_bid_i
    ,input           a_arready_i
    ,input           a_rvalid_i
    ,input  [ 31:0]  a_rdata_i
    ,input  [  1:0]  a_rresp_i
    ,input  [  3:0]  a_rid_i
    ,input           a_rlast_i

    // slave B: main RAM (SDRAM2)
    ,output          b_awvalid_o
    ,output [ 31:0]  b_awaddr_o
    ,output [  3:0]  b_awid_o
    ,output [  7:0]  b_awlen_o
    ,output          b_wvalid_o
    ,output [ 31:0]  b_wdata_o
    ,output [  3:0]  b_wstrb_o
    ,output          b_wlast_o
    ,output          b_bready_o
    ,output          b_arvalid_o
    ,output [ 31:0]  b_araddr_o
    ,output [  3:0]  b_arid_o
    ,output [  7:0]  b_arlen_o
    ,output          b_rready_o
    ,input           b_awready_i
    ,input           b_wready_i
    ,input           b_bvalid_i
    ,input  [  3:0]  b_bid_i
    ,input           b_arready_i
    ,input           b_rvalid_i
    ,input  [ 31:0]  b_rdata_i
    ,input  [  3:0]  b_rid_i
    ,input           b_rlast_i
);

wire aw_ram = ram_en_i & (in_awaddr_i[31:21] == 11'd0);
wire ar_ram = ram_en_i & (in_araddr_i[31:21] == 11'd0);

//-----------------------------------------------------------------
// Read address
//-----------------------------------------------------------------
assign a_arvalid_o = in_arvalid_i & ~ar_ram;
assign b_arvalid_o = in_arvalid_i &  ar_ram;
assign in_arready_o = ar_ram ? b_arready_i : a_arready_i;

assign a_araddr_o  = in_araddr_i;  assign b_araddr_o = in_araddr_i;
assign a_arid_o    = in_arid_i;    assign b_arid_o   = in_arid_i;
assign a_arlen_o   = in_arlen_i;   assign b_arlen_o  = in_arlen_i;
assign a_arburst_o = in_arburst_i;
assign a_arsize_o  = in_arsize_i;

//-----------------------------------------------------------------
// Write address + destination FIFO for the W beats
//-----------------------------------------------------------------
reg  [3:0] wd_fifo_q;          // destination of up to 4 accepted AWs (1 = RAM)
reg  [2:0] wd_cnt_q;
wire       aw_hs = in_awvalid_i & in_awready_o;
wire       w_last_hs = in_wvalid_i & in_wready_o & in_wlast_i;
wire       wd_full = (wd_cnt_q == 3'd4);

assign a_awvalid_o = in_awvalid_i & ~aw_ram & ~wd_full;
assign b_awvalid_o = in_awvalid_i &  aw_ram & ~wd_full;
assign in_awready_o = ~wd_full & (aw_ram ? b_awready_i : a_awready_i);

assign a_awaddr_o  = in_awaddr_i;  assign b_awaddr_o = in_awaddr_i;
assign a_awid_o    = in_awid_i;    assign b_awid_o   = in_awid_i;
assign a_awlen_o   = in_awlen_i;   assign b_awlen_o  = in_awlen_i;
assign a_awburst_o = in_awburst_i;
assign a_awsize_o  = in_awsize_i;

// W destination: oldest queued AW; with an empty queue the AW of this very cycle (if accepted now)
wire       w_known = (wd_cnt_q != 3'd0) | aw_hs;
wire       w_dest  = (wd_cnt_q != 3'd0) ? wd_fifo_q[0] : aw_ram;

assign a_wvalid_o = in_wvalid_i & w_known & ~w_dest;
assign b_wvalid_o = in_wvalid_i & w_known &  w_dest;
assign in_wready_o = w_known & (w_dest ? b_wready_i : a_wready_i);
assign a_wdata_o = in_wdata_i;  assign b_wdata_o = in_wdata_i;
assign a_wstrb_o = in_wstrb_i;  assign b_wstrb_o = in_wstrb_i;
assign a_wlast_o = in_wlast_i;  assign b_wlast_o = in_wlast_i;

reg [3:0] fifo_r;
reg [2:0] cnt_r;
always @ *
begin
    fifo_r = wd_fifo_q;
    cnt_r  = wd_cnt_q;
    if (aw_hs)
    begin
        fifo_r[cnt_r[1:0]] = aw_ram;
        cnt_r = cnt_r + 3'd1;
    end
    if (w_last_hs)
    begin
        fifo_r = {1'b0, fifo_r[3:1]};
        cnt_r  = cnt_r - 3'd1;
    end
end

always @ (posedge clk_i)
if (rst_i)
begin
    wd_fifo_q <= 4'd0;
    wd_cnt_q  <= 3'd0;
end
else
begin
    wd_fifo_q <= fifo_r;
    wd_cnt_q  <= cnt_r;
end

//-----------------------------------------------------------------
// Write response merge (RAM first)
//-----------------------------------------------------------------
wire b_sel_ram = b_bvalid_i;
assign in_bvalid_o = b_bvalid_i | a_bvalid_i;
assign in_bid_o    = b_sel_ram ? b_bid_i : a_bid_i;
assign in_bresp_o  = b_sel_ram ? 2'b00   : a_bresp_i;
assign b_bready_o  = in_bready_i;
assign a_bready_o  = in_bready_i & ~b_sel_ram;

//-----------------------------------------------------------------
// Read data merge: locked to one slave until RLAST
//-----------------------------------------------------------------
reg  r_lock_q;       // a burst is in progress
reg  r_src_q;        // 1 = RAM
wire r_src = r_lock_q ? r_src_q : b_rvalid_i;   // new burst: RAM first

assign in_rvalid_o = r_src ? b_rvalid_i : a_rvalid_i;
assign in_rdata_o  = r_src ? b_rdata_i  : a_rdata_i;
assign in_rid_o    = r_src ? b_rid_i    : a_rid_i;
assign in_rresp_o  = r_src ? 2'b00      : a_rresp_i;
assign in_rlast_o  = r_src ? b_rlast_i  : a_rlast_i;
assign b_rready_o  = in_rready_i &  r_src;
assign a_rready_o  = in_rready_i & ~r_src;

always @ (posedge clk_i)
if (rst_i)
begin
    r_lock_q <= 1'b0;
    r_src_q  <= 1'b0;
end
else if (in_rvalid_o && in_rready_i)
begin
    r_lock_q <= ~in_rlast_o;
    r_src_q  <= r_src;
end

endmodule
