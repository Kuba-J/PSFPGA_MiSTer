// ---------------------------------------------------------------------------------------------
// psf_video : PS1 display output
//
//  * display registers (GP1 writes seen on the CPU bus)
//  * raster counters, sync, GPUSTAT.13/31, hblank/vblank/dot clock for the timers
//  * line fetch from VRAM in DDR3 (ddr_arb client), two line buffers
//
// Written for this project. Timing follows the psx-spx documentation.
// License: GPLv2
// ---------------------------------------------------------------------------------------------

module psf_video
#(
   parameter logic [27:0] VRAM_BASE = 28'h3000000      // 1 MB aligned
)(
   input  logic        clk1x,
   input  logic        clk2x,
   input  logic        clkvid,
   input  logic        reset,

   input  logic        syncInterlace,

   // GP1 writes (clk1x)
   input  logic        gp1_write,
   input  logic [31:0] gp1_data,

   // timing for system (clk1x)
   output logic        timing_hblank,
   output logic        timing_vblank,
   output logic        timing_field,
   output logic        timing_stat31,
   output logic        timing_stat13,
   output logic        timing_dotclock,
   output logic        timing_isPal,

   // ddr_arb client (clk2x)
   output logic        c_req   = 1'b0,
   input  logic        c_gnt,
   output logic [27:0] c_addr,
   output logic  [7:0] c_burst = '0,
   output logic        c_rd    = 1'b0,
   input  logic [63:0] c_dout,
   input  logic        c_dout_ready,
   input  logic        c_busy,

   // video out (clkvid)
   output logic        video_hsync     = 1'b0,
   output logic        video_vsync     = 1'b0,
   output logic        video_hblank    = 1'b1,
   output logic        video_vblank    = 1'b1,
   output logic        video_ce        = 1'b0,
   output logic        video_interlace,
   output logic  [7:0] video_r         = '0,
   output logic  [7:0] video_g         = '0,
   output logic  [7:0] video_b         = '0,
   output logic        video_isPal,
   output logic  [2:0] video_hResMode
);

   // ------------------------------------------------------------------ display registers (clk1x)
   logic        disp_off = 1'b1;       // GP1(03h)
   logic  [9:0] vram_x   = '0;         // GP1(05h)
   logic  [8:0] vram_y   = '0;
   logic [23:0] range_h  = 24'hC60260; // GP1(06h)
   logic [19:0] range_v  = 20'h3FC10;  // GP1(07h)
   logic  [6:0] mode     = '0;         // GP1(08h)
   logic        cfg_new  = 1'b0;       // toggles after a change

   always_ff @(posedge clk1x) begin
      if (reset || (gp1_write && gp1_data[29:24] == 6'h00)) begin
         disp_off <= 1'b1;
         vram_x   <= '0;
         vram_y   <= '0;
         range_h  <= 24'hC60260;
         range_v  <= 20'h3FC10;
         mode     <= '0;
      end else if (gp1_write) begin
         case (gp1_data[29:24])
            6'h03: disp_off         <= gp1_data[0];
            6'h05: {vram_y, vram_x} <= {gp1_data[18:1], 1'b0};
            6'h06: range_h          <= gp1_data[23:0];
            6'h07: range_v          <= gp1_data[19:0];
            6'h08: mode             <= gp1_data[6:0];
            default: ;
         endcase
      end
      if (gp1_write) cfg_new <= ~cfg_new;
   end

   assign timing_isPal = mode[3];

   // ------------------------------------------------------------------ registers in the video clock
   (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *)
   logic [2:0] vs_a = '0, vs_b = '0;
   logic        cfg_old = 1'b0;
   logic        rst;
   logic        v_sync480;
   logic        v_off    = 1'b1;
   logic        v_y0     = 1'b0;
   logic  [1:0] v_x0     = '0;
   logic [11:0] x1       = 12'h260, x2 = 12'hC60;
   logic  [9:0] y1       = 10'h010, y2 = 10'h0FF;
   logic  [6:0] v_mode   = '0;

   assign rst       = vs_b[0];
   assign v_sync480 = vs_b[1];

   always_ff @(posedge clkvid) begin
      vs_a    <= {cfg_new, syncInterlace, reset};
      vs_b    <= vs_a;
      cfg_old <= vs_b[2];
      if (rst || cfg_old != vs_b[2]) begin
         v_off    <= disp_off;
         v_y0     <= vram_y[0];
         v_x0     <= vram_x[1:0];
         {x2, x1} <= range_h;
         {y2, y1} <= range_v;
         v_mode   <= mode;
      end
   end

   wire tall      = v_mode[2];
   wire pal       = v_mode[3];
   wire rgb24     = v_mode[4];
   wire interlace = v_mode[5];
   wire i480      = tall & interlace;

   // video clocks per dot, nominal width
   logic  [3:0] dot_len;
   logic  [9:0] width_max;
   always_comb begin
      casez ({v_mode[6], v_mode[1:0]})
         3'b1??:  begin dot_len = 4'd7;  width_max = 10'd368; video_hResMode = 3'd2; end
         3'b000:  begin dot_len = 4'd10; width_max = 10'd256; video_hResMode = 3'd4; end
         3'b001:  begin dot_len = 4'd8;  width_max = 10'd320; video_hResMode = 3'd3; end
         3'b010:  begin dot_len = 4'd5;  width_max = 10'd512; video_hResMode = 3'd1; end
         default: begin dot_len = 4'd4;  width_max = 10'd640; video_hResMode = 3'd0; end
      endcase
   end

   // ------------------------------------------------------------------ raster
   // Line 0 is the first line after the leading edge of vsync. GP1(07h) counts from line 2.
   localparam logic [11:0] SYNC_LEAD  = 12'd32;       // hsync starts before the line ends
   localparam logic [11:0] SYNC_LEN   = 12'd252;              // 4.7 us

   logic [11:0] h        = '0;
   logic [11:0] h_len    = 12'd3413;
   logic        half_clk = 1'b0;                      // NTSC line is 3412.5 clocks
   logic  [8:0] v        = '0;
   logic        field    = 1'b0;
   logic        half_vs  = 1'b0;
   logic  [8:0] v_last;
   logic        h_end, v_end, line_start = 1'b0;
   logic [11:0] h_left, half_line;

   always_comb begin
      if (!interlace || v_sync480) v_last = pal ? 9'd313 : 9'd262;
      else if (!field)             v_last = pal ? 9'd312 : 9'd262;
      else                         v_last = pal ? 9'd311 : 9'd261;
   end
   assign h_left = h_len - h;
   assign half_line = pal ? 12'd1734 : 12'd1738;      // vsync in the middle of a line, from its end
   assign h_end  = (h_left <= 12'd1);
   assign v_end  = (v >= v_last);

   always_ff @(posedge clkvid) begin
      line_start <= h_end & ~rst;
      if (rst) begin
         h           <= '0;
         h_len       <= 12'd3413;
         half_clk    <= 1'b0;
         v           <= '0;
         video_hsync <= 1'b0;
         video_vsync <= 1'b0;
      end else begin
         h <= h + 12'd1;
         if (h_end) begin
            h        <= '0;
            half_clk <= ~half_clk & ~pal;
            h_len    <= pal ? 12'd3405 : half_clk ? 12'd3413 : 12'd3412;
            v        <= v_end ? 9'd0 : v + 9'd1;
         end

         if (h_left == SYNC_LEAD)           video_hsync <= 1'b1;
         if (h == SYNC_LEN - SYNC_LEAD)     video_hsync <= 1'b0;

         // the field that follows an even one starts half a line early
         if (v_end && h_left == ((interlace && !field && !v_sync480) ? half_line : SYNC_LEAD)) begin
            video_vsync <= 1'b1;
            half_vs     <= interlace & ~field & ~v_sync480;
         end
         if (v == 9'd2 && h_left == (half_vs ? half_line : SYNC_LEAD))
            video_vsync <= 1'b0;
      end
   end

   // ------------------------------------------------------------------ line decoding
   logic  [9:0] d, d_next;                            // this line, next line as in GP1(07h)
   logic        vblank     = 1'b1;
   logic        vblank_now;
   logic        started    = 1'b0;                    // the picture of this frame has started
   logic        late;
   logic        shown_odd  = 1'b0;                    // field on the screen
   logic        shown_now;
   logic        odd_line   = 1'b0;                    // GPUSTAT.31
   logic        i480_q     = 1'b0;
   logic        line_ok    = 1'b0;                    // this line has a picture
   logic        next_ok    = 1'b0;
   logic        window     = 1'b0;                    // line inside the visible part of the frame
   logic  [9:0] width      = 10'd256;

   logic        rq_toggle  = 1'b0;
   logic        rq_bank    = 1'b0;
   logic  [8:0] rq_line    = '0;
   logic  [9:0] rq_width   = '0;
   logic        show_bank  = 1'b0;

   always_comb begin
      d      = (v <= 9'd2) ? 10'd0 : 10'(v) - 10'd2;
      d_next = (v <= 9'd1 || v_end) ? 10'd0 : 10'(v) - 10'd1;

      // the start can be moved to a line that has just passed (Ridge Racer Turbo screen adjust):
      // the picture then starts at once, so no frame loses its vblank
      late = !started && d > y1 && d < y2;

      vblank_now = vblank;
      if (d == y1 || late)              vblank_now = 1'b0;
      else if (d == y2 || d == 10'd0)   vblank_now = 1'b1;

      shown_now = shown_odd;
      if (vblank_now && !vblank) shown_now = i480 & ~field;
   end

   always_ff @(posedge clkvid) begin
      if (rst) begin
         field     <= 1'b0;
         vblank    <= 1'b1;
         started   <= 1'b0;
         shown_odd <= 1'b0;
         odd_line  <= 1'b0;
         line_ok   <= 1'b0;
         next_ok   <= 1'b0;
         window    <= 1'b0;
      end else begin
         i480_q <= i480;
         if (i480 && !i480_q) begin                   // the field continues the last line shown
            field     <= odd_line;
            shown_odd <= odd_line;
         end

         if (line_start) begin
            if (v == 9'd0) field <= interlace & ~field;
            vblank    <= vblank_now;
            started   <= ~vblank_now | (started & (d != 10'd0));
            shown_odd <= shown_now;

            // 480i: the bit is set one line before the picture and cleared one line before its end
            if (!i480)                                 odd_line <= ~vblank_now & (d[0] ^ v_y0);
            else if (d + 10'd1 == y1 || late)          odd_line <= shown_now ^ v_y0;
            else if (vblank_now || d + 10'd1 == y2)    odd_line <= 1'b0;

            window <= pal ? (d >= 10'd19 && d < 10'd307) : (d >= 10'd16 && d < 10'd256);

            // the line requested one line ago is shown now, the next one is requested
            line_ok   <= next_ok;
            show_bank <= rq_bank;
            next_ok   <= 1'b0;
            if (d_next >= y1 && d_next < y2) begin
               next_ok   <= 1'b1;
               rq_toggle <= ~rq_toggle;
               rq_bank   <= ~rq_bank;
               rq_line   <= tall ? 9'({d_next - y1, i480 & shown_now}) : 9'(d_next - y1);
               rq_width  <= width;
            end
         end
      end
   end

   assign video_vblank    = ~window;
   assign video_isPal     = pal;
   assign video_interlace = tall & field;

   // ------------------------------------------------------------------ dots
   logic  [3:0] dot     = '0;
   logic        tick;
   logic        draw    = 1'b0;
   logic        drawn   = 1'b0;
   logic  [9:0] x       = '0;
   logic        draw_end;
   logic        tmr_hblank = 1'b1;
   logic        tmr_dot    = 1'b0;
   logic        extra_hblank;

   assign tick     = (dot >= dot_len - 4'd1);
   assign extra_hblank = v_end & field & interlace & ~pal & ~v_sync480 & (h_left[11:3] == half_line[11:3]);
   assign draw_end = (h >= x2) && (x[1:0] == 2'd3);   // whole groups of four dots

   always_ff @(posedge clkvid) begin
      dot      <= (tick || line_start) ? 4'd0 : dot + 4'd1;
      video_ce <= tick;

      // 320 dot PAL lines have 426 dots
      if (tick || (line_start && pal && dot_len == 4'd8)) tmr_dot <= ~tmr_dot;

      if (rst) begin
         draw         <= 1'b0;
         drawn        <= 1'b0;
         video_hblank <= 1'b1;
      end else if (line_start) begin
         draw         <= 1'b0;
         drawn        <= 1'b0;
         x            <= '0;
      end else if (tick) begin
         video_hblank <= ~draw;
         if (draw) begin
            if (x != '1) x <= x + 10'd1;
            if (draw_end) begin
               draw  <= 1'b0;
               drawn <= 1'b1;
               width <= x + 10'd1;
            end
         end else if (!drawn && h > x1) begin
            draw <= 1'b1;
         end
      end

      // the short NTSC field has one more hblank, both fields count 263
      if (!draw || extra_hblank) tmr_hblank <= 1'b1;
      else if (tick)             tmr_hblank <= 1'b0;
   end

   // ------------------------------------------------------------------ line buffers, pixels
   (* ramstyle = "M10K, no_rw_check" *) logic [63:0] line_ram [0:511];
   logic [63:0] ram_q;
   logic  [1:0] phase  = '0;
   logic  [9:0] half, half_rd;                        // halfword in the line
   logic  [1:0] sel    = '0;
   logic [15:0] word, word_lo = '0;
   logic  [7:0] red, green, blue;

   always_comb begin
      half    = 10'(v_x0) + x + (rgb24 ? 10'(x[9:1]) : 10'd0);
      half_rd = half + 10'(phase != 2'd0);
      word    = ram_q[{sel, 4'b0000} +: 16];
      if (!rgb24) begin
         red   = {word_lo[4:0],   word_lo[4:2]};
         green = {word_lo[9:5],   word_lo[9:7]};
         blue  = {word_lo[14:10], word_lo[14:12]};
      end else if (!x[0]) begin
         {blue, green, red} = {word[7:0], word_lo};
      end else begin
         {blue, green, red} = {word, word_lo[15:8]};
      end
   end

   always_ff @(posedge clkvid) begin
      ram_q <= line_ram[{show_bank, half_rd[9:2]}];
      sel   <= half_rd[1:0];
      if (tick || line_start) phase <= 2'd0;
      else if (phase != 2'd2) phase <= phase + 2'd1;
      if (phase == 2'd1) word_lo <= word;

      if (tick && draw) begin
         if (v_off || !line_ok || !window || x >= width_max) {video_r, video_g, video_b} <= '0;
         else                                                {video_r, video_g, video_b} <= {red, green, blue};
      end
   end

   // ------------------------------------------------------------------ line fetch (clk2x)
   (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *)
   logic [1:0] rq_sync = '0;
   logic       rq_seen = 1'b0;

   typedef enum logic [1:0] {IDLE, START, COMMAND, DATA} fetch_t;
   fetch_t      fetch  = IDLE;
   logic  [8:0] row    = '0;
   logic  [7:0] col    = '0;                          // 64 bit words, wraps inside the VRAM line
   logic  [8:0] left   = '0;
   logic  [7:0] beats  = '0;
   logic  [8:0] wr_ptr = '0;
   logic [10:0] need;
   logic  [8:0] words, to_edge;
   logic  [7:0] burst;

   always_comb begin
      need    = 11'(rq_width) + (mode[4] ? 11'(rq_width[9:1]) : 11'd0) + 11'(vram_x[1:0]) + 11'd3;
      words   = (need[10:2] > 9'd256) ? 9'd256 : need[10:2];
      to_edge = 9'd256 - 9'(col);
      burst   = 8'd128;
      if (left    < 9'd128)                    burst = left[7:0];
      if (to_edge < 9'd128 && to_edge < left)  burst = to_edge[7:0];
   end

   assign c_addr = {VRAM_BASE[27:20], row, col, 3'b000};

   always_ff @(posedge clk2x) begin
      rq_sync <= {rq_sync[0], rq_toggle};

      if (c_dout_ready && fetch == DATA) line_ram[wr_ptr] <= c_dout;

      if (reset) begin
         fetch   <= IDLE;
         c_req   <= 1'b0;
         c_rd    <= 1'b0;
         rq_seen <= rq_sync[1];
      end else begin
         case (fetch)
            IDLE: begin
               rq_seen <= rq_sync[1];
               row     <= rq_line + vram_y;
               col     <= vram_x[9:2];
               left    <= words;
               wr_ptr  <= {rq_bank, 8'd0};
               if (rq_seen != rq_sync[1] && !disp_off) begin
                  c_req <= 1'b1;
                  fetch <= START;
               end
            end
            START: if (c_gnt) begin
               c_burst <= burst;
               beats   <= burst;
               left    <= left - 9'(burst);
               c_rd    <= 1'b1;
               fetch   <= COMMAND;
            end
            COMMAND: if (!c_busy) begin
               c_rd  <= 1'b0;
               fetch <= DATA;
            end
            DATA: if (c_dout_ready) begin
               wr_ptr <= wr_ptr + 9'd1;
               col    <= col + 8'd1;
               beats  <= beats - 8'd1;
               if (beats == 8'd1) begin
                  if (left == 9'd0) begin
                     c_req <= 1'b0;
                     fetch <= IDLE;
                  end else begin
                     fetch <= START;
                  end
               end
            end
         endcase
      end
   end

   // ------------------------------------------------------------------ timing for the system (clk1x)
   (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF; -name SYNCHRONIZER_IDENTIFICATION \"FORCED IF ASYNCHRONOUS\"" *)
   logic [4:0] sys_a = '0, sys_b = '0;
   logic       dot_q = 1'b0;

   always_ff @(posedge clk1x) begin
      sys_a           <= {tmr_dot, field, odd_line, vblank, tmr_hblank};
      sys_b           <= sys_a;
      dot_q           <= sys_b[4];
      timing_dotclock <= (sys_b[4] ^ dot_q) & ~reset;
   end

   assign timing_hblank = sys_b[0];
   assign timing_vblank = sys_b[1];
   assign timing_stat31 = sys_b[2];
   assign timing_field  = ~sys_b[2];
   assign timing_stat13 = ~(sys_b[3] & mode[5]);

endmodule
