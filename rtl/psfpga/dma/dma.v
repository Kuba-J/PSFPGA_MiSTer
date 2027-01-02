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
// DMA controller: registers, DPCR priorities, DICR and the transfer of one channel at a time.
// Based on the PS-FPGA dma. Behaviour and timing follow psx-spx and DMA tests measured on a console.
module dma
(
     input           clk_i
    ,input           rst_i

    // registers 1F801080 - 1F8010FF, whole words
    ,input  [  6:0]  cfg_addr_i
    ,input  [ 31:0]  cfg_data_wr_i
    ,input           cfg_rd_i
    ,input           cfg_wr_i
    ,output [ 31:0]  cfg_data_rd_o
    ,output [ 23:0]  cfg_madr_o         // MADR and BCR of the addressed channel
    ,output [ 31:0]  cfg_bcr_o
    ,output          irq_o

    // CPU
    ,input           can_start_i        // bus free, last transfer out
    ,input           cpu_run_i          // CPU has the bus
    ,output          request_o
    ,output          active_o

    // RAM -> device: up to 4 words per request
    ,output          rd_req_o
    ,output [ 22:0]  rd_addr_o
    ,output [  2:0]  rd_len_o           // words - 1
    ,input           rd_taken_i
    ,input           rd_valid_i
    ,input  [ 31:0]  rd_data_i

    // device -> RAM
    ,output          wr_empty_o
    ,output [ 22:0]  wr_addr_o
    ,output [ 31:0]  wr_data_o
    ,input           wr_pop_i
    ,output          wr_busy_o          // more words on the way
    ,output          wr_near_empty_o

    // device requests
    ,input           mdec_in_dreq_i
    ,input           mdec_out_dreq_i
    ,input           gpu_dreq_i
    ,input           gpu_copy_i
    ,input           spu_dreq_i

    // device data
    ,output          mdec_wr_o
    ,output          gpu_wr_o
    ,output [ 31:0]  dev_data_o
    ,output          spu_wr_o
    ,output [ 15:0]  spu_data_o
    ,input           spu_full_i
    ,output          mdec_rd_o
    ,input  [ 31:0]  mdec_data_i
    ,input           mdec_empty_i
    ,output          gpu_rd_o
    ,input  [ 31:0]  gpu_data_i
    ,input           gpu_empty_i
    ,output          spu_rd_o
    ,input  [ 15:0]  spu_data_i
    ,input           spu_empty_i
    ,output          cd_rd_o
    ,input  [  7:0]  cd_data_i

    // memory control: 1F801014, 1F801018, 1F801020
    ,input  [ 31:0]  mc_spu_delay_i
    ,input  [ 31:0]  mc_cdrom_delay_i
    ,input  [ 31:0]  mc_com_delay_i

    // state
    ,output          gpu_wait_o         // channel 2 busy, waiting for its next block
    ,output [  2:0]  ch_o
    ,output          dir_m2p_o
    ,output          working_o
    ,output [ 16:0]  words_o
    ,output [  1:0]  sync_mode_o
    ,output [ 31:0]  dbg_dicr_o
    ,output [ 31:0]  dbg_chcr1_o
    ,output          dbg_done1_o
);

localparam MODE0_IMM   = 2'd0;
localparam MODE1_BLOCK = 2'd1;
localparam MODE2_LIST  = 2'd2;

localparam STATE_W     = 3;
localparam STATE_IDLE  = 3'd0;
localparam STATE_DESC  = 3'd2;
localparam STATE_RUN   = 3'd3;
localparam STATE_SLOW  = 3'd4;
localparam STATE_END   = 3'd5;

// console timing in clocks
localparam ROW_READ    = 5'd4;      // next DRAM row
localparam ROW_WRITE   = 5'd5;
localparam REFRESH     = 5'd10;     // once in 256 words
localparam START_IN    = 8'd4;      // first device read
localparam LIST_DATA   = 13'd4;     // list node with data
localparam LIST_END    = 13'd5;     // end of the list
localparam WAIT_BLOCK  = 8'd1;      // CPU between two blocks
localparam WAIT_COPY   = 8'd5;      // while the GPU copies to or from VRAM
localparam WAIT_LIST   = 8'd2;

reg [STATE_W-1:0] state_q;

//-----------------------------------------------------------------
// Channels
//-----------------------------------------------------------------
wire [ 6:0]  ch_req_w;
wire [167:0] ch_madr_w;
wire [223:0] ch_bcr_w;
wire [223:0] ch_chcr_w;
wire [ 6:0]  ch_dreq_w = {1'b0, 1'b0, spu_dreq_i, 1'b1, gpu_dreq_i, mdec_out_dreq_i, mdec_in_dreq_i};

reg  [ 2:0]  ch_q;
reg          begin_r, madr_wr_r, bc_wr_r, ba_dec_r, wait_set_r, done_r;
reg  [23:0]  madr_r;
reg  [ 7:0]  wait_r;
reg  [16:0]  bc_left_q;         // mode 0: words after this window

genvar g;
generate
for (g = 0; g < 7; g = g + 1)
begin : u_ch
    wire sel_w = (ch_q == g);
    dma_channel #(.OTC(g == 6)) u_regs
    (
         .clk_i(clk_i), .rst_i(rst_i)
        ,.cfg_wr_i(cfg_wr_i && (cfg_addr_i[6:4] == g))
        ,.cfg_addr_i(cfg_addr_i[3:0])
        ,.cfg_data_i(cfg_data_wr_i)
        ,.dreq_i(ch_dreq_w[g])
        ,.cpu_run_i(cpu_run_i)
        ,.begin_i(begin_r && sel_w)
        ,.madr_wr_i(madr_wr_r && sel_w)
        ,.madr_i(madr_r)
        ,.bc_wr_i(bc_wr_r && sel_w)
        ,.bc_i(bc_left_q[15:0])
        ,.ba_dec_i(ba_dec_r && sel_w)
        ,.wait_set_i(wait_set_r && sel_w)
        ,.wait_i(wait_r)
        ,.done_i(done_r && sel_w)
        ,.madr_o(ch_madr_w[g*24 +: 24])
        ,.bcr_o(ch_bcr_w[g*32 +: 32])
        ,.chcr_o(ch_chcr_w[g*32 +: 32])
        ,.request_o(ch_req_w[g])
    );
end
endgenerate

//-----------------------------------------------------------------
// 1F8010F0h - DPCR, 1F8010F4h - DICR
//-----------------------------------------------------------------
reg [31:0] dpcr_q;
reg [ 6:0] dicr_mode_q, dicr_en_q, dicr_flag_q;
reg        dicr_force_q, dicr_master_q;
reg        irq_set_r;

wire dpcr_wr_w = cfg_wr_i && (cfg_addr_i[6:2] == 5'h1c);
wire dicr_wr_w = cfg_wr_i && (cfg_addr_i[6:2] == 5'h1d);
wire dicr_irq_w = dicr_force_q || (dicr_master_q && (dicr_flag_q != 7'd0));
wire [31:0] dicr_w = {dicr_irq_w, dicr_flag_q, dicr_master_q, dicr_en_q, dicr_force_q, 8'b0, dicr_mode_q};
wire [ 6:0] ch_onehot_w = 7'd1 << ch_q;

always @ (posedge clk_i )
if (rst_i)
begin
    dpcr_q        <= 32'h07654321;
    dicr_mode_q   <= 7'b0;
    dicr_en_q     <= 7'b0;
    dicr_flag_q   <= 7'b0;
    dicr_force_q  <= 1'b0;
    dicr_master_q <= 1'b0;
end
else
begin
    if (dpcr_wr_w) dpcr_q <= cfg_data_wr_i;
    if (dicr_wr_w)
    begin
        dicr_mode_q   <= cfg_data_wr_i[6:0];
        dicr_force_q  <= cfg_data_wr_i[15];
        dicr_en_q     <= cfg_data_wr_i[22:16];
        dicr_master_q <= cfg_data_wr_i[23];
    end
    // flags: write 1 to clear, set at the end if the channel and the master enable are on
    dicr_flag_q <= (dicr_flag_q & ~(dicr_wr_w ? cfg_data_wr_i[30:24] : 7'd0)) |
                   ((irq_set_r && dicr_master_q) ? (ch_onehot_w & dicr_en_q) : 7'd0);
end

assign irq_o = dicr_irq_w;

//-----------------------------------------------------------------
// Register read
//-----------------------------------------------------------------
wire [23:0] rd_madr_w = ch_madr_w[cfg_addr_i[6:4]*24 +: 24];
wire [31:0] rd_bcr_w  = ch_bcr_w[cfg_addr_i[6:4]*32 +: 32];
wire [31:0] rd_chcr_w = ch_chcr_w[cfg_addr_i[6:4]*32 +: 32];
assign cfg_madr_o = rd_madr_w;
assign cfg_bcr_o  = rd_bcr_w;

reg [31:0] cfg_rd_q;
always @ (posedge clk_i )
if (rst_i)
    cfg_rd_q <= 32'b0;
else if (cfg_rd_i)
begin
    if (cfg_addr_i[6:4] == 3'd7)
        case (cfg_addr_i[3:2])
        2'd0: cfg_rd_q <= dpcr_q;
        2'd1: cfg_rd_q <= dicr_w;
        2'd2: cfg_rd_q <= 32'h7FFAC68B;
        2'd3: cfg_rd_q <= 32'h00FFFFF7;
        endcase
    else
        case (cfg_addr_i[3:2])
        2'd0: cfg_rd_q <= {8'b0, rd_madr_w};
        2'd1: cfg_rd_q <= rd_bcr_w;
        2'd2: cfg_rd_q <= rd_chcr_w;
        2'd3: cfg_rd_q <= 32'b0;
        endcase
end
assign cfg_data_rd_o = cfg_rd_q;

//-----------------------------------------------------------------
// Priority: lowest DPCR number first, then the higher channel
//-----------------------------------------------------------------
reg [2:0] sel_r;
reg [3:0] best_r;
integer i;
always @ *
begin
    sel_r  = 3'd0;
    best_r = 4'd8;
    for (i = 0; i < 7; i = i + 1)
        if (ch_req_w[i] && dpcr_q[i*4+3] && ({1'b0, dpcr_q[i*4 +: 3]} <= best_r))
        begin
            sel_r  = i[2:0];
            best_r = {1'b0, dpcr_q[i*4 +: 3]};
        end
end

reg       req_q;
reg [2:0] last_ch_q;        // channel of the last transfer, its RAM writes may still go out
wire      start_w = (state_q == STATE_IDLE) && req_q && can_start_i;
always @ (posedge clk_i )
if (rst_i)
begin
    req_q     <= 1'b0;
    ch_q      <= 3'd0;
    last_ch_q <= 3'd0;
end
else
begin
    req_q <= (state_q == STATE_IDLE) && !start_w && (best_r != 4'd8);
    if (state_q == STATE_IDLE && !start_w) ch_q <= sel_r;
    if (start_w) last_ch_q <= ch_q;
end

//-----------------------------------------------------------------
// Transfer
//-----------------------------------------------------------------
wire [31:0] act_bcr_w  = ch_bcr_w[ch_q*32 +: 32];
wire [31:0] act_chcr_w = ch_chcr_w[ch_q*32 +: 32];
wire [23:0] act_madr_w = ch_madr_w[ch_q*24 +: 24];

wire        m2p_w   = act_chcr_w[0];
wire        decr_w  = act_chcr_w[1];
wire [ 1:0] mode_w  = act_chcr_w[10:9];
// the end marker is only seen when the next node is due
wire        list_w  = (mode_w == MODE2_LIST) && m2p_w && !act_madr_w[23];
wire        chop_w  = act_chcr_w[8] && (mode_w == MODE0_IMM);
wire [16:0] bs_w    = {act_bcr_w[15:0] == 16'd0, act_bcr_w[15:0]};
wire [ 7:0] win_w   = 8'd1 << act_chcr_w[18:16];
wire        cut_w   = chop_w && (bs_w > {9'd0, win_w});
wire [16:0] first_w = cut_w ? {9'd0, win_w} : bs_w;
wire [ 2:0] first_n_w = decr_w ? 3'd1 : (first_w > 17'd4) ? 3'd4 : first_w[2:0];

reg [23:0] addr_q;          // address of the next word
reg [16:0] cnt_q;           // words still to move
reg [23:0] rd_addr_q;       // next RAM read
reg [16:0] rd_left_q;       // words still to read
reg [ 1:0] rd_wait_q;       // requests not taken yet
reg [23:0] next_q;
reg [12:0] slow_q;          // clocks for DRAM rows and refresh
reg [ 7:0] ref_q;
reg [ 7:0] tick_q;          // clocks until the next device access
reg        half_q;
reg [ 1:0] byte_q;

wire run_w = (state_q == STATE_RUN);

// --- RAM -> device
wire [31:0] word_w    = rd_data_i;
wire        word_v_w  = rd_valid_i && run_w && m2p_w && (cnt_q != 17'd0);
wire [ 7:0] hdr_len_w = word_w[31:24];
wire        dev_v_w   = word_v_w;

wire [ 2:0] rd_n_w    = decr_w ? 3'd1 : (rd_left_q > 17'd4) ? 3'd4 : rd_left_q[2:0];
wire        spu_room_w;
wire        rd_go_w   = run_w && m2p_w && (rd_left_q != 17'd0) && (rd_wait_q < 2'd2) && spu_room_w;

reg         rd_req_q;
reg [22:0]  rd_req_addr_q;
reg [ 2:0]  rd_req_len_q;
assign rd_req_o  = rd_req_q;
assign rd_addr_o = rd_req_addr_q;
assign rd_len_o  = rd_req_len_q;

reg         mdec_wr_q, gpu_wr_q;
reg [31:0]  dev_data_q;
always @ (posedge clk_i )
begin
    mdec_wr_q  <= !rst_i && dev_v_w && (ch_q == 3'd0);
    gpu_wr_q   <= !rst_i && dev_v_w && (ch_q == 3'd2);
    dev_data_q <= word_w;
end
assign mdec_wr_o  = mdec_wr_q;
assign gpu_wr_o   = gpu_wr_q;
assign dev_data_o = dev_data_q;

// --- SPU: 16 bit port, own rate
// 1F801014: bit 29 picks the DMA timing in bits 24-27, otherwise the normal access time is used
reg  [ 4:0] spu_half_q;
always @ (posedge clk_i )
    spu_half_q <= mc_spu_delay_i[29] ? ({1'b0, mc_spu_delay_i[27:24]} + 5'd2) :
                                       ({1'b0, mc_spu_delay_i[7:4]} + 5'd2);

(* ramstyle = "MLAB, no_rw_check" *) reg [31:0] sb_mem [0:15];
reg [ 3:0] sb_wp_q, sb_rp_q;
reg [ 4:0] sb_cnt_q;        // words in the buffer
reg [ 4:0] sb_late_q;       // clocks lost on a slow RAM read, made up with the next words
reg [ 4:0] sb_res_q;        // words in the buffer or asked for
wire sb_push_w = dev_v_w && (ch_q == 3'd4);
wire spu_wr_w  = (sb_cnt_q != 5'd0) && (tick_q == 8'd0) && !spu_full_i;
wire sb_pop_w  = spu_wr_w && half_q;
wire [4:0] spu_gap_w  = spu_half_q - 5'd1;
wire [4:0] spu_gain_w = (sb_late_q < spu_gap_w) ? sb_late_q : spu_gap_w;
assign spu_room_w = (ch_q != 3'd4) || (sb_res_q <= 5'd12);
wire [31:0] sb_word_w = sb_mem[sb_rp_q];
assign spu_wr_o   = spu_wr_w && (ch_q == 3'd4) && m2p_w;
assign spu_data_o = half_q ? sb_word_w[31:16] : sb_word_w[15:0];
always @ (posedge clk_i ) if (sb_push_w) sb_mem[sb_wp_q] <= word_w;

// --- device -> RAM
// CD: 8 bit port, 1F801018 and 1F801020 give the time of one byte
reg  [ 7:0] cd_byte_q;
wire [ 7:0] cd_acc_w = {4'd0, mc_cdrom_delay_i[7:4]};
always @ (posedge clk_i )
    cd_byte_q <= cd_acc_w + 8'd2 + ((mc_cdrom_delay_i[8] && mc_com_delay_i[3:0] != 4'd0) ? ({4'd0, mc_com_delay_i[3:0]} - 8'd1) : 8'd0);

reg        wf_push_r;
reg [31:0] wf_data_r;
reg        dev_go_r;        // one device access this clock
reg        dev_last_r;      // it completes a word
reg [31:0] shift_q;

wire wf_room_w;
wire in_run_w = run_w && !m2p_w && (cnt_q != 17'd0) && (tick_q == 8'd0) && wf_room_w;

always @ *
begin
    dev_go_r   = 1'b0;
    dev_last_r = 1'b1;
    wf_data_r  = 32'hFFFFFFFF;
    case (ch_q)
    3'd1: begin dev_go_r = in_run_w && !mdec_empty_i; wf_data_r = mdec_data_i; end
    3'd2: begin dev_go_r = in_run_w && !gpu_empty_i;  wf_data_r = gpu_data_i;  end
    3'd3: begin dev_go_r = in_run_w; dev_last_r = (byte_q == 2'd3); wf_data_r = {cd_data_i, shift_q[31:8]}; end
    3'd4: begin dev_go_r = in_run_w && !spu_empty_i; dev_last_r = half_q; wf_data_r = {spu_data_i, shift_q[31:16]}; end
    3'd6: begin dev_go_r = in_run_w; wf_data_r = (cnt_q == 17'd1) ? 32'h00FFFFFF : {8'd0, (addr_q[23:2] - 22'd1), 2'b00}; end
    default: dev_go_r = in_run_w;
    endcase
    wf_push_r = dev_go_r && dev_last_r;
end

// the first access of a slow device
wire [7:0] dev_first_w = (ch_q == 3'd3) ? cd_acc_w : (ch_q == 3'd4) ? ({3'd0, spu_half_q} - 8'd3) :
                          (ch_q == 3'd6) ? 8'hff : 8'd0;

assign mdec_rd_o = dev_go_r && (ch_q == 3'd1);
assign gpu_rd_o  = dev_go_r && (ch_q == 3'd2);
assign cd_rd_o   = dev_go_r && (ch_q == 3'd3);
assign spu_rd_o  = dev_go_r && (ch_q == 3'd4);

// write FIFO, addresses above the 8 MB RAM area are not written
(* ramstyle = "MLAB, no_rw_check" *) reg [52:0] wf_mem [0:31];
reg [ 4:0] wf_wp_q, wf_rp_q;
reg [ 5:0] wf_cnt_q;
wire       wf_wr_w = wf_push_r && !addr_q[23];
assign wf_room_w       = (wf_cnt_q < 6'd31);
assign wr_empty_o      = (wf_cnt_q == 6'd0);
assign wr_near_empty_o = (wf_cnt_q < 6'd2);
assign {wr_addr_o, wr_data_o} = {wf_mem[wf_rp_q][52:32], 2'b00, wf_mem[wf_rp_q][31:0]};
assign wr_busy_o       = run_w && !m2p_w && (cnt_q != 17'd0) && !(ch_q == 3'd1 && mdec_empty_i) && !(ch_q == 3'd2 && gpu_empty_i);
always @ (posedge clk_i ) if (wf_wr_w) wf_mem[wf_wp_q] <= {addr_q[22:2], wf_data_r};
always @ (posedge clk_i )
if (rst_i)
begin
    wf_wp_q  <= 5'd0;
    wf_rp_q  <= 5'd0;
    wf_cnt_q <= 6'd0;
end
else
begin
    if (wf_wr_w)  wf_wp_q <= wf_wp_q + 5'd1;
    if (wr_pop_i) wf_rp_q <= wf_rp_q + 5'd1;
    wf_cnt_q <= wf_cnt_q + {5'd0, wf_wr_w} - {5'd0, wr_pop_i};
end

// --- one word moved
wire        move_w    = m2p_w ? dev_v_w : wf_push_r;
wire [23:0] addr_n_w  = decr_w ? (addr_q - 24'd4) : (addr_q + 24'd4);
// the SPU is slower than the RAM, rows and refresh fit in between
wire        row_w     = move_w && (ch_q != 3'd4) && (cnt_q != 17'd1) && (addr_n_w[10] != addr_q[10]);
// a CD word takes longer, so more refreshes per word
wire [ 8:0] ref_n_w   = {1'b0, ref_q} + ((ch_q == 3'd3) ? 9'd8 : 9'd1);
wire        ref_w     = move_w && (ch_q != 3'd4) && (ref_n_w[8]);
wire [ 4:0] extra_w   = (row_w ? (m2p_w ? ROW_READ : ROW_WRITE) : 5'd0) + (ref_w ? REFRESH : 5'd0);

// clocks lost on a slow SDRAM read count as row and refresh time
wire        late_w    = run_w && m2p_w && (cnt_q != 17'd0) && !rd_valid_i && (slow_q != 13'd0);

wire        all_moved_w = (cnt_q == 17'd0) && (ch_q != 3'd4 || !m2p_w || sb_cnt_q == 5'd0);

// --- end of a block
wire last_w  = all_moved_w || (move_w && (cnt_q == 17'd1) && (ch_q != 3'd4));
wire slow_w  = m2p_w && (slow_q != 13'd0 || extra_w != 5'd0);
wire end_w   = ((state_q == STATE_RUN) && last_w && !slow_w) ||
               ((state_q == STATE_SLOW) && (slow_q <= 13'd1)) ||
               (state_q == STATE_END);

always @ *
begin
    begin_r    = start_w;
    madr_wr_r  = 1'b0;
    bc_wr_r    = 1'b0;
    ba_dec_r   = 1'b0;
    wait_set_r = 1'b0;
    done_r     = 1'b0;
    irq_set_r  = 1'b0;
    madr_r     = move_w ? addr_n_w : addr_q;
    wait_r     = (gpu_copy_i && ch_q == 3'd2) ? WAIT_COPY : WAIT_BLOCK;
    if (end_w)
    begin
        case (mode_w)
        MODE1_BLOCK:
        begin
            madr_wr_r  = 1'b1;
            ba_dec_r   = 1'b1;
            done_r     = (act_bcr_w[31:16] == 16'd1);
        end
        MODE2_LIST:
        begin
            madr_wr_r  = 1'b1;
            madr_r     = next_q;
            done_r     = act_madr_w[23] || !m2p_w;
            wait_r     = WAIT_LIST;
        end
        default:
        begin
            madr_wr_r  = chop_w;
            bc_wr_r    = chop_w;
            done_r     = (bc_left_q == 17'd0);
            wait_r     = (8'd1 << act_chcr_w[22:20]) + {7'd0, act_chcr_w[22:20] != 3'd0};
        end
        endcase
        wait_set_r = !done_r;
        irq_set_r  = done_r || (dicr_mode_q[ch_q] && mode_w != MODE0_IMM);
    end
end

always @ (posedge clk_i )
if (rst_i)
begin
    state_q   <= STATE_IDLE;
    addr_q    <= 24'd0;
    cnt_q     <= 17'd0;
    bc_left_q <= 17'd0;
    rd_addr_q <= 24'd0;
    rd_left_q <= 17'd0;
    rd_wait_q <= 2'd0;
    rd_req_q  <= 1'b0;
    next_q    <= 24'd0;
    slow_q    <= 13'd0;
    ref_q     <= 8'd0;
    tick_q    <= 8'd0;
    half_q    <= 1'b0;
    byte_q    <= 2'd0;
    shift_q   <= 32'd0;
    sb_wp_q   <= 4'd0;
    sb_rp_q   <= 4'd0;
    sb_cnt_q  <= 5'd0;
    sb_res_q  <= 5'd0;
    sb_late_q <= 5'd0;
end
else
begin
    rd_req_q <= 1'b0;
    if (tick_q != 8'd0) tick_q <= tick_q - 8'd1;

    // RAM reads
    if (rd_go_w)
    begin
        rd_req_q      <= 1'b1;
        rd_req_addr_q <= {rd_addr_q[22:2], 2'b00};
        rd_req_len_q  <= rd_n_w - 3'd1;
        rd_addr_q     <= decr_w ? (rd_addr_q - 24'd4) : (rd_addr_q + {19'd0, rd_n_w, 2'b00});
        rd_left_q     <= rd_left_q - {14'd0, rd_n_w};
    end
    rd_wait_q <= rd_wait_q + {1'b0, rd_go_w || (start_w && m2p_w && !(mode_w == MODE2_LIST && !list_w))} - {1'b0, rd_taken_i};

    // words
    if (move_w)
    begin
        addr_q <= addr_n_w;
        cnt_q  <= cnt_q - 17'd1;
        ref_q  <= ref_n_w[7:0];
    end
    if (m2p_w)
        slow_q <= slow_q + {8'd0, extra_w} - ((state_q == STATE_SLOW || late_w) ? 13'd1 : 13'd0);

    // device -> RAM
    if (dev_go_r)
    begin
        shift_q <= (ch_q == 3'd3) ? {cd_data_i, shift_q[31:8]} : {spu_data_i, shift_q[31:16]};
        half_q  <= (ch_q == 3'd4) ? ~half_q : 1'b0;
        byte_q  <= (ch_q == 3'd3) ? (byte_q + 2'd1) : 2'd0;
        tick_q  <= {3'd0, extra_w} + ((ch_q == 3'd3) ? (cd_byte_q - 8'd1) :
                                      (ch_q == 3'd4) ? ({3'd0, spu_half_q} - 8'd1) : 8'd0);
    end

    // SPU write buffer
    if (sb_push_w) sb_wp_q <= sb_wp_q + 4'd1;
    if (sb_pop_w)  sb_rp_q <= sb_rp_q + 4'd1;
    sb_cnt_q <= sb_cnt_q + {4'd0, sb_push_w} - {4'd0, sb_pop_w};
    sb_res_q <= sb_res_q + ((rd_go_w && ch_q == 3'd4) ? {2'd0, rd_n_w} : 5'd0) - {4'd0, sb_pop_w};
    if (spu_wr_w)
    begin
        half_q    <= ~half_q;
        tick_q    <= {3'd0, spu_gap_w - spu_gain_w};
        sb_late_q <= sb_late_q - spu_gain_w;
    end
    else if (run_w && m2p_w && ch_q == 3'd4 && sb_cnt_q == 5'd0 && tick_q == 8'd0 && cnt_q != 17'd0 && sb_late_q != 5'd31)
        sb_late_q <= sb_late_q + 5'd1;

    case (state_q)
    STATE_IDLE:
    if (start_w)
    begin
        addr_q    <= act_madr_w;
        rd_addr_q <= act_madr_w;
        cnt_q     <= first_w;
        bc_left_q <= cut_w ? (bs_w - {9'd0, win_w}) : 17'd0;
        slow_q    <= 13'd0;
        sb_late_q <= 5'd0;
        if (mode_w == MODE0_IMM && !chop_w) ref_q <= 8'd32;
        half_q    <= 1'b0;
        byte_q    <= 2'd0;
        // the SPU counts from the start, so a slow RAM read does not add to it
        tick_q    <= !m2p_w ? (START_IN + dev_first_w) : (ch_q == 3'd4) ? ({3'd0, spu_half_q} + 8'd3) : 8'd0;
        if (mode_w == MODE2_LIST)
        begin
            cnt_q         <= 17'd0;
            rd_left_q     <= 17'd0;
            rd_req_q      <= list_w;
            rd_req_addr_q <= {act_madr_w[22:2], 2'b00};
            rd_req_len_q  <= 3'd3;
            next_q        <= act_madr_w;
            slow_q        <= LIST_END;
            state_q       <= list_w ? STATE_DESC : STATE_SLOW;
        end
        else
        begin
            // first read right away
            rd_req_q      <= m2p_w;
            rd_req_addr_q <= {act_madr_w[22:2], 2'b00};
            rd_req_len_q  <= first_n_w - 3'd1;
            rd_addr_q     <= decr_w ? (act_madr_w - 24'd4) : (act_madr_w + {19'd0, first_n_w, 2'b00});
            rd_left_q     <= first_w - {14'd0, first_n_w};
            if (m2p_w && ch_q == 3'd4) sb_res_q <= {2'd0, first_n_w};
            state_q       <= STATE_RUN;
        end
    end
    STATE_DESC:
        if (rd_valid_i)
        begin
            // three data words follow right behind the header
            next_q    <= word_w[23:0];
            cnt_q     <= {9'd0, hdr_len_w};
            addr_q    <= addr_q + 24'd4;
            rd_addr_q <= addr_q + 24'd16;
            rd_left_q <= (hdr_len_w > 8'd3) ? ({9'd0, hdr_len_w} - 17'd3) : 17'd0;
            slow_q    <= word_w[23] ? (LIST_DATA - 13'd1) : LIST_DATA;
            state_q   <= (hdr_len_w != 8'd0) ? STATE_RUN : STATE_END;
        end
    STATE_RUN:
        if (last_w) state_q <= slow_w ? STATE_SLOW : STATE_IDLE;
    STATE_SLOW:
        if (slow_q <= 13'd1) state_q <= STATE_IDLE;
    STATE_END:
        state_q <= STATE_IDLE;
    default:
        state_q <= STATE_IDLE;
    endcase
end

assign request_o   = req_q;
assign active_o    = (state_q != STATE_IDLE);
assign gpu_wait_o  = ch_chcr_w[2*32+24];
assign ch_o        = (state_q == STATE_IDLE) ? last_ch_q : ch_q;
assign dir_m2p_o   = m2p_w;
assign working_o   = run_w;
assign words_o     = cnt_q;
assign sync_mode_o = mode_w;
assign dbg_dicr_o  = dicr_w;
assign dbg_chcr1_o = ch_chcr_w[1*32 +: 32];
assign dbg_done1_o = done_r && (ch_q == 3'd1);

endmodule
