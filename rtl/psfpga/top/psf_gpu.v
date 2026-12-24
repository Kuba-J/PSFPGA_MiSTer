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
module psf_gpu
//-----------------------------------------------------------------
// Params
//-----------------------------------------------------------------
#(
     parameter AXI_ID           = 13
    ,parameter VRAM_BASE        = 50331648
)
//-----------------------------------------------------------------
// Ports
//-----------------------------------------------------------------
(
    // Inputs
     input           clk_i
    ,input           clk_gpu_i
    ,input           timing_pal_i
    ,input           rst_gpu_i
    ,input           gpu_bus_slot_i
    ,input           rst_i
    ,input           allow480i_i
    ,input  [ 31:0]  cfg_addr_i
    ,input  [ 31:0]  cfg_data_wr_i
    ,input           cfg_stb_i
    ,input           cfg_we_i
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
    ,input           display_field_i
    ,input           display_stat31_i
    ,input           display_stat13_i
    ,input           display_hblank_i
    ,input           display_vblank_i
    ,input           gpu_status_wait_i
    ,input           gpu_m2p_valid_i
    ,input  [ 31:0]  gpu_m2p_data_i
    ,input           gpu_p2m_accept_i

    // Outputs
    ,output [ 31:0]  cfg_data_rd_o
    ,output          cfg_ack_o
    ,output          cfg_stall_o
    ,output          irq_o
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
    ,output [  9:0]  display_res_x_o
    ,output [  8:0]  display_res_y_o
    ,output [  9:0]  display_x_o
    ,output [  8:0]  display_y_o
    ,output          display_interlaced_o
    ,output          display_pal_o
    ,output          gpu_dma_copy_o
    ,output          gpu_m2p_dreq_o
    ,output          gpu_m2p_accept_o
    ,output          gpu_p2m_dreq_o
    ,output          gpu_p2m_valid_o
    ,output [ 31:0]  gpu_p2m_data_o
);



reg cfg_pending_q, cfg_req_tgl_q, cfg_ack_q;
reg cfg_we_q;
reg [1:0] cfg_adr_q;
reg [31:0] cfg_wr_q;
reg cfg_rsp_tgl_q, cfg_read_pending_q;
reg [31:0] cfg_result_q;
reg cfg_req_gpu_q, cfg_we_gpu_q;
reg [1:0] cfg_adr_gpu_q;
reg [31:0] cfg_wr_gpu_q;
reg cfg_rsp_cpu_q;
reg [31:0] cfg_result_cpu_q;
always @(posedge clk_gpu_i) begin
    if (rst_gpu_i) begin
        cfg_req_gpu_q <= 1'b0;
        cfg_we_gpu_q <= 1'b0;
        cfg_adr_gpu_q <= 2'd0;
        cfg_wr_gpu_q <= 32'd0;
    end else begin
        cfg_req_gpu_q <= cfg_req_tgl_q;
        cfg_we_gpu_q <= cfg_we_q;
        cfg_adr_gpu_q <= cfg_adr_q;
        cfg_wr_gpu_q <= cfg_wr_q;
    end
end
always @(posedge clk_i) begin
    if (rst_i) begin
        cfg_rsp_cpu_q <= 1'b0;
        cfg_result_cpu_q <= 32'd0;
    end else begin
        cfg_rsp_cpu_q <= cfg_rsp_tgl_q;
        cfg_result_cpu_q <= cfg_result_q;
    end
end
wire [31:0] core_cfg_rd;
wire core_cfg_rd_valid;
wire core_dma_copy;
wire core_m2p_ready, core_m2p_dreq, core_p2m_dreq, core_p2m_valid, core_gp0_ready, core_gpuread_ready;
wire [31:0] core_p2m_data;
wire cfg_done_w = cfg_pending_q && (cfg_req_tgl_q == cfg_rsp_cpu_q);
wire cfg_issue_w = !rst_gpu_i && !cfg_read_pending_q &&
                   (cfg_req_gpu_q != cfg_rsp_tgl_q) &&
                   (cfg_adr_gpu_q != 2'd0 ||
                    (cfg_we_gpu_q ? core_gp0_ready : core_gpuread_ready));
assign cfg_stall_o = !cfg_done_w;
assign cfg_ack_o = cfg_ack_q;
assign cfg_data_rd_o = cfg_result_cpu_q;
always @(posedge clk_i) begin
    if (rst_i) begin
        cfg_pending_q <= 1'b0;
        cfg_req_tgl_q <= 1'b0;
        cfg_ack_q <= 1'b0;
    end else begin
        cfg_ack_q <= 1'b0;
        if (cfg_done_w && cfg_stb_i) begin
            cfg_pending_q <= 1'b0;
            cfg_ack_q <= 1'b1;
        end else if (!cfg_pending_q && !cfg_ack_q && cfg_stb_i) begin
            cfg_pending_q <= 1'b1;
            cfg_req_tgl_q <= ~cfg_req_tgl_q;
            cfg_we_q <= cfg_we_i;
            cfg_adr_q <= cfg_addr_i[3:2];
            cfg_wr_q <= cfg_data_wr_i;
        end
    end
end
always @(posedge clk_gpu_i) begin
    if (rst_gpu_i) begin
        cfg_rsp_tgl_q <= 1'b0;
        cfg_read_pending_q <= 1'b0;
        cfg_result_q <= 32'd0;
    end else begin
        if (cfg_issue_w) begin
            if (cfg_we_gpu_q) cfg_rsp_tgl_q <= cfg_req_gpu_q;
            else cfg_read_pending_q <= 1'b1;
        end
        if (cfg_read_pending_q && core_cfg_rd_valid) begin
            cfg_result_q <= core_cfg_rd;
            cfg_read_pending_q <= 1'b0;
            cfg_rsp_tgl_q <= cfg_req_gpu_q;
        end
    end
end

reg dma_copy_q;
reg m2p_accept_q, m2p_dreq_q, p2m_dreq_q, p2m_valid_q;
reg [31:0] p2m_data_q;
wire dma_slot_w = gpu_bus_slot_i && !rst_gpu_i && !cfg_issue_w;
wire dma_push_w = dma_slot_w && gpu_m2p_valid_i;
wire dma_pop_w = dma_slot_w && gpu_p2m_accept_i && core_p2m_valid;
assign gpu_dma_copy_o = dma_copy_q;
assign gpu_m2p_accept_o = m2p_accept_q;
assign gpu_m2p_dreq_o = m2p_dreq_q;
assign gpu_p2m_dreq_o = p2m_dreq_q;
assign gpu_p2m_valid_o = p2m_valid_q;
assign gpu_p2m_data_o = p2m_data_q;
always @(posedge clk_gpu_i) begin
    if (rst_gpu_i) begin
        dma_copy_q <= 1'b0;
        m2p_accept_q <= 1'b0;
        m2p_dreq_q <= 1'b0;
        p2m_dreq_q <= 1'b0;
        p2m_valid_q <= 1'b0;
        p2m_data_q <= 32'd0;
    end else if (gpu_bus_slot_i) begin
        m2p_accept_q <= dma_push_w && core_m2p_ready;
        dma_copy_q <= core_dma_copy;
        m2p_dreq_q <= core_m2p_dreq;
        p2m_dreq_q <= core_p2m_dreq;
        p2m_valid_q <= dma_pop_w && core_p2m_valid;
        if (dma_pop_w && core_p2m_valid) p2m_data_q <= core_p2m_data;
    end
end
wire cache_write_busy;

//--------------------------------------
// Plumbing between GPU and Memory System
//--------------------------------------
wire          gpu_command_w;
wire [  1:0]  gpu_size_w;
wire          gpu_write_w;
wire [ 14:0]  gpu_addr_w;
wire [  2:0]  gpu_sub_addr_w;
wire [ 15:0]  gpu_write_mask_w;
wire [  2:0]  gpu_ahead_w;
wire [255:0]  gpu_data_out_w;
wire          gpu_busy_w;
wire          gpu_data_in_valid_w;
wire [255:0]  gpu_data_in_w;

reg [1:0] timing_pal_sync;
always @(posedge clk_gpu_i) begin
    if (rst_gpu_i) timing_pal_sync <= 2'b00;
    else timing_pal_sync <= {timing_pal_sync[0],timing_pal_i};
end

gpu 
u_core
(
     .clk           (clk_gpu_i)
    ,.i_nrst        (~rst_gpu_i)
    ,.timing_pal_i  (timing_pal_sync[1])

    ,.DIP_AllowDither(1'b1)
    ,.DIP_ForceDither(1'b0)
    ,.DIP_Allow480i(allow480i_i)
    ,.DIP_ForceInterlaceField(1'b0)

    ,.IRQRequest     (irq_o)

    // --------------------------------------
    // DMA
    // --------------------------------------
    ,.gpu_status_wait_i(gpu_status_wait_i || cache_write_busy)
    ,.gpu_m2p_dreq_i(core_m2p_dreq)
    ,.gpu_m2p_valid_o(dma_push_w)
    ,.gpu_m2p_data_o(gpu_m2p_data_i)
    ,.gpu_m2p_accept_i(core_m2p_ready)
    ,.gpu_cpu_gp0_ready_o(core_gp0_ready)
    ,.gpu_cpu_gpuread_ready_o(core_gpuread_ready)
    ,.gpu_p2m_dreq_i(core_p2m_dreq)
    ,.gpu_p2m_valid_i(core_p2m_valid)
    ,.gpu_p2m_data_i(core_p2m_data)
    ,.gpu_p2m_accept_o(dma_pop_w)
    ,.o_dma_copy     (core_dma_copy)

    // --------------------------------------
    // Memory Interface
    // --------------------------------------
    ,.o_command      (gpu_command_w)
    ,.i_busy         (gpu_busy_w)
    ,.o_commandSize  (gpu_size_w)
    
    ,.o_write        (gpu_write_w)
    ,.o_adr          (gpu_addr_w)
    ,.o_subadr       (gpu_sub_addr_w)
    ,.o_writeMask    (gpu_write_mask_w)
    ,.o_ahead        (gpu_ahead_w)

    ,.i_dataIn       (gpu_data_in_w)
    ,.i_dataInValid  (gpu_data_in_valid_w)
    ,.o_dataOut      (gpu_data_out_w)

    // --------------------------------------
    //   Display Controller
    // --------------------------------------
    ,.display_res_x_o(display_res_x_o)
    ,.display_res_y_o(display_res_y_o)
    ,.display_x_o(display_x_o)
    ,.display_y_o(display_y_o)
    ,.display_interlaced_o(display_interlaced_o)
    ,.display_pal_o(display_pal_o)
    ,.display_field_i(display_field_i)
    ,.display_stat31_i(display_stat31_i)
    ,.display_stat13_i(display_stat13_i)
    ,.display_hblank_i(display_hblank_i)
    ,.display_vblank_i(display_vblank_i)    
    
    // --------------------------------------
    //   CPU Bus
    // --------------------------------------
    ,.gpuAdr         (cfg_adr_gpu_q)
    ,.gpuSel         (cfg_issue_w)
    ,.write          (cfg_issue_w & cfg_we_gpu_q)
    ,.read           (cfg_issue_w & ~cfg_we_gpu_q)
    ,.cpuDataIn      (cfg_wr_gpu_q)
    ,.cpuDataOut     (core_cfg_rd)
    ,.validDataOut   (core_cfg_rd_valid)
);

//-----------------------------------------------------------------
// GPU Mem Cache
//-----------------------------------------------------------------
gpu_mem_cache
#(
     .AXI_ID(AXI_ID)
    ,.VRAM_BASE(VRAM_BASE)
)
u_cache
(
     .clk_i(clk_gpu_i)
    ,.rst_i(rst_gpu_i)

    ,.gpu_command_i(gpu_command_w)
    ,.gpu_size_i(gpu_size_w)
    ,.gpu_write_i(gpu_write_w)
    ,.gpu_addr_i(gpu_addr_w)
    ,.gpu_sub_addr_i(gpu_sub_addr_w)
    ,.gpu_write_mask_i(gpu_write_mask_w)
    ,.gpu_ahead_i(gpu_ahead_w)
    ,.gpu_data_out_i(gpu_data_out_w)
    ,.gpu_busy_o(gpu_busy_w)
    ,.gpu_data_in_valid_o(gpu_data_in_valid_w)
    ,.gpu_data_in_o(gpu_data_in_w)
    ,.gpu_write_busy_o(cache_write_busy)

    ,.axi_awvalid_o(axi_awvalid_o)
    ,.axi_awaddr_o(axi_awaddr_o)
    ,.axi_awid_o(axi_awid_o)
    ,.axi_awlen_o(axi_awlen_o)
    ,.axi_awburst_o(axi_awburst_o)
    ,.axi_wvalid_o(axi_wvalid_o)
    ,.axi_wdata_o(axi_wdata_o)
    ,.axi_wstrb_o(axi_wstrb_o)
    ,.axi_wlast_o(axi_wlast_o)
    ,.axi_bready_o(axi_bready_o)
    ,.axi_arvalid_o(axi_arvalid_o)
    ,.axi_araddr_o(axi_araddr_o)
    ,.axi_arid_o(axi_arid_o)
    ,.axi_arlen_o(axi_arlen_o)
    ,.axi_arburst_o(axi_arburst_o)
    ,.axi_rready_o(axi_rready_o)
    ,.axi_awready_i(axi_awready_i)
    ,.axi_wready_i(axi_wready_i)
    ,.axi_bvalid_i(axi_bvalid_i)
    ,.axi_bresp_i(axi_bresp_i)
    ,.axi_bid_i(axi_bid_i)
    ,.axi_arready_i(axi_arready_i)
    ,.axi_rvalid_i(axi_rvalid_i)
    ,.axi_rdata_i(axi_rdata_i)
    ,.axi_rresp_i(axi_rresp_i)
    ,.axi_rid_i(axi_rid_i)
    ,.axi_rlast_i(axi_rlast_i)
);

`ifdef verilator
function [0:0] invalidate_cache; /*verilator public*/
integer i;
begin
    for (i=0;i<1024;i=i+1)
    begin
    	u_cache.u_tag0.ram[i] = 0;
    end

    invalidate_cache = 1'b1;
end
endfunction
`endif


endmodule
