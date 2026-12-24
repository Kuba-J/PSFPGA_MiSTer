/* ----------------------------------------------------------------------------------------------------------------------

PS-FPGA Licenses (DUAL License GPLv2 and commercial license)

This PS-FPGA source code is copyright 2019 Romain PIQUOIS and licensed under the GNU General Public License v2.0, 
 and a commercial licensing option.
If you wish to use the source code from PS-FPGA, email laxer3a [at] hotmail [dot] com for commercial licensing.

See LICENSE file.
---------------------------------------------------------------------------------------------------------------------- */

module gpu_mem_addr_gen
(
     input           clk_i
    ,input           rst_i

    ,input           req_start_i
    ,input           req_incr_i
    ,input  [ 15:0]  req_x_i
    ,input  [ 15:0]  req_y_i
    ,input  [ 15:0]  req_sizex_i
    ,input  [ 15:0]  req_sizey_i

    ,output          valid_o
    ,output [31:0]   addr_o
    ,output [3:0]    offset_o
    ,output [15:0]   mask_o
    ,output [2:0]    ahead_o
    ,output          last_line_o
    ,output          last_o
    ,input           accept_i
);

localparam PIXEL_BURST       = 16;

//-----------------------------------------------------------------
// Active / valid addr
//-----------------------------------------------------------------
reg active_q;

always @ (posedge clk_i )
if (rst_i)
    active_q <= 1'b0;
else if (req_start_i)
    active_q <= 1'b1;
else if (valid_o && last_o && accept_i)
    active_q <= 1'b0;

//-----------------------------------------------------------------
// Direction storage
//-----------------------------------------------------------------
reg req_incr_q;

always @ (posedge clk_i )
if (rst_i)
    req_incr_q <= 1'b0;
else if (req_start_i)
    req_incr_q <= req_incr_i;

//-----------------------------------------------------------------
// Dimensions
//-----------------------------------------------------------------
reg [15:0] start_x_q;
reg [15:0] start_y_q;
reg [15:0] cur_x_q;
reg [15:0] cur_y_q;
reg [15:0] end_x_q;
reg [15:0] end_y_q;

reg [15:0] start_x_r;
reg [15:0] start_y_r;
reg [15:0] cur_x_r;
reg [15:0] cur_y_r;
reg [15:0] end_x_r;
reg [15:0] end_y_r;

// This is the last access
reg         end_reached_r;

// Last column access, maybe moves to another row
reg         end_line_r;

// Next Y coordinate
wire [15:0] next_y_w            = cur_y_q + 16'd1;

// Keep logical X wider than physical VRAM to preserve X=1023 wrap.
wire first_block_w = cur_x_q[15:4] == start_x_q[15:4];
wire last_block_w  = cur_x_q[15:4] == end_x_q[15:4];
wire [15:0] next_block_w = {cur_x_q[15:4] + 12'd1, 4'h0};
wire [15:0] prev_block_w = {cur_x_q[15:4] - 12'd1, 4'hf};

always @ *
begin
    start_x_r     = start_x_q;
    start_y_r     = start_y_q;
    cur_x_r       = cur_x_q;
    cur_y_r       = cur_y_q;
    end_x_r       = end_x_q;
    end_y_r       = end_y_q;
    end_reached_r = 1'b0;
    end_line_r    = 1'b0;

    if (req_start_i)
    begin
        if (req_incr_i)
        begin
            start_x_r = req_x_i;
            start_y_r = req_y_i;
            cur_x_r   = req_x_i;
            cur_y_r   = req_y_i;
            end_x_r   = req_x_i + req_sizex_i - 16'd1;
            end_y_r   = req_y_i + req_sizey_i;        
        end
        else
        begin
            start_x_r = req_x_i;
            end_x_r   = req_x_i + req_sizex_i-1;
            cur_x_r   = end_x_r;
            start_y_r = req_y_i;
            cur_y_r   = req_y_i;
            end_y_r   = req_y_i + req_sizey_i;
        end
    end
    else if (valid_o && accept_i)
    begin
        // Incrementing X
        if (req_incr_q)
        begin
            if (last_block_w)
            begin
                end_line_r = 1'b1;

                if (next_y_w >= end_y_r)
                begin
                    cur_y_r       = next_y_w;
                    end_reached_r = 1'b1;
                end
                else
                begin
                    cur_x_r = start_x_r;
                    cur_y_r = next_y_w;
                end
            end
            else
                cur_x_r = next_block_w;
        end
        // Decrementing X
        else
        begin
            if (first_block_w)
            begin
                end_line_r = 1'b1;

                if (next_y_w >= end_y_r)
                begin
                    cur_y_r       = next_y_w;
                    end_reached_r = 1'b1;
                end
                else
                begin
                    cur_x_r = end_x_r;
                    cur_y_r = next_y_w;
                end
            end
            else
                cur_x_r = prev_block_w;
        end
    end
end

always @ (posedge clk_i )
if (rst_i)
    start_x_q <= 16'b0;
else
    start_x_q <= start_x_r;

always @ (posedge clk_i )
if (rst_i)
    start_y_q <= 16'b0;
else
    start_y_q <= start_y_r;

always @ (posedge clk_i )
if (rst_i)
    cur_x_q <= 16'b0;
else
    cur_x_q <= cur_x_r;

always @ (posedge clk_i )
if (rst_i)
    cur_y_q <= 16'b0;
else
    cur_y_q <= cur_y_r;

always @ (posedge clk_i )
if (rst_i)
    end_x_q <= 16'b0;
else
    end_x_q <= end_x_r;

always @ (posedge clk_i )
if (rst_i)
    end_y_q <= 16'b0;
else
    end_y_q <= end_y_r;


//-----------------------------------------------------------------
// Mask
//-----------------------------------------------------------------
wire [15:0] first_mask_w = 16'hffff << start_x_q[3:0];
wire [15:0] last_mask_w = 16'hffff >> (~end_x_q[3:0]);
assign mask_o = (first_block_w ? first_mask_w : 16'hffff) &
                (last_block_w  ? last_mask_w  : 16'hffff);

//-----------------------------------------------------------------
// Outputs
//-----------------------------------------------------------------
// Valid address output
assign valid_o     = active_q;

// Full byte address to VRAM
assign addr_o      = {12'b0, cur_y_q[8:0], cur_x_q[9:4], 5'b0};

// Pixel within the line (16 pixels per 32-byte line)
assign offset_o    = cur_x_q[3:0];

// Blocks still to come in this row (max 3, not past the VRAM edge), {right to left, count}
wire [11:0] row_left_w  = req_incr_q ? (end_x_q[15:4] - cur_x_q[15:4]) : (cur_x_q[15:4] - start_x_q[15:4]);
wire [5:0]  edge_left_w = req_incr_q ? ~cur_x_q[9:4] : cur_x_q[9:4];
wire [1:0]  row_max_w   = (|row_left_w[11:2]) ? 2'd3 : row_left_w[1:0];
wire [1:0]  edge_max_w  = (|edge_left_w[5:2]) ? 2'd3 : edge_left_w[1:0];
assign ahead_o     = {~req_incr_q, (row_max_w < edge_max_w) ? row_max_w : edge_max_w};

// Last x axis address, could go back to the start on another y value
assign last_line_o = end_line_r;

// Last ever transaction
assign last_o      = end_reached_r;

endmodule