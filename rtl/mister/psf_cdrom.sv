// PS1 CD-ROM for PSFPGA
// Author: Kuba-J
//
// Drive timings measured on my SCPH-5501, the rest from psx-spx.
// License: GPLv2

module psf_cdrom (
   input  logic               clk1x,
   input  logic               reset,

   input  logic        [31:0] cfg_addr_i,
   input  logic        [31:0] cfg_data_wr_i,
   input  logic               cfg_stb_i,
   input  logic               cfg_cyc_i,
   input  logic         [3:0] cfg_sel_i,
   input  logic               cfg_we_i,
   output logic        [31:0] cfg_data_rd_o,
   output logic               cfg_stall_o,
   output logic               cfg_ack_o,
   output logic               cfg_err_o,
   output logic               irq_o,
   input  logic               p2m_dma_en_i,
   input  logic        [31:0] p2m_dma_bs_i,
   output logic               p2m_dreq_o,
   output logic               p2m_valid_o,
   output logic        [31:0] p2m_data_o,
   input  logic               p2m_accept_i,

   // options
   input  logic               hasCD,
   input  logic               LIDopen,
   input  logic               fastCD,
   input  logic         [1:0] region,
   output logic         [1:0] region_out = '0,

   // SPU
   input  logic               spu_tick,
   output logic signed [15:0] cd_left  = '0,
   output logic signed [15:0] cd_right = '0,

   // HPS
   output logic               cd_hps_req = 1'b0,
   output logic        [31:0] cd_hps_lba,
   input  logic               cd_hps_ack,
   input  logic               cd_hps_write,
   input  logic        [15:0] cd_hps_data,
   input  logic        [31:0] trackinfo_data,
   input  logic         [8:0] trackinfo_addr,
   input  logic               trackinfo_write,
   output logic               resetFromCD = 1'b0
);

   // clk1x cycles
   localparam int SECTOR_1X   = 451584;
   localparam int SECTOR_2X   = 225792;
   localparam int SPEED_UP    = 22353408; // 660 ms
   localparam int SPEED_DOWN  = 19982592; // 590 ms
   localparam int SPIN_UP     = 74680000; // 2.2 s
   localparam int STOP_1X     = 12830000; // 379 ms
   localparam int STOP_2X     = 25000000;
   localparam int PAUSE_1X    = 2184000; // 64.5 ms
   localparam int PAUSE_2X    = 1981000; // 58.5 ms
   localparam int INIT_TIME   = 2910000; // 86 ms at 1x
   localparam int TOC_TIME    = 47960000; // 1.42 s
   localparam int SESSION     = 16934400;
   localparam int ID_TIME     = 33868;
   localparam int SEEK_LEAD   = 95000;
   localparam int SEEK_MAX    = 22880000;
   localparam int SWAP_TIME   = 13000000;

   localparam int ACK_NORMAL  = 31500; // cmd to INT3
   localparam int ACK_LOC     = 41000;
   localparam int ACK_INIT    = 75000;
   localparam int ACK_STOPPED = 23800;
   localparam int ACK_AFTER   = 8192;
   localparam int INT_GAP     = 10000; // ack to next INT

   // CPU bus
   logic [12:0] bus_addr;
   logic  [7:0] bus_din;
   logic        bus_rd, bus_wr;
   logic  [7:0] bus_dout = '0;

   // one register per clock, the request is held until all bytes are done
   logic  [3:0] io_todo = '0;
   logic        io_on   = 1'b0;
   logic        io_get  = 1'b0;
   logic  [1:0] io_lane, io_lane_q = '0;
   logic        io_end;

   assign io_lane     = io_todo[0] ? 2'd0 : io_todo[1] ? 2'd1 : io_todo[2] ? 2'd2 : 2'd3;
   assign io_end      = io_on && io_todo == '0 && !io_get;
   assign bus_addr    = {cfg_addr_i[12:2], io_lane};
   assign bus_din     = cfg_data_wr_i[{io_lane, 3'b000} +: 8];
   assign bus_rd      = (io_todo != '0) && !cfg_we_i;
   assign bus_wr      = (io_todo != '0) &&  cfg_we_i;
   assign cfg_stall_o = cfg_stb_i && !io_end;

   always_ff @(posedge clk1x) begin
      cfg_ack_o <= io_end && cfg_stb_i;
      io_get    <= bus_rd;
      io_lane_q <= io_lane;
      if (!io_on) begin
         io_on   <= cfg_stb_i;
         io_todo <= cfg_stb_i ? cfg_sel_i : 4'd0;
         if (cfg_stb_i) cfg_data_rd_o <= '0;
      end else begin
         io_todo[io_lane] <= 1'b0;
         if (io_end) io_on <= 1'b0;
      end
      if (io_get) cfg_data_rd_o[{io_lane_q, 3'b000} +: 8] <= bus_dout;
      if (reset) begin
         io_on <= 1'b0; io_todo <= '0; io_get <= 1'b0; cfg_ack_o <= 1'b0;
      end
   end
   assign cfg_err_o = 1'b0;

   logic  [1:0] index    = '0;
   logic  [4:0] int_ena  = '0;
   logic  [2:0] int_flag = '0;
   logic        cmd_wr, par_wr, req_wr, ack_wr;

   assign cmd_wr = bus_wr && bus_addr[1:0] == 2'd1 && index == 2'd0;
   assign par_wr = bus_wr && bus_addr[1:0] == 2'd2 && index == 2'd0;
   assign req_wr = bus_wr && bus_addr[1:0] == 2'd3 && index == 2'd0;
   assign ack_wr = bus_wr && bus_addr[1:0] == 2'd3 && index == 2'd1;

   always_ff @(posedge clk1x) irq_o <= |(int_flag & int_ena[2:0]) & ~reset;

   typedef enum logic [2:0] {STOPPED, HOLD, SEEK, READ, PLAY} drive_t;
   typedef enum logic [3:0] {R_STAT, R_ERR, R_PARAM, R_LOCL, R_LOCP, R_TN, R_TD, R_SCEX, R_VER, R_REGION, R_ID, R_REPORT} resp_t;
   typedef enum logic [2:0] {C_IDLE, C_PAR, C_EXEC, C_RESP, C_INT} cpu_t;

   typedef enum logic [1:0] {A_NONE, A_READ, A_PLAY} after_t;

   drive_t      drive    = HOLD;
   after_t      after    = A_NONE;
   logic [18:0] cur      = '0;
   logic [18:0] want     = '0;
   logic  [3:0] ri       = '0, r_last;
   logic        h_ready;
   logic  [7:0] h_byte;
   logic        cd_on    = 1'b0;
   logic        xa_run   = 1'b0;
   logic        motor    = 1'b0;
   logic        shell    = 1'b1;
   logic        first    = 1'b0;
   logic  [7:0] stat;
   logic  [7:0] mode     = 8'h20;
   logic        swap     = 1'b0;
   logic        lid_q    = 1'b0;
   logic        ready;

   assign ready = hasCD & ~LIDopen & ~swap;
   assign stat  = {drive == PLAY, drive == SEEK || (drive == READ && !first), drive == READ && first,
                   shell | LIDopen, 2'b00, motor, 1'b0};

   logic        f_valid  = 1'b0;
   logic [18:0] f_lba    = '0;
   logic  [7:0] f_track  = '0; // AA = leadout
   logic        f_audio  = 1'b0;
   logic [31:0] f_head, f_sub;
   logic [14:0] f_peak_l, f_peak_r;
   logic        f_mode2, f_xa;
   assign f_mode2 = (f_head[31:24] == 8'h02);
   assign f_xa    = f_mode2 & f_sub[22] & f_sub[18];

   // param / response fifo
   (* ramstyle = "MLAB, no_rw_check" *) logic [7:0] par_ram  [0:15];
   (* ramstyle = "MLAB, no_rw_check" *) logic [7:0] resp_ram [0:15];
   logic  [4:0] par_n     = '0;
   logic  [3:0] par_rd;
   logic        par_clear;
   logic  [4:0] resp_wr   = '0, resp_rd = '0;
   logic        resp_put;
   logic  [7:0] resp_byte;

   always_ff @(posedge clk1x) begin
      if (par_wr && !par_n[4]) par_ram[par_n[3:0]] <= bus_din;
      if (resp_put)            resp_ram[ri] <= resp_byte;

      if (reset || par_clear || (ack_wr && bus_din[6])) par_n <= '0;
      else if (par_wr && !par_n[4])                     par_n <= par_n + 5'd1;
   end

   // commands
   cpu_t        cpu       = C_IDLE;
   logic        cmd_pend  = 1'b0;
   logic  [7:0] cmd       = '0, run = '0;
   logic [16:0] cmd_lat   = '0;
   logic  [2:0] cmd_need;
   logic [13:0] gap       = '0;
   logic        gap_ok;
   logic  [1:0] par_i     = '0;
   logic  [7:0] p0 = '0, p1 = '0, p2 = '0;

   resp_t       rk        = R_STAT;
   logic  [2:0] r_int     = '0;
   logic  [7:0] r_stat    = '0, r_code = '0;
   logic  [3:0] r_bits    = '0;
   logic        r_cmd     = 1'b0;

   logic        ev_err = 1'b0, ev_done = 1'b0, ev_id = 1'b0, ev_end = 1'b0, ev_data = 1'b0, ev_rep = 1'b0;
   logic  [7:0] ev_code = '0, ev_stat = '0;
   logic  [3:0] ev_bits = '0;

   logic        job       = 1'b0;
   logic        job_id    = 1'b0;
   logic        job_spin  = 1'b0;
   logic [25:0] job_t     = '0;
   logic        hold_sync = 1'b0;

   logic        muted     = 1'b0;
   logic  [7:0] xa_file   = '0, xa_chan = '0;
   logic        loc_new   = 1'b0;
   logic [18:0] loc_lba   = '0;
   logic [12:0] loc_sec   = '0;
   logic  [7:0] loc_m     = '0, loc_s = '0, loc_f = '0;
   logic signed [4:0] rate = '0;

   typedef enum logic [3:0] {O_NONE, O_STAT, O_SEEKL, O_SEEKP, O_READ, O_PLAY, O_STOP, O_PAUSE, O_INIT, O_MOTOR, O_MODE, O_SESSION} order_t;
   order_t      order     = O_NONE, go = O_NONE;
   logic [18:0] target    = '0;
   logic  [7:0] play_trk  = '0;
   logic        play_set  = 1'b0;

   logic        d_done, d_err, d_end, d_data, d_rep;
   logic  [7:0] d_code, d_stat = '0;
   logic  [3:0] d_bits;
   logic [26:0] spin      = '0;

   // GetlocL / GetlocP
   logic        head_ok   = 1'b0;
   logic [31:0] head_q    = '0, sub_q = '0;
   logic  [7:0] q_track   = '0, q_index = '0;
   logic [23:0] q_rel     = '0, q_abs = '0;
   logic        rep_rel;
   logic [14:0] peak_l    = '0, peak_r = '0;

   logic  [6:0] toc_count = '0;
   logic  [7:0] last_bcd  = '0;
   logic [15:0] total_bcd = '0;
   logic [73:0] toc_qa;
   logic        disc_audio = 1'b0;
   logic [15:0] crypt_key  = '0;

   function automatic logic [7:0] bin(input logic [7:0] b);
      return 8'(b[7:4] * 4'd10) + 8'(b[3:0]);
   endfunction

   always_comb begin
      case (run)
         8'h02:                             cmd_need = 3'd3;
         8'h0D, 8'h1D:                      cmd_need = 3'd2;
         8'h0E, 8'h12, 8'h14, 8'h19:        cmd_need = 3'd1;
         8'h1F:                             cmd_need = 3'd6;
         default:                           cmd_need = 3'd0;
      endcase
   end

   assign par_rd    = ((cmd_need != 3'd0) ? par_n[3:0] - 4'(cmd_need) : 4'd0) + 4'(par_i);
   assign gap_ok    = (gap == '0);
   assign rep_rel   = q_abs[4];
   assign par_clear = (cpu == C_EXEC);

   always_comb begin
      r_last    = 4'd0;
      resp_byte = r_stat;
      case (rk)
         R_ERR:    begin r_last = 4'd1; resp_byte = ri[0] ? r_code : {r_stat[7:4], r_stat[3:0] | r_bits}; end
         R_PARAM:  begin
            r_last = 4'd4;
            case (ri[2:0])
               3'd1: resp_byte = mode;
               3'd2: resp_byte = 8'h00;
               3'd3: resp_byte = xa_file;
               3'd4: resp_byte = xa_chan;
               default: ;
            endcase
         end
         R_LOCL:   begin r_last = 4'd7; resp_byte = ri[2] ? sub_q[{ri[1:0], 3'b000} +: 8] : head_q[{ri[1:0], 3'b000} +: 8]; end
         R_LOCP:   begin
            r_last = 4'd7;
            case (ri[2:0])
               3'd0: resp_byte = q_track;
               3'd1: resp_byte = q_index;
               3'd2: resp_byte = q_rel[23:16];
               3'd3: resp_byte = q_rel[15:8];
               3'd4: resp_byte = q_rel[7:0];
               3'd5: resp_byte = q_abs[23:16];
               3'd6: resp_byte = q_abs[15:8];
               3'd7: resp_byte = q_abs[7:0];
            endcase
         end
         R_TN:     begin r_last = 4'd2; if (ri[1]) resp_byte = last_bcd; else if (ri[0]) resp_byte = 8'h01; end
         R_TD:     begin
            r_last = 4'd2;
            if      (ri[1]) resp_byte = (p0 == 8'h00) ? total_bcd[7:0]  : toc_qa[45:38];
            else if (ri[0]) resp_byte = (p0 == 8'h00) ? total_bcd[15:8] : toc_qa[53:46];
         end
         R_SCEX:   begin r_last = 4'd2; if (ri != 4'd0) resp_byte = 8'h00; end
         R_VER:    begin
            r_last = 4'd3;
            case (ri[1:0])
               2'd0: resp_byte = 8'h95;
               2'd1: resp_byte = 8'h05;
               2'd2: resp_byte = 8'h16;
               2'd3: resp_byte = 8'hC1;
            endcase
         end
         R_REGION: begin
            r_last = (region == 2'd0) ? 4'd6 : (region == 2'd1) ? 4'd8 : 4'd9;
            case (ri)
               4'd0: resp_byte = "f";
               4'd1: resp_byte = "o";
               4'd2: resp_byte = "r";
               4'd3: resp_byte = " ";
               4'd4: resp_byte = (region == 2'd0) ? "U" : (region == 2'd1) ? "J" : "E";
               4'd5: resp_byte = (region == 2'd0) ? "/" : (region == 2'd1) ? "a" : "u";
               4'd6: resp_byte = (region == 2'd0) ? "C" : (region == 2'd1) ? "p" : "r";
               4'd7: resp_byte = (region == 2'd1) ? "a" : "o";
               4'd8: resp_byte = (region == 2'd1) ? "n" : "p";
               default: resp_byte = "e";
            endcase
         end
         R_ID:     begin
            r_last = 4'd7;
            if (!hasCD || disc_audio) begin
               case (ri[2:0])
                  3'd0:    resp_byte = hasCD ? 8'h0A : 8'h08;
                  3'd1:    resp_byte = hasCD ? 8'h90 : 8'h40;
                  default: resp_byte = 8'h00;
               endcase
            end else begin
               case (ri[2:0])
                  3'd0:    resp_byte = 8'h02;
                  3'd2:    resp_byte = 8'h20;
                  3'd4:    resp_byte = "S";
                  3'd5:    resp_byte = "C";
                  3'd6:    resp_byte = "E";
                  3'd7:    resp_byte = (region == 2'd0) ? "A" : (region == 2'd1) ? "I" : "E";
                  default: resp_byte = 8'h00;
               endcase
            end
         end
         R_REPORT: begin
            r_last = 4'd7;
            case (ri[2:0])
               3'd0: resp_byte = r_stat;
               3'd1: resp_byte = q_track;
               3'd2: resp_byte = q_index;
               3'd3: resp_byte = rep_rel ? q_rel[23:16]                  : q_abs[23:16];
               3'd4: resp_byte = rep_rel ? {1'b1, q_rel[14:8]}           : q_abs[15:8];
               3'd5: resp_byte = rep_rel ? q_rel[7:0]                    : q_abs[7:0];
               3'd6: resp_byte = q_abs[8] ? peak_r[7:0]                  : peak_l[7:0];
               3'd7: resp_byte = q_abs[8] ? {1'b1, peak_r[14:8]}         : {1'b0, peak_l[14:8]};
            endcase
         end
         default: ;
      endcase
   end
   assign resp_put = (cpu == C_RESP);

   always_ff @(posedge clk1x) begin
      go        <= O_NONE;
      hold_sync <= 1'b0;

      if (bus_wr && bus_addr[1:0] == 2'd0) index <= bus_din[1:0];
      if (bus_wr && bus_addr[1:0] == 2'd2 && index == 2'd1) int_ena <= bus_din[4:0];
      if (ack_wr) int_flag <= int_flag & ~bus_din[2:0];

      if (bus_rd) begin
         case (bus_addr[1:0])
            2'd0: bus_dout <= {cmd_pend, h_ready, resp_rd != resp_wr, ~par_n[4], par_n == '0, 1'b0, index};
            2'd1: begin
               bus_dout <= (resp_rd != resp_wr) ? resp_ram[resp_rd[3:0]] : 8'h00;
               if (resp_rd != resp_wr) resp_rd <= resp_rd + 5'd1;
            end
            2'd2: bus_dout <= h_byte;
            2'd3: bus_dout <= index[0] ? {5'b11100, int_flag} : {3'b111, int_ena};
         endcase
      end

      loc_sec <= 13'(loc_m * 6'd60) + 13'(loc_s);
      loc_lba <= 19'(loc_sec * 7'd75) + 19'(loc_f);

      if (int_flag != '0) gap <= 14'(INT_GAP);
      else if (!gap_ok)   gap <= gap - 14'd1;

      if (cmd_pend && cpu == C_IDLE) begin
         if (int_flag != '0) begin
            if (cmd_lat < 17'(ACK_AFTER)) cmd_lat <= 17'(ACK_AFTER);
         end else if (cmd_lat != '0) cmd_lat <= cmd_lat - 17'd1;
      end

      if (job && (!job_spin || spin == '0)) begin
         if (job_t != '0) job_t <= job_t - 26'd1;
         else begin
            job <= 1'b0;
            if (job_id) ev_id <= 1'b1; else ev_done <= 1'b1;
            hold_sync <= (run == 8'h09);
         end
      end

      if (d_done) ev_done <= 1'b1;
      if (d_data) ev_data <= 1'b1;
      if (d_rep)  ev_rep  <= 1'b1;
      if (d_end)  begin ev_end <= 1'b1; ev_stat <= stat | d_stat; ev_data <= 1'b0; end
      if (d_err)  begin ev_err <= 1'b1; ev_code <= d_code; ev_bits <= d_bits; ev_data <= 1'b0; end
      if (drive != PLAY) ev_rep <= 1'b0;

      case (cpu)
         C_IDLE: begin
            ri     <= '0;
            par_i  <= '0;
            r_stat <= stat;
            r_bits <= 4'h1;
            r_cmd  <= 1'b0;
            order  <= O_NONE;
            if (int_flag == '0 && !ack_wr) begin
               if (cmd_pend && cmd_lat == '0) begin cpu <= C_PAR; run <= cmd; end
               else if (gap_ok && (ev_err || ev_done || ev_id || ev_end || ev_data || ev_rep)) begin
                  cpu <= C_RESP;
                  if (ev_err) begin
                     ev_err <= 1'b0;  rk <= R_ERR;    r_int <= 3'd5; r_code <= ev_code; r_bits <= ev_bits;
                  end else if (ev_done) begin
                     ev_done <= 1'b0; rk <= R_STAT;   r_int <= 3'd2;
                  end else if (ev_id) begin
                     ev_id <= 1'b0;   rk <= R_ID;     r_int <= (hasCD && !disc_audio) ? 3'd2 : 3'd5;
                  end else if (ev_end) begin
                     ev_end <= 1'b0;  rk <= R_STAT;   r_int <= 3'd4; r_stat <= ev_stat;
                  end else if (ev_data) begin
                     ev_data <= d_data; rk <= R_STAT; r_int <= 3'd1;
                  end else begin
                     ev_rep <= 1'b0;  rk <= R_REPORT; r_int <= 3'd1;
                  end
               end
            end
         end

         C_PAR: begin
            r_cmd <= 1'b1;
            par_i <= par_i + 2'd1;
            case (par_i)
               2'd0:    p0 <= (par_n != '0) ? par_ram[par_rd] : 8'h00;
               2'd1:    p1 <= par_ram[par_rd];
               2'd2:    p2 <= par_ram[par_rd];
               default: ;
            endcase
            if (par_i == 2'd3) cpu <= C_EXEC;
         end

         C_EXEC: begin
            cpu      <= C_RESP;
            cmd_pend <= 1'b0;
            rk       <= R_STAT;
            r_int    <= 3'd3;
            r_code   <= 8'h80;

            if (par_n < 5'(cmd_need)) begin
               rk <= R_ERR; r_int <= 3'd5; r_code <= 8'h20;
            end else begin
               case (run)
                  8'h01: order <= O_STAT;

                  8'h02: begin // Setloc
                     loc_m <= bin(p0); loc_s <= bin(p1); loc_f <= bin(p2);
                     loc_new <= 1'b1;
                  end

                  8'h03: if (!ready) begin rk <= R_ERR; r_int <= 3'd5; end
                  else begin // Play
                     rate     <= '0;
                     play_set <= 1'b0;
                     if (p0 != 8'h00 && p0 <= last_bcd) begin
                        target <= toc_qa[18:0] + toc_qa[73:55]; play_trk <= p0;
                        play_set <= 1'b1; order <= O_PLAY; loc_new <= 1'b0;
                     end else if (loc_new && loc_lba != want) begin
                        target <= loc_lba; play_trk <= 8'h00;
                        play_set <= 1'b1; order <= O_PLAY; loc_new <= 1'b0;
                     end else begin
                        loc_new <= 1'b0;
                        if (!(drive == PLAY || (drive == SEEK && after == A_PLAY))) begin
                           target <= cur; play_trk <= 8'h00;
                           play_set <= 1'b1; order <= O_PLAY;
                        end
                     end
                  end

                  8'h04: if (drive != PLAY) begin rk <= R_ERR; r_int <= 3'd5; end
                         else rate <= (rate < 0) ? 5'sd4 : (rate < 5'sd12) ? rate + 5'sd4 : rate;

                  8'h05: if (drive != PLAY) begin rk <= R_ERR; r_int <= 3'd5; end
                         else rate <= (rate > 0) ? -5'sd4 : (rate > -5'sd12) ? rate - 5'sd4 : rate;

                  8'h06, 8'h1B: // ReadN, ReadS
                     if (!ready)                       begin rk <= R_ERR; r_int <= 3'd5; end
                     else if (disc_audio && !mode[0])  begin rk <= R_ERR; r_int <= 3'd5; r_code <= 8'h40; end
                     else begin
                        loc_new <= 1'b0;
                        if (loc_new && loc_lba != want)                                 begin target <= loc_lba; order <= O_READ; end
                        else if (!(drive == READ || (drive == SEEK && after == A_READ))) begin target <= loc_new ? loc_lba : cur; order <= O_READ; end
                     end

                  8'h07: if (motor) begin rk <= R_ERR; r_int <= 3'd5; r_code <= 8'h20; end
                         else order <= O_MOTOR;
                  8'h08: order <= O_STOP;

                  8'h09: // Pause, error while seeking
                     if (drive == SEEK || (drive == READ && !first)) begin rk <= R_ERR; r_int <= 3'd5; end
                     else order <= O_PAUSE;

                  8'h0A: begin order <= O_INIT; loc_new <= 1'b0; end
                  8'h0B: muted <= 1'b1;
                  8'h0C: muted <= 1'b0;
                  8'h0D: begin xa_file <= p0; xa_chan <= p1; end
                  8'h0E: order <= O_MODE;
                  8'h0F: rk <= R_PARAM;
                  8'h10: if (head_ok) rk <= R_LOCL; else begin rk <= R_ERR; r_int <= 3'd5; end
                  8'h11: if (ready)   rk <= R_LOCP; else begin rk <= R_ERR; r_int <= 3'd5; end

                  8'h12: if (!ready || drive == READ || drive == PLAY) begin rk <= R_ERR; r_int <= 3'd5; end
                         else if (p0 == 8'h00) begin rk <= R_ERR; r_int <= 3'd5; r_code <= 8'h10; r_bits <= 4'h3; end
                         else order <= O_SESSION;

                  8'h13: if (ready) rk <= R_TN; else begin rk <= R_ERR; r_int <= 3'd5; end
                  8'h14: if (!ready)             begin rk <= R_ERR; r_int <= 3'd5; end
                         else if (p0 > last_bcd) begin rk <= R_ERR; r_int <= 3'd5; r_code <= 8'h10; end
                         else rk <= R_TD;

                  8'h15, 8'h16: if (!ready) begin rk <= R_ERR; r_int <= 3'd5; end
                         else begin
                            target  <= loc_lba;
                            loc_new <= 1'b0;
                            order   <= run[0] ? O_SEEKL : O_SEEKP;
                         end

                  8'h19: case (p0)
                            8'h04:   ;
                            8'h05:   rk <= R_SCEX;
                            8'h20:   rk <= R_VER;
                            8'h22:   rk <= R_REGION;
                            default: begin rk <= R_ERR; r_int <= 3'd5; r_code <= 8'h40; end
                         endcase

                  8'h1A: if (LIDopen || swap) begin rk <= R_ERR; r_int <= 3'd5; end

                  8'h1E: if (!ready) begin rk <= R_ERR; r_int <= 3'd5; end

                  default: begin rk <= R_ERR; r_int <= 3'd5; r_code <= 8'h40; end
               endcase
            end
         end

         C_RESP: begin
            if (ri == '0) begin resp_rd <= '0; end
            ri      <= ri + 4'd1;
            resp_wr <= 5'(ri) + 5'd1;
            if (ri == r_last) cpu <= C_INT;
         end

         C_INT: begin
            int_flag <= r_int;
            cpu      <= C_IDLE;
            if (r_cmd && r_int == 3'd3) begin
               go <= order;
               if (order == O_STAT && ready) shell <= 1'b0;
               if (order == O_MODE) mode <= p0;
               if (order == O_SEEKL || order == O_SEEKP || order == O_READ || order == O_PLAY || order == O_STOP || order == O_INIT)
                  {ev_data, ev_done, ev_end} <= '0;
               case (run)
                  8'h07: begin job <= 1'b1; job_id <= 1'b0; job_spin <= 1'b1; job_t <= 26'd1000; end
                  8'h08: begin job <= 1'b1; job_id <= 1'b0; job_spin <= 1'b0; job_t <= !motor ? 26'd1000 : mode[7] ? 26'(STOP_2X) : 26'(STOP_1X); end
                  8'h09: begin job <= 1'b1; job_id <= 1'b0; job_spin <= 1'b0; job_t <= (drive != READ && drive != PLAY) ? 26'd1000 : mode[7] ? 26'(PAUSE_2X) : 26'(PAUSE_1X); end
                  8'h0A: begin job <= 1'b1; job_id <= 1'b0; job_spin <= 1'b1; job_t <= 26'(INIT_TIME); mode <= 8'h20; muted <= 1'b0; end
                  8'h12: begin job <= (p0 == 8'h01); job_id <= 1'b0; job_spin <= 1'b0; job_t <= 26'(SESSION); end
                  8'h1A: begin job <= 1'b1; job_id <= 1'b1; job_spin <= hasCD; job_t <= 26'(ID_TIME); end
                  8'h1E: begin job <= 1'b1; job_id <= 1'b0; job_spin <= 1'b1; job_t <= 26'(TOC_TIME); end
                  default: ;
               endcase
            end
         end

         default: cpu <= C_IDLE;
      endcase

      if (cmd_wr && !(cmd_pend && cmd == 8'h02 && bus_din == 8'h0E)) begin
         cmd      <= bus_din;
         cmd_pend <= 1'b1;
         job      <= 1'b0;
         if      (bus_din == 8'h0A)                     cmd_lat <= 17'(ACK_INIT);
         else if (!motor)                               cmd_lat <= 17'(ACK_STOPPED);
         else if (bus_din == 8'h10 || bus_din == 8'h11) cmd_lat <= 17'(ACK_LOC);
         else                                           cmd_lat <= 17'(ACK_NORMAL);
      end

      if (LIDopen || swap) shell <= 1'b1;

      if (reset) begin
         cpu <= C_IDLE; cmd_pend <= 1'b0; job <= 1'b0; index <= '0; int_ena <= '0; int_flag <= '0;
         {ev_err, ev_done, ev_id, ev_end, ev_data, ev_rep} <= '0;
         resp_rd <= '0; resp_wr <= '0; gap <= '0; mode <= 8'h20; muted <= 1'b0; shell <= 1'b1;
         loc_new <= 1'b0; loc_m <= '0; loc_s <= '0; loc_f <= '0; xa_file <= '0; xa_chan <= '0; rate <= '0;
      end
   end

   // drive
   logic        logical   = 1'b0;
   logic [18:0] head      = '0;
   logic [18:0] tick      = '0;
   logic [18:0] tick_end;
   logic [24:0] move      = '0;
   logic  [2:0] calc      = '0;
   logic        add_old   = 1'b0;
   logic [18:0] span      = '0, from = '0;
   logic        fwd       = 1'b0;
   logic  [4:0] spt       = '0;
   logic [10:0] far_t;
   logic [23:0] near_t;
   logic [25:0] new_t     = '0;
   logic        speed     = 1'b0; // 1 = 2x
   logic  [2:0] wp = '0, rp = '0;
   logic        slot_ok   = 1'b0;
   logic  [7:0] slot_raw  = '0;
   logic        full, busy_wait;
   logic        int1_out;
   logic        cdda_start, xa_start, xa_reset;
   logic        q_req;
   logic [18:0] q_lba     = '0;
   logic        host_load;
   logic        copy_busy;
   logic        set_first_trk;
   logic  [7:0] play_cur  = '0;

   assign int1_out = (cpu == C_INT) && (r_int == 3'd1) && (rk == R_STAT);

   // sectors per rotation
   always_ff @(posedge clk1x) begin
      if      (from < 19'd15400)  spt <= 5'd9;
      else if (from < 19'd33500)  spt <= 5'd10;
      else if (from < 19'd53300)  spt <= 5'd11;
      else if (from < 19'd74800)  spt <= 5'd12;
      else if (from < 19'd98100)  spt <= 5'd13;
      else if (from < 19'd123000) spt <= 5'd14;
      else if (from < 19'd150000) spt <= 5'd15;
      else if (from < 19'd178000) spt <= 5'd16;
      else if (from < 19'd208500) spt <= 5'd17;
      else if (from < 19'd240000) spt <= 5'd18;
      else if (from < 19'd274000) spt <= 5'd19;
      else if (from < 19'd309600) spt <= 5'd20;
      else                        spt <= 5'd21;
   end

   // measured seek times, 1 = 16384 clocks
   always_comb begin
      if (!speed) begin
         if      (span < 19'd48)     far_t = 11'd655; // 16: 319 ms, 40: 312 ms
         else if (span < 19'd80)     far_t = 11'd411; // 64: 199 ms
         else if (span < 19'd280)    far_t = 11'd710; // 100: 354 ms, 256: 333 ms
         else if (span < 19'd400)    far_t = 11'd238; // 300: 115 ms
         else if (span < 19'd1300)   far_t = 11'd452; // 456: 225 ms, 1000: 237 ms, 1024: 189 ms
         else if (span < 19'd3000)   far_t = 11'd564; // 1500: 275 ms, 2078: 271 ms
         else if (span < 19'd6500)   far_t = 11'd1060; // 4328: 513 ms
         else if (span < 19'd11500)  far_t = 11'd942; // 8828: 456 ms
         else if (span < 19'd18000)  far_t = 11'd1162; // 14823: 562 ms
         else if (span < 19'd25000)  far_t = 11'd604; // 22328: 292 ms
         else if (span < 19'd37000)  far_t = 11'd1029; // 29646: 498 ms
         else                        far_t = 11'd610 + 11'(span[18:8]) + 11'(span[18:9]); // 434 ms at 44828, 846 ms at 193328
      end else begin
         if      (span < 19'd32)     far_t = 11'd328; // 16: 158 ms
         else if (span < 19'd48)     far_t = 11'd162; // 40: 78 ms
         else if (span < 19'd400)    far_t = 11'd198; // 64: 99 ms, 100: 86 ms, 256: 100 ms, 300: 93 ms
         else if (span < 19'd1300)   far_t = 11'd268; // 456: 128 ms, 1000: 122 ms, 1024: 148 ms
         else if (span < 19'd3000)   far_t = 11'd422; // 1500: 204 ms, 2078: 204 ms
         else if (span < 19'd6500)   far_t = 11'd541; // 4328: 262 ms
         else if (span < 19'd18000)  far_t = 11'd688; // 8828: 335 ms, 14823: 332 ms
         else if (span < 19'd25000)  far_t = 11'd533; // 22328: 258 ms
         else if (span < 19'd37000)  far_t = 11'd868; // 29646: 445 ms outward, 395 ms inward
         else                        far_t = 11'd502 + 11'(span[18:8]) + 11'(span[18:10]); // 349 ms at 44828, 711 ms at 193328
      end
   end

   // short seek, wait for the sector to come around
   logic [18:0] h_from = '0;
   logic  [5:0] turn   = '0;
   always_ff @(posedge clk1x) begin
      if (want > h_from)       turn <= 6'(want - h_from);
      else if (want == h_from) turn <= 6'd1;
      else                     turn <= (6'(h_from - want) >= 6'(spt)) ? 6'd1 : 6'(spt) - 6'(h_from - want);
   end
   assign near_t = 24'(turn * 18'(SECTOR_2X)) - 24'(SEEK_LEAD);

   assign tick_end  = speed ? 19'(SECTOR_2X - 1) : 19'(SECTOR_1X - 1);
   assign full      = (3'(wp - rp) >= 3'd4);
   assign busy_wait = full && int_flag != '0 && !xa_run; // CPU too slow, wait

   logic        sector_end, seek_end, seek_good;
   assign sector_end = (drive == READ || drive == PLAY) && spin == '0 && tick >= tick_end && f_valid && f_lba == want
                       && !copy_busy && !busy_wait && go == O_NONE;
   assign seek_end   = (drive == SEEK) && calc == '0 && move == '0 && spin == '0 && f_valid && f_lba == want && go == O_NONE;
   assign seek_good  = (f_track != 8'hAA) && !(logical && f_audio && !mode[0]);

   always_ff @(posedge clk1x) begin
      d_done     <= 1'b0;
      d_err      <= 1'b0;
      d_end      <= 1'b0;
      d_data     <= 1'b0;
      q_req      <= 1'b0;
      cdda_start <= 1'b0;
      xa_start   <= 1'b0;
      xa_reset   <= 1'b0;

      if (drive != SEEK) from <= cur;
      if (spin != '0) spin <= spin - 27'd1;
      if (move != '0) move <= move - 25'd1;

      if (calc != '0) calc <= calc - 3'd1;
      case (calc)
         3'd5: begin
            fwd  <= (want >= from);
            span <= (want >= from) ? want - from : from - want;
         end
         3'd3: begin
            if (fastCD)                  new_t <= 26'(SECTOR_2X);
            else if (span <= 19'(spt))   new_t <= speed ? 26'(near_t) : {1'b0, near_t, 1'b0} + 26'(SEEK_LEAD);
            else                         new_t <= 26'({far_t, 14'd0});
         end
         3'd1: begin
            if (add_old && 27'(new_t) + 27'(move) > 27'(SEEK_MAX)) move <= 25'(SEEK_MAX);
            else                                                   move <= 25'(new_t) + (add_old ? move : 25'd0);
         end
         default: ;
      endcase

      case (drive)
         HOLD: if (motor && spin == '0) begin
            if (tick >= tick_end) begin
               tick <= '0;
               if (head >= cur) head <= (cur < 19'(spt)) ? cur : cur - 19'(spt) + 19'd1;
               else             head <= head + 19'd1;
               q_req <= 1'b1;
            end else tick <= tick + 19'd1;
            q_lba <= head;
            if (hold_sync) begin head <= cur; tick <= '0; q_req <= 1'b1; end
         end

         SEEK: if (seek_end) begin
            tick <= '0;
            if (seek_good) begin
               cur   <= want;
               head  <= want;
               q_lba <= want;
               q_req <= 1'b1;
               if (logical && !f_audio) begin head_q <= f_head; sub_q <= f_sub; head_ok <= 1'b1; end
               case (after)
                  A_READ:  begin drive <= READ; first <= 1'b0; end
                  A_PLAY:  drive <= PLAY;
                  default: begin drive <= HOLD; d_done <= 1'b1; end
               endcase
            end else begin
               drive <= HOLD;
               d_err <= 1'b1; d_code <= 8'h04; d_bits <= 4'h4;
            end
         end

         READ, PLAY: begin
            if (spin == '0 && tick < tick_end) tick <= tick + 19'd1;
            if (sector_end) begin
               tick <= '0;
               if (f_track == 8'hAA || (drive == PLAY && f_audio && mode[1] && play_cur != 8'h00 && f_track != play_cur)) begin
                  drive  <= HOLD;
                  d_end  <= 1'b1;
                  d_stat <= (drive == PLAY) ? 8'h80 : 8'h20;
               end else begin
                  cur   <= want;
                  head  <= want;
                  q_lba <= want + 19'd2;
                  q_req <= 1'b1;
                  want  <= (drive == PLAY) ? 19'($signed({1'b0, want}) + ((rate == '0) ? 20'sd1 : 20'(rate))) : want + 19'd1;
                  if (f_audio) begin
                     if (play_cur == 8'h00) play_cur <= f_track;
                     peak_l <= f_peak_l;
                     peak_r <= f_peak_r;
                     if (drive == PLAY || mode[0]) cdda_start <= 1'b1;
                     wp <= wp + 3'd1;
                     if (rp == wp) rp <= rp + 3'd1;
                  end else if (drive == READ) begin
                     first   <= 1'b1;
                     head_q  <= f_head;
                     sub_q   <= f_sub;
                     head_ok <= 1'b1;
                     if (mode[6] && f_xa) xa_start <= 1'b1;
                     else if (mode[5] || f_mode2) begin
                        wp               <= wp + 3'd1;
                        slot_raw[wp + 3'd1] <= mode[5];
                        slot_ok          <= 1'b1;
                        d_data           <= 1'b1;
                        if (3'(wp + 3'd1) == 3'(rp - 3'd1)) rp <= rp + 3'd1;
                     end
                  end
               end
            end
         end
         default: ;
      endcase

      if (int1_out && rp != wp)  rp <= rp + 3'd1;
      if (host_load && rp != wp) d_data <= 1'b1;

      if (go == O_SEEKL || go == O_SEEKP || go == O_READ || go == O_PLAY) begin
         drive   <= SEEK;
         after   <= (go == O_READ) ? A_READ : (go == O_PLAY) ? A_PLAY : A_NONE;
         logical <= (go == O_SEEKL);
         from    <= (drive == SEEK) ? want : cur;
         h_from  <= (drive == SEEK) ? want : head;
         add_old <= (drive == SEEK);
         want    <= target;
         calc    <= 3'd6;
         first   <= 1'b0;
         head_ok <= 1'b0;
         slot_ok <= 1'b0;
         rp      <= wp;
         xa_reset <= 1'b1;
         motor   <= 1'b1;
         if (!motor) spin <= 27'(SPIN_UP);
         if (go == O_PLAY) play_cur <= play_trk;
      end
      case (go)
         O_STOP: begin
            drive <= STOPPED; motor <= 1'b0; spin <= '0; head_ok <= 1'b0; cur <= '0; head <= '0; xa_reset <= 1'b1;
         end
         O_PAUSE: begin
            xa_reset <= 1'b1;
            tick     <= '0;
            if (drive == READ || drive == PLAY) begin
               drive <= HOLD;
               if (drive == READ) head <= (cur < 19'(spt)) ? 19'd0 : cur - 19'(spt) + 19'd1;
            end
         end
         O_INIT: begin
            xa_reset <= 1'b1;
            tick     <= '0;
            drive    <= hasCD ? HOLD : STOPPED;
            slot_ok  <= 1'b0;
            rp       <= wp;
            cur      <= 19'd147;
            head     <= 19'd147;
            speed    <= 1'b0;
            motor    <= hasCD;
            if (hasCD) begin
               if (!motor)     spin <= 27'(SPIN_UP);
               else if (speed && spin < 27'(SPEED_DOWN)) spin <= 27'(SPEED_DOWN);
            end
         end
         O_MOTOR: begin
            motor <= hasCD;
            drive <= hasCD ? HOLD : STOPPED;
            if (hasCD) spin <= 27'(SPIN_UP);
         end
         O_MODE: if (p0[7] != speed) begin
            speed <= p0[7];
            if (motor && !(spin > 27'(SPEED_UP)))
               spin <= (spin == '0) ? (p0[7] ? 27'(SPEED_UP) : 27'(SPEED_DOWN)) : (27'(SPEED_UP) > spin) ? 27'(SPEED_UP) - spin : 27'd1;
         end
         O_SESSION: if (p0 != 8'h01) begin d_err <= 1'b1; d_code <= 8'h40; d_bits <= 4'h6; end
         default: ;
      endcase

      if (!hasCD && motor) begin drive <= STOPPED; motor <= 1'b0; end

      // lid / disc swap
      lid_q <= LIDopen | swap;
      if ((LIDopen || swap) && !lid_q) begin
         drive <= STOPPED; motor <= 1'b0; spin <= '0; head_ok <= 1'b0; slot_ok <= 1'b0; cur <= '0; head <= '0;
         xa_reset <= 1'b1;
         d_err <= 1'b1; d_code <= 8'h08; d_bits <= 4'h1;
      end else if (!(LIDopen || swap) && lid_q && hasCD) begin
         drive <= HOLD; motor <= 1'b1; spin <= 27'(SPIN_UP);
      end

      if (reset) begin
         drive <= HOLD; motor <= hasCD; spin <= '0; move <= '0; calc <= '0; tick <= '0; speed <= 1'b0;
         cur <= 19'd147; head <= 19'd147; want <= 19'd147; first <= 1'b0; head_ok <= 1'b0; slot_ok <= 1'b0;
         wp <= '0; rp <= '0; after <= A_NONE; lid_q <= LIDopen; xa_reset <= 1'b1;
         {d_done, d_err, d_end, d_data} <= '0;
      end
   end

   // TOC
   logic [73:0] toc_ram [0:127];
   logic [73:0] toc_din = '0, toc_qb;
   logic        toc_we  = 1'b0;
   logic  [6:0] toc_aa  = '0, toc_ab = '0;
   logic [23:0] swap_t  = '0;

   always_ff @(posedge clk1x) begin
      if (toc_we) toc_ram[toc_aa] <= toc_din;
      toc_qa <= toc_ram[toc_aa];
   end
   always_ff @(posedge clk1x) toc_qb <= toc_ram[toc_ab];

   always_ff @(posedge clk1x) begin
      toc_we <= 1'b0;
      toc_aa <= (trackinfo_write || toc_we) ? trackinfo_addr[8:2] : 7'(bin(p0));
      if (swap_t != '0) swap_t <= swap_t - 24'd1; else swap <= 1'b0;
      if (trackinfo_write) begin
         swap   <= 1'b1;
         swap_t <= 24'(SWAP_TIME);
         case (trackinfo_addr)
            9'd0: begin toc_count <= trackinfo_data[6:0]; last_bcd <= trackinfo_data[15:8]; end
            9'd2: total_bcd <= trackinfo_data[15:0];
            9'd3: begin
               crypt_key   <= trackinfo_data[15:0];
               region_out  <= trackinfo_data[17:16];
               resetFromCD <= trackinfo_data[18] & ~LIDopen;
            end
            9'd6: disc_audio <= trackinfo_data[16];
            default: ;
         endcase
         case (trackinfo_addr[1:0])
            2'd0: toc_din[18:0]  <= trackinfo_data[18:0]; // start
            2'd1: toc_din[37:19] <= trackinfo_data[18:0]; // end
            2'd2: toc_din[54:38] <= trackinfo_data[16:0]; // audio, mm, ss
            2'd3: begin
               toc_din[73:55] <= trackinfo_data[31] ? trackinfo_data[18:0] : 19'd150; // pregap
               toc_we         <= 1'b1;
            end
         endcase
      end
      if (reset && !trackinfo_write) begin swap <= 1'b0; swap_t <= '0; end
   end

   // track lookup and subQ
   typedef enum logic [2:0] {T_IDLE, T_READ, T_CHECK, T_POS, T_DIGIT, T_CRYPT, T_STORE} toc_t;
   toc_t        ts        = T_IDLE;
   logic        t_fetch   = 1'b0;
   logic        t_found   = 1'b0;
   logic        fs_req    = 1'b0, fs_wait = 1'b0;
   logic        q_wait    = 1'b0;
   logic [18:0] t_lba     = '0;
   logic  [7:0] t_bcd     = '0;
   logic [18:0] t_start, t_end, t_pre, t_base;
   logic [18:0] t_val     = '0;
   logic        t_abs     = 1'b0;
   logic  [2:0] t_dig     = '0;
   logic [15:0] t_unit;
   logic  [3:0] t_n       = '0;
   logic [23:0] t_out     = '0, t_rel = '0;
   logic  [7:0] t_idx     = '0;
   logic  [3:0] t_ci      = '0;
   logic        t_bad     = 1'b0;
   logic [14:0] crypt_lba;
   logic  [3:0] rep_last  = '1;

   assign t_start = toc_qb[18:0];
   assign t_end   = toc_qb[37:19];
   assign t_pre   = toc_qb[73:55];
   assign t_base  = (t_bcd == 8'hAA) ? t_end + 19'd1 : t_start + t_pre;

   always_comb begin
      case (t_dig)
         3'd0:    t_unit = 16'd45000;
         3'd1:    t_unit = 16'd4500;
         3'd2:    t_unit = 16'd750;
         3'd3:    t_unit = 16'd75;
         3'd4:    t_unit = 16'd10;
         default: t_unit = 16'd1;
      endcase
      // LibCrypt
      case (t_ci)
         4'd15: crypt_lba = 15'd14105;
         4'd14: crypt_lba = 15'd14231;
         4'd13: crypt_lba = 15'd14485;
         4'd12: crypt_lba = 15'd14579;
         4'd11: crypt_lba = 15'd14649;
         4'd10: crypt_lba = 15'd14899;
         4'd9:  crypt_lba = 15'd15056;
         4'd8:  crypt_lba = 15'd15130;
         4'd7:  crypt_lba = 15'd15242;
         4'd6:  crypt_lba = 15'd15312;
         4'd5:  crypt_lba = 15'd15378;
         4'd4:  crypt_lba = 15'd15628;
         4'd3:  crypt_lba = 15'd15919;
         4'd2:  crypt_lba = 15'd16031;
         4'd1:  crypt_lba = 15'd16101;
         4'd0:  crypt_lba = 15'd16167;
      endcase
   end

   always_ff @(posedge clk1x) begin
      t_found <= 1'b0;
      d_rep   <= 1'b0;
      if (fs_req) fs_wait <= 1'b1;
      if (q_req)  q_wait  <= 1'b1;
      if (drive != PLAY) rep_last <= '1;

      case (ts)
         T_IDLE: begin
            toc_ab  <= 7'd1;
            t_bcd   <= 8'h01;
            t_dig   <= '0;
            t_n     <= '0;
            t_abs   <= 1'b0;
            t_ci    <= '0;
            t_bad   <= 1'b0;
            t_fetch <= fs_wait;
            t_lba   <= fs_wait ? f_lba : q_lba;
            if (fs_wait || q_wait) ts <= T_READ;
            if (fs_wait) fs_wait <= 1'b0;
            else if (!q_req) q_wait <= 1'b0;
         end
         T_READ: ts <= T_CHECK;
         T_CHECK: begin
            if ((t_lba >= t_start && t_lba <= t_end) || toc_ab >= toc_count) begin
               if (!(t_lba >= t_start && t_lba <= t_end)) t_bcd <= 8'hAA;
               ts      <= t_fetch ? T_IDLE : T_POS;
               t_found <= t_fetch;
            end else begin
               toc_ab <= toc_ab + 7'd1;
               t_bcd  <= (t_bcd[3:0] == 4'd9) ? {t_bcd[7:4] + 4'd1, 4'd0} : t_bcd + 8'd1;
               ts     <= T_READ;
            end
         end
         T_POS: begin
            t_idx <= (t_lba >= t_base) ? 8'h01 : 8'h00;
            t_val <= (t_lba >= t_base) ? t_lba - t_base : t_base - t_lba - 19'd1;
            ts    <= T_DIGIT;
         end
         T_DIGIT: begin
            if (t_dig == 3'd5) begin
               t_dig <= '0;
               t_n   <= '0;
               t_abs <= 1'b1;
               t_val <= t_lba;
               if (!t_abs) t_rel <= {t_out[19:0], t_val[3:0]};
               else begin
                  t_out <= {t_out[19:0], t_val[3:0]};
                  ts    <= T_CRYPT;
               end
            end else if (t_val >= 19'(t_unit)) begin
               t_val <= t_val - 19'(t_unit);
               t_n   <= t_n + 4'd1;
            end else begin
               t_out <= {t_out[19:0], t_n};
               t_n   <= '0;
               t_dig <= t_dig + 3'd1;
            end
         end
         T_CRYPT: begin
            if (crypt_key[t_ci] && (t_lba == 19'(crypt_lba) || t_lba == 19'(crypt_lba) + 19'd5)) t_bad <= 1'b1;
            t_ci <= t_ci + 4'd1;
            if (t_ci == 4'd15) ts <= T_STORE;
         end
         T_STORE: begin
            ts <= T_IDLE;
            if (!t_bad) begin
               q_track <= t_bcd;
               q_index <= t_idx;
               q_rel   <= t_rel;
               q_abs   <= t_out;
               if (drive == PLAY && cd_on && mode[2] && t_out[7:4] != rep_last) begin
                  rep_last <= t_out[7:4];
                  d_rep    <= 1'b1;
               end
            end
         end
         default: ts <= T_IDLE;
      endcase

      if (reset) begin
         ts <= T_IDLE; fs_wait <= 1'b0; q_wait <= 1'b1;
      end
   end

   // sector fetch
   typedef enum logic [2:0] {F_IDLE, F_TRACK, F_FREE, F_ACK, F_WORDS} fetch_t;
   fetch_t      fs        = F_IDLE;
   logic [10:0] fw        = '0;
   logic        f_zero    = 1'b0;
   logic [15:0] f_word, f_low = '0;
   logic [14:0] f_abs;
   logic        buf_we    = 1'b0;
   logic [12:0] buf_wa    = '0;
   logic [31:0] buf_wd    = '0;
   logic        used;

   assign cd_hps_lba = 32'(f_lba);
   assign f_word     = f_zero ? 16'h0000 : cd_hps_data;
   assign f_abs      = f_word[15] ? ~f_word[14:0] : f_word[14:0];
   assign used       = sector_end;

   always_ff @(posedge clk1x) begin
      fs_req <= 1'b0;
      buf_we <= 1'b0;
      if (used) f_valid <= 1'b0;

      case (fs)
         F_IDLE: if (ready && !copy_busy && !xa_start && !(f_valid && f_lba == want) && !used && go == O_NONE && calc == '0 &&
                     (drive == SEEK || drive == READ || drive == PLAY)) begin
            f_valid <= 1'b0;
            f_lba   <= want;
            fs_req  <= 1'b1;
            fs      <= F_TRACK;
         end
         F_TRACK: if (t_found) begin
            f_track <= t_bcd;
            f_audio <= toc_qb[54];
            f_zero  <= (f_lba < t_start + ((t_bcd == 8'h01 && !toc_qb[54]) ? 19'd150 : 19'd0));
            fs      <= F_FREE;
            if (t_bcd == 8'hAA) begin f_valid <= 1'b1; fs <= F_IDLE; end
         end
         F_FREE: if (!cd_hps_ack) begin
            cd_hps_req <= 1'b1;
            fs         <= F_ACK;
         end
         F_ACK: if (cd_hps_ack) begin
            cd_hps_req <= 1'b0;
            fw         <= '0;
            f_peak_l   <= '0;
            f_peak_r   <= '0;
            fs         <= F_WORDS;
         end
         F_WORDS: if (cd_hps_write) begin
            fw    <= fw + 11'd1;
            f_low <= f_word;
            if (!fw[0]) begin
               if (f_abs > f_peak_l) f_peak_l <= f_abs;
            end else begin
               if (f_abs > f_peak_r) f_peak_r <= f_abs;
               buf_we <= 1'b1;
               buf_wa <= {3'(wp + 3'd1), fw[10:1]};
               buf_wd <= {f_word, f_low};
               if (fw[10:1] == 10'd3) f_head <= {f_word, f_low};
               if (fw[10:1] == 10'd4) f_sub  <= {f_word, f_low};
               if (fw[10:1] == 10'd587) begin
                  f_valid <= 1'b1;
                  fs      <= F_IDLE;
               end
            end
         end
         default: fs <= F_IDLE;
      endcase

      if (reset) begin
         fs <= F_IDLE; f_valid <= 1'b0; cd_hps_req <= 1'b0;
      end
   end

   // sector buffer
   (* ramstyle = "M10K, no_rw_check" *) logic [31:0] buf_ram [0:8191];
   logic [31:0] buf_q;
   logic [12:0] buf_ra;
   typedef enum logic [1:0] {B_NONE, B_HOST, B_CDDA, B_XA} owner_t;
   owner_t      bo        = B_NONE, bo_next;

   always_ff @(posedge clk1x) begin
      if (buf_we) buf_ram[buf_wa] <= buf_wd;
   end
   always_ff @(posedge clk1x) begin
      buf_q <= buf_ram[buf_ra];
      bo    <= reset ? B_NONE : bo_next;
   end

   logic        h_take;
   logic  [2:0] h_slot    = '0;
   logic  [9:0] h_ptr     = '0, h_left = '0;
   logic [31:0] h_w0      = '0, h_w1 = '0;
   logic  [1:0] h_n       = '0;
   logic  [1:0] h_b       = '0;

   assign h_ready     = (h_n != 2'd0) || (h_left != '0) || (bo == B_HOST);
   assign h_byte      = (h_n != 2'd0) ? h_w0[{h_b, 3'b000} +: 8] : 8'h00;
   assign h_take      = (h_n != 2'd0) && (p2m_accept_i || (bus_rd && bus_addr[1:0] == 2'd2));
   assign host_load   = req_wr && bus_din[7] && !h_ready && slot_ok;
   assign p2m_dreq_o  = 1'b1;
   assign p2m_valid_o = 1'b1;
   assign p2m_data_o  = {24'd0, h_byte};

   logic        h_shift;
   assign h_shift = h_take && h_b == 2'd3;

   always_ff @(posedge clk1x) begin
      if (h_take) h_b <= h_b + 2'd1;
      if (h_shift) h_w0 <= h_w1;
      if (bo == B_HOST) begin
         if (h_n - 2'(h_shift) == 2'd0) h_w0 <= buf_q;
         else                           h_w1 <= buf_q;
      end
      h_n <= h_n - 2'(h_shift) + 2'(bo == B_HOST);

      if (bo_next == B_HOST) begin
         h_ptr  <= h_ptr + 10'd1;
         h_left <= h_left - 10'd1;
      end

      if (host_load) begin
         h_slot <= rp;
         h_ptr  <= slot_raw[rp] ? 10'd3   : 10'd6;
         h_left <= slot_raw[rp] ? 10'd585 : 10'd512;
         h_n    <= '0;
         h_b    <= '0;
      end
      if (reset || (req_wr && !bus_din[7]) || (go == O_INIT)) begin
         h_left <= '0;
         h_n    <= '0;
         h_b    <= '0;
      end
   end

   // CD-DA
   logic        cd_need   = 1'b0;
   logic  [2:0] cd_slot   = '0;
   logic  [9:0] cd_ptr    = '0;

   logic  [2:0] xc_slot   = '0;
   logic  [9:0] xc_ptr    = '0;
   logic        xc_on     = 1'b0;
   logic        xc_q      = 1'b0;

   assign copy_busy = xc_on | xc_q;

   always_comb begin
      bo_next = B_NONE;
      buf_ra  = {xc_slot, xc_ptr};
      if (h_left != '0 && (3'(h_n) + 3'(bo == B_HOST)) < 3'd2 && !host_load) begin
         bo_next = B_HOST;
         buf_ra  = {h_slot, h_ptr};
      end else if (cd_need) begin
         bo_next = B_CDDA;
         buf_ra  = {cd_slot, cd_ptr};
      end else if (xc_on) begin
         bo_next = B_XA;
      end
   end

   // XA buffer
   (* ramstyle = "M10K, no_rw_check" *) logic [31:0] xa_ram [0:2303];
   logic [31:0] xa_q;
   logic [11:0] xa_ra, xa_wa = '0;
   logic  [1:0] xq_wr     = '0, xq_rd = '0;
   logic  [2:0] xq_n      = '0;
   logic  [3:0] xq_stereo = '0, xq_half = '0, xq_byte = '0;
   logic        xa_take;
   logic        xa_lock   = 1'b0;
   logic  [7:0] xa_cfile  = '0, xa_cchan = '0;
   logic        xa_want;
   logic [17:0] xa_lead   = '0;

   always_comb begin
      if (mode[3] && (f_sub[7:0] != xa_file || f_sub[15:8] != xa_chan))           xa_want = 1'b0;
      else if (xa_lock)                                                           xa_want = (f_sub[7:0] == xa_cfile && f_sub[15:8] == xa_cchan);
      else                                                                        xa_want = (f_sub[15:8] != 8'hFF) || (mode[3] && xa_chan == 8'hFF);
   end

   always_ff @(posedge clk1x) begin
      if (bo == B_XA) xa_ram[xa_wa] <= buf_q;
   end
   always_ff @(posedge clk1x) xa_q <= xa_ram[xa_ra];

   always_ff @(posedge clk1x) begin
      xc_q <= xc_on;
      if (bo == B_XA) xa_wa <= xa_wa + 12'd1;

      if (xa_start) begin
         if (xa_want) begin
            xa_lock  <= ~f_sub[23]; // EOF
            xa_cfile <= f_sub[7:0];
            xa_cchan <= f_sub[15:8];
            if (xq_n < 3'd4) begin
               xc_on            <= 1'b1;
               xc_slot          <= wp + 3'd1;
               xc_ptr           <= 10'd6;
               xa_wa            <= {1'b0, xq_wr, 9'd0} + {4'd0, xq_wr, 6'd0};
               xq_stereo[xq_wr] <= f_sub[24];
               xq_half[xq_wr]   <= f_sub[26];
               xq_byte[xq_wr]   <= f_sub[28];
            end
         end
      end else if (xc_on && bo_next == B_XA) begin
         xc_ptr <= xc_ptr + 10'd1;
         if (xc_ptr == 10'd581) xc_on <= 1'b0;
      end

      if (xc_q && !xc_on && !xa_start) xq_wr <= xq_wr + 2'd1;
      xq_n <= xq_n + 3'(xc_q && !xc_on && !xa_start) - 3'(xa_take);

      if (!xa_run) begin
         if (xq_n == '0)                xa_lead <= '0;
         else if (xa_lead != 18'd131072) xa_lead <= xa_lead + 18'd1;
      end

      if (go == O_MODE && !p0[6]) xa_lock <= 1'b0;
      if (r_cmd && cpu == C_INT && run == 8'h0D) xa_lock <= 1'b0;
      if (xa_reset) begin
         xc_on <= 1'b0; xc_q <= 1'b0; xq_wr <= '0; xq_n <= '0; xa_lock <= 1'b0; xa_lead <= '0;
      end
   end

   // audio
   typedef enum logic [3:0] {S_IDLE, S_CDDA, S_NEXT, S_PARAM, S_DATA, S_F0, S_F1, S_SUM, S_CLIP, S_PUSH, S_ZIG, S_ZIGEND, S_VOL, S_OUT, S_CLEAR} snd_t;
   snd_t        ss        = S_CLEAR;
   logic signed [23:0] ma = '0;
   logic signed [16:0] mb = '0;
   logic signed [40:0] mr = '0;
   logic signed [15:0] pcm_l = '0, pcm_r = '0;
   logic        ch        = 1'b0;
   logic  [5:0] sc        = '0;
   logic        cd_sel    = 1'b0;

   logic  [4:0] x_chunk   = '0;
   logic  [2:0] x_block   = '0;
   logic  [4:0] x_samp    = '0;
   logic        x_st, x_hf, x_by;
   logic  [2:0] x_unit, x_last;
   logic  [3:0] x_shift   = '0;
   logic  [1:0] x_filt    = '0;
   logic signed [7:0] x_f0, x_f1;
   logic signed [23:0] old0 [0:1];
   logic signed [23:0] old1 [0:1];
   logic signed [15:0] x_raw = '0;
   logic signed [31:0] x_acc = '0;
   logic signed [31:0] x_div;
   logic signed [23:0] x_new = '0;
   logic signed [15:0] x_out [0:1];
   logic        x_dup     = 1'b0;
   logic  [2:0] x_in      = '0;
   logic  [2:0] zk        = '0;
   logic [11:0] x_base;

   assign x_st    = xq_stereo[xq_rd];
   assign x_hf    = xq_half[xq_rd];
   assign x_by    = xq_byte[xq_rd];
   assign x_base  = {1'b0, xq_rd, 9'd0} + {4'd0, xq_rd, 6'd0} + {2'b00, x_chunk, 5'd0};
   assign x_unit  = x_st ? {x_block[1:0], ch} : x_block;
   assign x_last  = 3'd7 >> (2'(x_st) + 2'(x_by));
   assign xa_ra   = (ss == S_NEXT || ss == S_CLIP) ? x_base + (x_unit[2] ? 12'd2 : 12'd1)
                                                   : x_base + 12'd4 + 12'(x_samp);

   always_comb begin
      case (x_filt)
         2'd0: begin x_f0 = 8'sd0;   x_f1 = 8'sd0;   end
         2'd1: begin x_f0 = 8'sd60;  x_f1 = 8'sd0;   end
         2'd2: begin x_f0 = 8'sd115; x_f1 = -8'sd52; end
         2'd3: begin x_f0 = 8'sd98;  x_f1 = -8'sd55; end
      endcase
   end
   assign x_div = (x_acc + 32'sd32 + (x_acc + 32'sd32 < 0 ? 32'sd63 : 32'sd0)) >>> 6;

   function automatic logic signed [15:0] clip(input logic signed [23:0] v);
      if      (v > 24'sd32767)  return 16'sh7FFF;
      else if (v < -24'sd32768) return 16'sh8000;
      else                      return v[15:0];
   endfunction

   // resampler
   (* ramstyle = "MLAB, no_rw_check" *) logic [31:0] hist [0:31];
   logic  [4:0] hist_p    = '0, hist_a;
   logic        hist_we;
   logic [31:0] hist_q    = '0;
   logic signed [15:0] zz_q = '0;
   logic signed [23:0] z_acc = '0;
   logic signed [23:0] z_term;
   logic signed [40:0] z_round;

   assign hist_we = (ss == S_PUSH) || (ss == S_CLEAR);
   assign hist_a  = hist_p - 5'd1 - sc[4:0];
   assign z_round = mr + (mr < 0 ? 41'sd32767 : 41'sd0);
   assign z_term  = 24'(z_round >>> 15);

   always_ff @(posedge clk1x) begin
      if (hist_we) hist[hist_p] <= (ss == S_CLEAR) ? 32'd0 : {x_out[1], x_out[0]};
      hist_q <= hist[hist_a];
      case ({zk, sc[4:0]})
         8'h05: zz_q <= -16'sd2;
         8'h06: zz_q <= 16'sd10;
         8'h07: zz_q <= -16'sd34;
         8'h08: zz_q <= 16'sd65;
         8'h09: zz_q <= -16'sd84;
         8'h0A: zz_q <= 16'sd52;
         8'h0B: zz_q <= 16'sd9;
         8'h0C: zz_q <= -16'sd266;
         8'h0D: zz_q <= 16'sd1024;
         8'h0E: zz_q <= -16'sd2680;
         8'h0F: zz_q <= 16'sd9036;
         8'h10: zz_q <= 16'sd26516;
         8'h11: zz_q <= -16'sd6016;
         8'h12: zz_q <= 16'sd3021;
         8'h13: zz_q <= -16'sd1571;
         8'h14: zz_q <= 16'sd848;
         8'h15: zz_q <= -16'sd365;
         8'h16: zz_q <= 16'sd107;
         8'h17: zz_q <= 16'sd10;
         8'h18: zz_q <= -16'sd16;
         8'h19: zz_q <= 16'sd17;
         8'h1A: zz_q <= -16'sd8;
         8'h1B: zz_q <= 16'sd3;
         8'h1C: zz_q <= -16'sd1;
         8'h23: zz_q <= -16'sd2;
         8'h25: zz_q <= 16'sd3;
         8'h26: zz_q <= -16'sd19;
         8'h27: zz_q <= 16'sd60;
         8'h28: zz_q <= -16'sd75;
         8'h29: zz_q <= 16'sd162;
         8'h2A: zz_q <= -16'sd227;
         8'h2B: zz_q <= 16'sd306;
         8'h2C: zz_q <= -16'sd67;
         8'h2D: zz_q <= -16'sd615;
         8'h2E: zz_q <= 16'sd3229;
         8'h2F: zz_q <= 16'sd29883;
         8'h30: zz_q <= -16'sd4532;
         8'h31: zz_q <= 16'sd2488;
         8'h32: zz_q <= -16'sd1471;
         8'h33: zz_q <= 16'sd882;
         8'h34: zz_q <= -16'sd424;
         8'h35: zz_q <= 16'sd166;
         8'h36: zz_q <= -16'sd27;
         8'h37: zz_q <= 16'sd5;
         8'h38: zz_q <= 16'sd6;
         8'h39: zz_q <= -16'sd8;
         8'h3A: zz_q <= 16'sd3;
         8'h3B: zz_q <= -16'sd1;
         8'h42: zz_q <= -16'sd1;
         8'h43: zz_q <= 16'sd3;
         8'h44: zz_q <= -16'sd2;
         8'h45: zz_q <= -16'sd5;
         8'h46: zz_q <= 16'sd31;
         8'h47: zz_q <= -16'sd74;
         8'h48: zz_q <= 16'sd179;
         8'h49: zz_q <= -16'sd402;
         8'h4A: zz_q <= 16'sd689;
         8'h4B: zz_q <= -16'sd926;
         8'h4C: zz_q <= 16'sd1272;
         8'h4D: zz_q <= -16'sd1446;
         8'h4E: zz_q <= 16'sd31033;
         8'h4F: zz_q <= -16'sd1446;
         8'h50: zz_q <= 16'sd1272;
         8'h51: zz_q <= -16'sd926;
         8'h52: zz_q <= 16'sd689;
         8'h53: zz_q <= -16'sd402;
         8'h54: zz_q <= 16'sd179;
         8'h55: zz_q <= -16'sd74;
         8'h56: zz_q <= 16'sd31;
         8'h57: zz_q <= -16'sd5;
         8'h58: zz_q <= -16'sd2;
         8'h59: zz_q <= 16'sd3;
         8'h5A: zz_q <= -16'sd1;
         8'h61: zz_q <= -16'sd1;
         8'h62: zz_q <= 16'sd3;
         8'h63: zz_q <= -16'sd8;
         8'h64: zz_q <= 16'sd6;
         8'h65: zz_q <= 16'sd5;
         8'h66: zz_q <= -16'sd27;
         8'h67: zz_q <= 16'sd166;
         8'h68: zz_q <= -16'sd424;
         8'h69: zz_q <= 16'sd882;
         8'h6A: zz_q <= -16'sd1471;
         8'h6B: zz_q <= 16'sd2488;
         8'h6C: zz_q <= -16'sd4532;
         8'h6D: zz_q <= 16'sd29883;
         8'h6E: zz_q <= 16'sd3229;
         8'h6F: zz_q <= -16'sd615;
         8'h70: zz_q <= -16'sd67;
         8'h71: zz_q <= 16'sd306;
         8'h72: zz_q <= -16'sd227;
         8'h73: zz_q <= 16'sd162;
         8'h74: zz_q <= -16'sd75;
         8'h75: zz_q <= 16'sd60;
         8'h76: zz_q <= -16'sd19;
         8'h77: zz_q <= 16'sd3;
         8'h79: zz_q <= -16'sd2;
         8'h80: zz_q <= -16'sd1;
         8'h81: zz_q <= 16'sd3;
         8'h82: zz_q <= -16'sd8;
         8'h83: zz_q <= 16'sd17;
         8'h84: zz_q <= -16'sd16;
         8'h85: zz_q <= 16'sd10;
         8'h86: zz_q <= 16'sd107;
         8'h87: zz_q <= -16'sd365;
         8'h88: zz_q <= 16'sd848;
         8'h89: zz_q <= -16'sd1571;
         8'h8A: zz_q <= 16'sd3021;
         8'h8B: zz_q <= -16'sd6016;
         8'h8C: zz_q <= 16'sd26516;
         8'h8D: zz_q <= 16'sd9036;
         8'h8E: zz_q <= -16'sd2680;
         8'h8F: zz_q <= 16'sd1024;
         8'h90: zz_q <= -16'sd266;
         8'h91: zz_q <= 16'sd9;
         8'h92: zz_q <= 16'sd52;
         8'h93: zz_q <= -16'sd84;
         8'h94: zz_q <= 16'sd65;
         8'h95: zz_q <= -16'sd34;
         8'h96: zz_q <= 16'sd10;
         8'h97: zz_q <= -16'sd1;
         8'h99: zz_q <= 16'sd1;
         8'hA0: zz_q <= 16'sd2;
         8'hA1: zz_q <= -16'sd8;
         8'hA2: zz_q <= 16'sd16;
         8'hA3: zz_q <= -16'sd35;
         8'hA4: zz_q <= 16'sd43;
         8'hA5: zz_q <= 16'sd26;
         8'hA6: zz_q <= -16'sd235;
         8'hA7: zz_q <= 16'sd635;
         8'hA8: zz_q <= -16'sd1352;
         8'hA9: zz_q <= 16'sd2810;
         8'hAA: zz_q <= -16'sd5882;
         8'hAB: zz_q <= 16'sd21472;
         8'hAC: zz_q <= 16'sd15367;
         8'hAD: zz_q <= -16'sd4681;
         8'hAE: zz_q <= 16'sd2062;
         8'hAF: zz_q <= -16'sd839;
         8'hB0: zz_q <= 16'sd347;
         8'hB1: zz_q <= -16'sd68;
         8'hB2: zz_q <= -16'sd23;
         8'hB3: zz_q <= 16'sd70;
         8'hB4: zz_q <= -16'sd35;
         8'hB5: zz_q <= 16'sd17;
         8'hB6: zz_q <= -16'sd5;
         8'hC0: zz_q <= -16'sd5;
         8'hC1: zz_q <= 16'sd17;
         8'hC2: zz_q <= -16'sd35;
         8'hC3: zz_q <= 16'sd70;
         8'hC4: zz_q <= -16'sd23;
         8'hC5: zz_q <= -16'sd68;
         8'hC6: zz_q <= 16'sd347;
         8'hC7: zz_q <= -16'sd839;
         8'hC8: zz_q <= 16'sd2062;
         8'hC9: zz_q <= -16'sd4681;
         8'hCA: zz_q <= 16'sd15367;
         8'hCB: zz_q <= 16'sd21472;
         8'hCC: zz_q <= -16'sd5882;
         8'hCD: zz_q <= 16'sd2810;
         8'hCE: zz_q <= -16'sd1352;
         8'hCF: zz_q <= 16'sd635;
         8'hD0: zz_q <= -16'sd235;
         8'hD1: zz_q <= 16'sd26;
         8'hD2: zz_q <= 16'sd43;
         8'hD3: zz_q <= -16'sd35;
         8'hD4: zz_q <= 16'sd16;
         8'hD5: zz_q <= -16'sd8;
         8'hD6: zz_q <= 16'sd2;
         default: zz_q <= '0;
      endcase
   end

   // volume
   logic  [7:0] vol_ll = 8'h80, vol_lr = 8'h00, vol_rl = 8'h00, vol_rr = 8'h80;
   logic  [7:0] new_ll = 8'h80, new_lr = 8'h00, new_rl = 8'h00, new_rr = 8'h80;
   logic        xa_mute = 1'b0;
   logic        audible;
   logic signed [23:0] v_acc = '0;
   logic signed [15:0] v_left = '0;

   assign audible = !muted && (cd_sel || !xa_mute);

   always_ff @(posedge clk1x) begin
      if (bus_wr && index == 2'd2 && bus_addr[1:0] == 2'd2) new_ll <= bus_din;
      if (bus_wr && index == 2'd2 && bus_addr[1:0] == 2'd3) new_lr <= bus_din;
      if (bus_wr && index == 2'd3 && bus_addr[1:0] == 2'd1) new_rr <= bus_din;
      if (bus_wr && index == 2'd3 && bus_addr[1:0] == 2'd2) new_rl <= bus_din;
      if (bus_wr && index == 2'd3 && bus_addr[1:0] == 2'd3) begin
         xa_mute <= bus_din[0];
         if (bus_din[5]) {vol_ll, vol_lr, vol_rl, vol_rr} <= {new_ll, new_lr, new_rl, new_rr};
      end
      if (reset) begin
         {new_ll, new_lr, new_rl, new_rr} <= 32'h80000080;
         {vol_ll, vol_lr, vol_rl, vol_rr} <= 32'h80000080;
         xa_mute <= 1'b0;
      end
   end

   always_ff @(posedge clk1x) begin
      mr      <= ma * mb;
      xa_take <= 1'b0;
      sc      <= sc + 6'd1;

      if (bo_next == B_CDDA) cd_need <= 1'b0;
      if (cdda_start) begin
         cd_on   <= 1'b1;
         cd_slot <= wp;
         cd_ptr  <= '0;
      end

      case (ss)
         S_IDLE: begin
            sc <= '0;
            ch <= 1'b0;
            if (spu_tick) begin
               cd_sel <= (drive == PLAY) || (drive == READ && mode[0] && cd_on);
               if ((drive == PLAY) || (drive == READ && mode[0] && cd_on)) begin
                  if (cd_on) begin cd_need <= 1'b1; ss <= S_CDDA; end
                  else ss <= S_VOL;
               end else if (xa_run || (xq_n != '0 && xa_lead == 18'd131072)) begin
                  xa_run <= 1'b1;
                  x_in   <= 3'd6;
                  ss     <= (zk == 3'd0) ? S_NEXT : S_ZIG;
               end else begin
                  pcm_l <= '0;
                  pcm_r <= '0;
                  ss    <= S_VOL;
               end
            end
         end

         S_CDDA: if (bo == B_CDDA) begin
            {pcm_r, pcm_l} <= buf_q;
            cd_ptr <= cd_ptr + (speed ? 10'd2 : 10'd1);
            if (cd_ptr >= (speed ? 10'd586 : 10'd587)) cd_on <= 1'b0;
            sc <= '0;
            ss <= S_VOL;
         end

         // ADPCM
         S_NEXT: begin
            sc <= '0;
            if (x_in == 3'd0) ss <= S_ZIG;
            else if (x_dup) begin x_dup <= 1'b0; ss <= S_PUSH; end
            else if (xq_n == '0) begin x_out[0] <= '0; x_out[1] <= '0; xa_run <= 1'b0; ss <= S_PUSH; end
            else ss <= S_PARAM;
         end
         S_PARAM: begin
            x_shift <= (xa_q[{x_unit[1:0], 3'b000} +: 4] > 4'd12) ? 4'd9 : xa_q[{x_unit[1:0], 3'b000} +: 4];
            x_filt  <= xa_q[{x_unit[1:0], 3'b100} +: 2];
            ss      <= S_DATA;
         end
         S_DATA: begin
            x_raw <= x_by ? {xa_q[{x_unit[1:0], 3'b000} +: 8], 8'h00} : {xa_q[{x_unit, 2'b00} +: 4], 12'h000};
            ma    <= old0[ch];
            mb    <= 17'(x_f0);
            ss    <= S_F0;
         end
         S_F0: begin
            ma <= old1[ch];
            mb <= 17'(x_f1);
            ss <= S_F1;
         end
         S_F1: begin x_acc <= 32'(mr); ss <= S_SUM; end
         S_SUM: begin x_acc <= x_acc + 32'(mr); ss <= S_CLIP; x_new <= 24'(x_raw) >>> x_shift; end
         S_CLIP: begin
            old1[ch] <= old0[ch];
            old0[ch] <= x_new + 24'(x_div);
            x_out[ch] <= clip(x_new + 24'(x_div));
            if (!x_st) x_out[1] <= clip(x_new + 24'(x_div));
            if (x_st && !ch) begin ch <= 1'b1; ss <= S_PARAM; end
            else begin
               ch    <= 1'b0;
               x_dup <= x_hf;
               ss    <= S_PUSH;
               if (x_samp == 5'd27) begin
                  x_samp <= '0;
                  if (x_block == x_last) begin
                     x_block <= '0;
                     if (x_chunk == 5'd17) begin
                        x_chunk <= '0;
                        xa_take <= 1'b1;
                        xq_rd   <= xq_rd + 2'd1;
                     end else x_chunk <= x_chunk + 5'd1;
                  end else x_block <= x_block + 3'd1;
               end else x_samp <= x_samp + 5'd1;
            end
         end
         S_PUSH: begin
            hist_p <= hist_p + 5'd1;
            x_in   <= x_in - 3'd1;
            ss     <= S_NEXT;
         end

         // 37800 -> 44100
         S_ZIG: begin
            ma <= ch ? 24'($signed(hist_q[31:16])) : 24'($signed(hist_q[15:0]));
            mb <= 17'(zz_q);
            if (sc == 6'd2) z_acc <= '0;
            if (sc >= 6'd3) z_acc <= z_acc + z_term;
            if (sc == 6'd31) begin
               ss <= S_ZIGEND;
            end
         end
         S_ZIGEND: begin
            sc <= '0;
            if (!ch) begin pcm_l <= clip(z_acc); ch <= 1'b1; ss <= S_ZIG; end
            else begin
               pcm_r <= clip(z_acc);
               ch    <= 1'b0;
               zk    <= (zk == 3'd6) ? 3'd0 : zk + 3'd1;
               ss    <= S_VOL;
            end
         end

         S_VOL: begin
            ma <= sc[0] ? 24'(pcm_r) : 24'(pcm_l);
            case (sc[1:0])
               2'd0: mb <= 17'(vol_ll);
               2'd1: mb <= 17'(vol_rl);
               2'd2: mb <= 17'(vol_lr);
               2'd3: mb <= 17'(vol_rr);
            endcase
            case (sc)
               6'd2: v_acc <= 24'(mr >>> 7);
               6'd3: v_acc <= v_acc + 24'(mr >>> 7);
               6'd4: begin v_left <= clip(v_acc); v_acc <= 24'(mr >>> 7); end
               6'd5: v_acc <= v_acc + 24'(mr >>> 7);
               default: ;
            endcase
            if (sc == 6'd5) ss <= S_OUT;
         end
         S_OUT: begin
            cd_left  <= audible ? v_left : 16'd0;
            cd_right <= audible ? clip(v_acc) : 16'd0;
            ss       <= S_IDLE;
         end

         S_CLEAR: begin
            hist_p <= hist_p + 5'd1;
            if (sc[4:0] == 5'd31) ss <= S_IDLE;
         end
         default: ss <= S_IDLE;
      endcase

      if (drive != PLAY && drive != READ) cd_on <= 1'b0;

      if (reset || xa_reset) begin
         ss <= S_CLEAR; sc <= '0; cd_need <= 1'b0; cd_on <= 1'b0; xa_run <= 1'b0;
         old0[0] <= '0; old0[1] <= '0; old1[0] <= '0; old1[1] <= '0;
         x_chunk <= '0; x_block <= '0; x_samp <= '0; x_dup <= 1'b0; zk <= '0; xq_rd <= '0; ch <= 1'b0;
         pcm_l <= '0; pcm_r <= '0;
      end
   end

endmodule
