// PS1 external bus timing (CD-ROM, SPU, EXP2)
// Author: Kuba-J
//
// Access times from the delay registers and COM_DELAY, see "Memory Control" in psx-spx.
// License: GPLv2
module psf_extbus
(
     input           clk_i
    ,input           rst_i

    ,input           start_i         // new access
    ,input           start_rd_i
    ,input  [  3:0]  start_sel_i
    ,input  [ 13:0]  memctrl_i
    ,input  [ 15:0]  com_delay_i
    ,input           ram_access_i
    ,input           int_access_i

    ,output          rd_done_o
    ,output          rd_go_o         // device is read in this clock
    ,output          wr_free_o       // write taken
    ,output          idle_o
);

reg          wait_q;                 // access waits for the bus
reg          rd_q;
reg  [ 3:0]  sel_q;
reg  [13:0]  dly_q;
reg          reading_q;
reg  [ 8:0]  time_q;                 // clocks left
reg  [ 5:0]  rec_q;                  // recovery before the next access
reg  [ 5:0]  rec_next_q;
reg          rec_end_q;
reg          rec_edge_q;             // recovery ends together with the write
reg          same_q;                 // CPU has not used RAM or the internal bus since the last read

// delay register
wire [5:0] wr_w    = {2'd0, dly_q[3:0]} + 6'd1;
wire [5:0] acc_w   = {2'd0, dly_q[7:4]};
wire       use0_w  = dly_q[8];
wire       use1_w  = dly_q[9];
wire       use2_w  = dly_q[10];
wire       use3_w  = dly_q[11];
wire       wide_w  = dly_q[12];

wire [5:0] com0_w  = {2'd0, com_delay_i[ 3: 0]};
wire [5:0] com1_w  = {2'd0, com_delay_i[ 7: 4]};
wire [5:0] com2_w  = {2'd0, com_delay_i[11: 8]};
wire [5:0] com3_w  = {2'd0, com_delay_i[15:12]};

// bus cycles after the first one
reg  [1:0] more_r;
wire [1:0] lo_w = sel_q[0] ? 2'd0 : sel_q[1] ? 2'd1 : sel_q[2] ? 2'd2 : 2'd3;
wire [1:0] hi_w = sel_q[3] ? 2'd3 : sel_q[2] ? 2'd2 : sel_q[1] ? 2'd1 : 2'd0;
always @ *
begin
    if (rd_q)
        more_r = (sel_q == 4'hF) ? (wide_w ? 2'd1 : 2'd3) :
                 (sel_q == 4'h3 || sel_q == 4'hC) ? (wide_w ? 2'd0 : 2'd1) : 2'd0;
    else
        more_r = wide_w ? {1'b0, hi_w[1] & ~lo_w[1]} : hi_w - lo_w;
end

// read: first access, next access
wire [5:0] first_w = ((use3_w && com3_w > acc_w) ? com3_w : acc_w) + {5'd0, same_q & ~rec_end_q};
wire [5:0] com03_w = use0_w ? ((use3_w && com3_w > com0_w) ? com3_w : com0_w) : (use3_w ? com3_w : 6'd0);
wire [6:0] next_w  = {1'b0, acc_w} + {1'b0, com03_w} + (use2_w ? {1'b0, com2_w} : 7'd0) + 7'd2
                   - {6'd0, use0_w & (com0_w != 6'd0) & ~use2_w};
wire [6:0] next0_w = next_w + {6'd0, use0_w & (com0_w == 6'd0) & use2_w};

// write: one access, gap between two
wire [5:0] hold_w  = ((use3_w && com3_w >= wr_w) ? com3_w + 6'd1 : wr_w) + (use1_w ? com1_w : 6'd0);
wire [6:0] gap_w   = (use0_w && com0_w > 6'd1) ? {1'b0, com0_w} - 7'd1 : 7'd0;
wire [6:0] wnext_w = {1'b0, hold_w} + 7'd1 + gap_w;
wire [5:0] wrec_w  = use0_w ? com0_w + (use3_w ? {2'd0, dly_q[3:0]} : 6'd0) : 6'd0;

wire [6:0] step_w  = rd_q ? next0_w : wnext_w;
wire [8:0] steps_w = (more_r[0] ? {2'd0, step_w} : 9'd0) + (more_r[1] ? {1'b0, step_w, 1'b0} : 9'd0);

wire free_w     = (time_q == 9'd0);
wire take_rd_w  = wait_q &  rd_q & free_w & (rec_q == 6'd0);
wire take_wr_w  = wait_q & ~rd_q & free_w;

assign rd_go_o   = reading_q & (time_q == 9'd2);
assign rd_done_o = reading_q & (time_q == 9'd1);
assign wr_free_o = take_wr_w;
assign idle_o    = ~wait_q & free_w & (rec_q == 6'd0);

always @ (posedge clk_i)
if (rst_i)
begin
    wait_q     <= 1'b0;
    rd_q       <= 1'b0;
    sel_q      <= 4'd0;
    dly_q      <= 14'd0;
    reading_q  <= 1'b0;
    time_q     <= 9'd0;
    rec_q      <= 6'd0;
    rec_next_q <= 6'd0;
    rec_end_q  <= 1'b0;
    rec_edge_q <= 1'b0;
    same_q     <= 1'b0;
end
else
begin
    if (start_i)
    begin
        wait_q <= 1'b1;
        rd_q   <= start_rd_i;
        sel_q  <= start_sel_i;
        dly_q  <= memctrl_i;
    end
    else if (take_rd_w || take_wr_w)
        wait_q <= 1'b0;

    rec_end_q <= (rec_q != 6'd0) | (rec_edge_q & ~reading_q & (time_q == 9'd1));
    if (rec_q != 6'd0)  rec_q  <= rec_q - 6'd1;
    if (time_q != 9'd0) time_q <= time_q - 9'd1;

    if (take_rd_w)
    begin
        reading_q  <= 1'b1;
        time_q     <= {3'd0, first_w} + steps_w + 9'd2;
        rec_next_q <= (use0_w ? com0_w : 6'd0) + (use2_w ? com2_w + 6'd1 : 6'd0);
    end
    if (take_wr_w)
    begin
        reading_q  <= 1'b0;
        time_q     <= {3'd0, hold_w} + steps_w + 9'd1 + ((rec_q > 6'd1) ? {3'd0, rec_q} : 9'd0);
        rec_next_q <= (wrec_w > hold_w) ? wrec_w - hold_w : 6'd0;
        rec_edge_q <= (wrec_w == hold_w);
    end

    // recovery runs from the read strobe, after a write only what is left of it
    if (rd_go_o || (!reading_q && time_q == 9'd1))
        rec_q <= rec_next_q;

    if (rd_done_o)
        same_q <= 1'b1;
    if (ram_access_i || int_access_i)
        same_q <= 1'b0;
end

endmodule
