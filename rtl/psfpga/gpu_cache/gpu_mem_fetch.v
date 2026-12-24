//-----------------------------------------------------------------
// Copyright (c) 2021, admin@ultra-embedded.com
// All rights reserved.
// 
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions 
// are met:
//   - Redistributions of source code must retain the above copyright
//     notice, this list of conditions and the following disclaimer.
//   - Redistributions in binary form must reproduce the above copyright
//     notice, this list of conditions and the following disclaimer 
//     in the documentation and/or other materials provided with the 
//     distribution.
//   - Neither the name of the author nor the names of its contributors 
//     may be used to endorse or promote products derived from this 
//     software without specific prior written permission.
// 
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS 
// "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT 
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR 
// A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE AUTHOR BE 
// LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR 
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF 
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR 
// BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF 
// LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF 
// THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF 
// SUCH DAMAGE.
//-----------------------------------------------------------------
module gpu_mem_fetch
//-----------------------------------------------------------------
// Params
//-----------------------------------------------------------------
#(
     parameter AXI_ID           = 0
    ,parameter VRAM_BASE        = 0
)
//-----------------------------------------------------------------
// Ports
//-----------------------------------------------------------------
(
    // Inputs
     input           clk_i
    ,input           rst_i
    ,input           mem_command_i
    ,input           mem_write_i
    ,input  [ 14:0]  mem_addr_i
    ,input  [  1:0]  mem_len_i
    ,input  [ 15:0]  mem_write_mask_i
    ,input  [255:0]  mem_data_out_i
    ,input           axi_awready_i
    ,input           axi_wready_i
    ,input           axi_bvalid_i
    ,input  [  1:0]  axi_bresp_i
    ,input  [  3:0]  axi_bid_i
    ,input           axi_arready_i
    ,input           axi_rvalid_i
    ,input  [255:0]  axi_rdata_i
    ,input  [  1:0]  axi_rresp_i
    ,input  [  3:0]  axi_rid_i
    ,input           axi_rlast_i

    // Outputs
    ,output          mem_busy_o
    ,output          mem_data_in_valid_o
    ,output [255:0]  mem_data_in_o
    ,output          axi_awvalid_o
    ,output [ 31:0]  axi_awaddr_o
    ,output [  3:0]  axi_awid_o
    ,output [  7:0]  axi_awlen_o
    ,output [  1:0]  axi_awburst_o
    ,output          axi_wvalid_o
    ,output [255:0]  axi_wdata_o
    ,output [ 31:0]  axi_wstrb_o
    ,output          axi_wlast_o
    ,output          axi_bready_o
    ,output          axi_arvalid_o
    ,output [ 31:0]  axi_araddr_o
    ,output [  3:0]  axi_arid_o
    ,output [  7:0]  axi_arlen_o
    ,output [  1:0]  axi_arburst_o
    ,output          axi_rready_o
    ,output          busy_o
);

reg read_pending_q;
wire read_request_w = mem_command_i && !mem_write_i && !read_pending_q;
wire read_take_w = axi_arvalid_o && axi_arready_i;
wire read_done_w = read_pending_q && axi_rvalid_i && axi_rready_o;
assign axi_bready_o = 1'b1;
assign axi_rready_o = 1'b1;
assign axi_arid_o = AXI_ID;
assign axi_awid_o = AXI_ID;
assign axi_arvalid_o = read_request_w;
assign axi_araddr_o = VRAM_BASE + {12'b0, mem_addr_i, 5'b0};
assign axi_arlen_o = {6'd0, mem_len_i};     // up to 4 lines
assign axi_arburst_o = 2'b01;
assign mem_busy_o = mem_write_i ? !(axi_awready_i && axi_wready_i) :
                    (read_pending_q || !axi_arready_i);
assign mem_data_in_valid_o = read_done_w;
assign mem_data_in_o = axi_rdata_i;
always @(posedge clk_i) begin
    if (rst_i) read_pending_q <= 1'b0;
    else if (read_take_w) read_pending_q <= 1'b1;
    else if (read_done_w && axi_rlast_i) read_pending_q <= 1'b0;
end

//--------------------------------------------------------------------
// Write request
//--------------------------------------------------------------------
reg        awvalid_r;
reg [31:0] awaddr_r;

always @ *
begin
    awvalid_r = mem_command_i & mem_write_i & axi_awready_i & axi_wready_i;
    awaddr_r  = VRAM_BASE + {12'b0, mem_addr_i, 5'b0};
end

assign axi_awvalid_o = awvalid_r & axi_wready_i;
assign axi_awaddr_o  = {awaddr_r[31:5], 5'b0};
assign axi_awlen_o   = 8'b0;
assign axi_awburst_o = 2'b01;

//--------------------------------------------------------------------
// Write data
//--------------------------------------------------------------------
reg         wvalid_r;
reg [255:0] wdata_r;
reg [31:0]  wstrb_r;
reg         wlast_r;

// Byte mask version
wire [31:0] gpu_write_strb_w;

assign gpu_write_strb_w[0] = mem_write_mask_i[0];
assign gpu_write_strb_w[1] = mem_write_mask_i[0];
assign gpu_write_strb_w[2] = mem_write_mask_i[1];
assign gpu_write_strb_w[3] = mem_write_mask_i[1];
assign gpu_write_strb_w[4] = mem_write_mask_i[2];
assign gpu_write_strb_w[5] = mem_write_mask_i[2];
assign gpu_write_strb_w[6] = mem_write_mask_i[3];
assign gpu_write_strb_w[7] = mem_write_mask_i[3];
assign gpu_write_strb_w[8] = mem_write_mask_i[4];
assign gpu_write_strb_w[9] = mem_write_mask_i[4];
assign gpu_write_strb_w[10] = mem_write_mask_i[5];
assign gpu_write_strb_w[11] = mem_write_mask_i[5];
assign gpu_write_strb_w[12] = mem_write_mask_i[6];
assign gpu_write_strb_w[13] = mem_write_mask_i[6];
assign gpu_write_strb_w[14] = mem_write_mask_i[7];
assign gpu_write_strb_w[15] = mem_write_mask_i[7];
assign gpu_write_strb_w[16] = mem_write_mask_i[8];
assign gpu_write_strb_w[17] = mem_write_mask_i[8];
assign gpu_write_strb_w[18] = mem_write_mask_i[9];
assign gpu_write_strb_w[19] = mem_write_mask_i[9];
assign gpu_write_strb_w[20] = mem_write_mask_i[10];
assign gpu_write_strb_w[21] = mem_write_mask_i[10];
assign gpu_write_strb_w[22] = mem_write_mask_i[11];
assign gpu_write_strb_w[23] = mem_write_mask_i[11];
assign gpu_write_strb_w[24] = mem_write_mask_i[12];
assign gpu_write_strb_w[25] = mem_write_mask_i[12];
assign gpu_write_strb_w[26] = mem_write_mask_i[13];
assign gpu_write_strb_w[27] = mem_write_mask_i[13];
assign gpu_write_strb_w[28] = mem_write_mask_i[14];
assign gpu_write_strb_w[29] = mem_write_mask_i[14];
assign gpu_write_strb_w[30] = mem_write_mask_i[15];
assign gpu_write_strb_w[31] = mem_write_mask_i[15];

always @ *
begin
    wvalid_r = mem_command_i & mem_write_i & axi_awready_i & axi_wready_i;
    wdata_r  = mem_data_out_i;
    wstrb_r  = gpu_write_strb_w;
end

assign axi_wvalid_o = wvalid_r & axi_awready_i;
assign axi_wdata_o  = wdata_r;
assign axi_wstrb_o  = wstrb_r;
assign axi_wlast_o  = 1'b1;

//-----------------------------------------------------------------
// Write response tracking
//-----------------------------------------------------------------
reg [15:0] pending_writes_q;

always @ (posedge clk_i )
if (rst_i)
    pending_writes_q <= 16'b0;
else if ((axi_awvalid_o && axi_awready_i) != (axi_bvalid_i && axi_bready_o))
begin
    if ((axi_awvalid_o && axi_awready_i))
        pending_writes_q <= pending_writes_q + 16'd1;
    else
        pending_writes_q <= pending_writes_q - 16'd1;
end

assign busy_o = |pending_writes_q;

//-----------------------------------------------------------------
// Debug
//-----------------------------------------------------------------
`ifdef verilator

// Keep the debug name for existing simulation scripts (no speculative slots).
wire [31:0] stats_slot_hit_q = 32'd0;

reg [31:0] stats_read_reqs_q;

always @ (posedge clk_i )
if (rst_i)
    stats_read_reqs_q   <= 32'b0;
else if (axi_arvalid_o && axi_arready_i)
    stats_read_reqs_q   <= stats_read_reqs_q + 32'd1;

`endif

endmodule