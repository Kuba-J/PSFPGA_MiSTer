// ---------------------------------------------------------------------------------------------
// psf_bus_seq : ps-fpga peripheral bus (pipelined wishbone: stb/stall/ack, 32 bit, byte sel)
//               -> PSX_MiSTer peripheral bus (single cycle read/write pulses, read data one
//               cycle after bus_read, device width 8/16/32 bit).
//
// A 32 bit access is split into DW sized accesses for every selected lane (same as
// memorymux.vhd of PSX_MiSTer does for SPU/CD-ROM).
// ps-fpga's iomux expects the ack exactly one cycle after the request was accepted
// (stb & ~stall), so the request is stalled while the device accesses run and accepted
// at the end.
// ---------------------------------------------------------------------------------------------

module psf_bus_seq #(
   parameter int DW = 16   // 8, 16 or 32
)(
   input  logic          clk,
   input  logic          reset,

   input  logic   [31:0] cfg_addr,
   input  logic   [31:0] cfg_data_wr,
   input  logic          cfg_stb,
   input  logic          cfg_we,
   input  logic    [3:0] cfg_sel,
   output logic   [31:0] cfg_data_rd,
   output logic          cfg_ack,
   output logic          cfg_stall,

   output logic   [12:0] bus_addr,
   output logic [DW-1:0] bus_dataWrite,
   output logic          bus_read,
   output logic          bus_write,
   input  logic [DW-1:0] bus_dataRead
);

   localparam int STEP = DW / 8;

   localparam logic [2:0] IDLE        = 3'd0;
   localparam logic [2:0] ACCESS_LANE = 3'd1;
   localparam logic [2:0] WAITDATA    = 3'd2;
   localparam logic [2:0] CAPTURE     = 3'd3;
   localparam logic [2:0] DONE        = 3'd4;

   logic  [2:0] state = IDLE;

   logic [12:0] addr_q;
   logic [31:0] data_q;
   logic  [3:0] sel_q;
   logic        we_q;
   logic  [2:0] lane;        // 0..4
   logic [31:0] rdata;
   logic        ack_q = 1'b0;

   function automatic logic lane_used(input logic [3:0] sel, input int l);
      for (int i = 0; i < STEP; i++)
         if (sel[l + i]) return 1'b1;
      return 1'b0;
   endfunction

   assign cfg_stall   = (state == DONE) ? 1'b0 :
                        (state != IDLE) ? 1'b1 :
                                          cfg_stb;
   assign cfg_ack     = ack_q;
   assign cfg_data_rd = rdata;

   always_ff @(posedge clk) begin
      bus_read  <= 1'b0;
      bus_write <= 1'b0;
      ack_q     <= 1'b0;

      if (reset) begin
         state <= IDLE;
      end else begin
         case (state)
            IDLE: begin
               if (cfg_stb) begin
                  addr_q <= cfg_addr[12:0];
                  data_q <= cfg_data_wr;
                  we_q   <= cfg_we;
                  if (DW == 32)
                     sel_q <= 4'b1111;
                  else
                     sel_q <= cfg_sel;
                  rdata  <= '0;
                  lane   <= 3'd0;
                  state  <= ACCESS_LANE;
               end
            end

            ACCESS_LANE: begin
               if (lane >= 3'd4) begin
                  state <= DONE;
               end else if (lane_used(sel_q, lane)) begin
                  bus_addr      <= {addr_q[12:2], lane[1:0]};
                  bus_dataWrite <= data_q[lane * 8 +: DW];
                  if (we_q) begin
                     bus_write <= 1'b1;
                     lane      <= lane + 3'(STEP);
                  end else begin
                     bus_read  <= 1'b1;
                     state     <= WAITDATA;
                  end
               end else begin
                  lane <= lane + 3'(STEP);
               end
            end

            WAITDATA: begin  // device registers its read data at the end of the bus_read cycle
               state <= CAPTURE;
            end

            CAPTURE: begin
               rdata[lane * 8 +: DW] <= bus_dataRead;
               lane  <= lane + 3'(STEP);
               state <= ACCESS_LANE;
            end

            DONE: begin      // request accepted in this cycle (stall = 0), ack follows
               if (cfg_stb)
                  ack_q <= 1'b1;
               state <= IDLE;
            end

            default: ;
         endcase
      end
   end

endmodule
