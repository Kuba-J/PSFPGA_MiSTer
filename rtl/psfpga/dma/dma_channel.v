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
// Register set of one DMA channel (MADR, BCR, CHCR) and its request.
// Based on the PS-FPGA dma_channel; the transfer itself runs in dma.v, one channel at a time.
module dma_channel
#(
     parameter OTC = 0              // channel 6: only CHCR bits 24, 28, 30 can be written
)
(
     input           clk_i
    ,input           rst_i
    ,input           cfg_wr_i
    ,input  [  3:0]  cfg_addr_i
    ,input  [ 31:0]  cfg_data_i
    ,input           dreq_i
    ,input           cpu_run_i          // CPU has the bus

    ,input           begin_i            // transfer starts
    ,input           madr_wr_i          // new address after a block
    ,input  [ 23:0]  madr_i
    ,input           bc_wr_i            // new word count after a chopping window
    ,input  [ 15:0]  bc_i
    ,input           ba_dec_i           // one block done
    ,input           wait_set_i         // leave the bus to the CPU for wait_i clocks
    ,input  [  7:0]  wait_i
    ,input           done_i             // whole transfer done

    ,output [ 23:0]  madr_o
    ,output [ 31:0]  bcr_o
    ,output [ 31:0]  chcr_o
    ,output          request_o
);

localparam MODE0_IMM   = 2'd0;
localparam MODE2_LIST  = 2'd2;

reg [23:0] madr_q;
reg [15:0] bs_q;
reg [15:0] ba_q;
reg        dir_m2p_q, decr_q, chop_q;
reg [ 1:0] sync_mode_q;
reg [ 2:0] dma_win_q, cpu_win_q;
reg        busy_q, trigger_q, pause_q, snoop_q;
reg        running_q;       // mode 0: started, goes on without a new request
reg [ 7:0] wait_q;

wire chcr_wr_w = cfg_wr_i && (cfg_addr_i[3:2] == 2'd2);

always @ (posedge clk_i )
if (rst_i)
begin
    madr_q      <= 24'b0;
    bs_q        <= 16'b0;
    ba_q        <= 16'b0;
    dir_m2p_q   <= 1'b0;
    decr_q      <= (OTC != 0);
    chop_q      <= 1'b0;
    sync_mode_q <= 2'b0;
    dma_win_q   <= 3'b0;
    cpu_win_q   <= 3'b0;
    busy_q      <= 1'b0;
    trigger_q   <= 1'b0;
    pause_q     <= 1'b0;
    snoop_q     <= 1'b0;
    running_q   <= 1'b0;
    wait_q      <= 8'b0;
end
else
begin
    if (madr_wr_i) madr_q <= (sync_mode_q == MODE2_LIST) ? madr_i : {madr_i[23:2], 2'b00};
    if (bc_wr_i)   bs_q   <= bc_i;
    if (ba_dec_i)  ba_q   <= ba_q - 16'd1;

    if (begin_i)
    begin
        running_q <= 1'b1;
        if (!pause_q) trigger_q <= 1'b0;
    end
    if (done_i)
    begin
        busy_q    <= 1'b0;
        trigger_q <= 1'b0;
        running_q <= 1'b0;
    end

    if (wait_set_i)                       wait_q <= wait_i;
    else if (cpu_run_i && wait_q != 8'd0) wait_q <= wait_q - 8'd1;

    if (cfg_wr_i && cfg_addr_i[3:2] == 2'd0) madr_q <= cfg_data_i[23:0];
    if (cfg_wr_i && cfg_addr_i[3:2] == 2'd1) {ba_q, bs_q} <= cfg_data_i;
    if (chcr_wr_w)
    begin
        busy_q      <= cfg_data_i[24];
        trigger_q   <= cfg_data_i[28];
        snoop_q     <= cfg_data_i[30];
        running_q   <= 1'b0;
        wait_q      <= 8'd2;        // the CPU goes on for a clock
        if (OTC == 0)
        begin
            dir_m2p_q   <= cfg_data_i[0];
            decr_q      <= cfg_data_i[1];
            chop_q      <= cfg_data_i[8];
            sync_mode_q <= cfg_data_i[10:9];
            dma_win_q   <= cfg_data_i[18:16];
            cpu_win_q   <= cfg_data_i[22:20];
            pause_q     <= cfg_data_i[29];
        end
    end
end

assign madr_o = madr_q;
assign bcr_o  = {ba_q, bs_q};
assign chcr_o = {1'b0, snoop_q, pause_q, trigger_q, 3'b0, busy_q, 1'b0, cpu_win_q, 1'b0, dma_win_q,
                 5'b0, sync_mode_q, chop_q, 6'b0, decr_q, dir_m2p_q};

// Mode 0 runs on after its start, modes 1 and 2 ask the device again for every block
wire start_w = dreq_i || trigger_q || (running_q && sync_mode_q == MODE0_IMM);
assign request_o = busy_q && start_w && (wait_q == 8'd0 || (wait_q == 8'd1 && cpu_run_i)) && !(pause_q && trigger_q && sync_mode_q == MODE0_IMM);

endmodule
