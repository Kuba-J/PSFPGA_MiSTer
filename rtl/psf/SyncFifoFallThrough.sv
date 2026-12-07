// Verilog rewrite of PSX_MiSTer rtl/SyncFifoFallThrough.vhd (Robert Peip, GPLv2).

module SyncFifoFallThrough #(
   parameter int SIZE              = 4,
   parameter int DATAWIDTH         = 8,
   parameter int NEARFULLDISTANCE  = 1,
   parameter int NEAREMPTYDISTANCE = 0
)(
   input  logic                 clk,
   input  logic                 reset,

   input  logic [DATAWIDTH-1:0] Din,
   input  logic                 Wr,
   output logic                 Full      = 1'b0,
   output logic                 NearFull  = 1'b0,

   output logic [DATAWIDTH-1:0] Dout      = '0,
   input  logic                 Rd,
   output logic                 Empty     = 1'b1,
   output logic                 NearEmpty = 1'b0
);

   localparam int SIZEBITS = $clog2(SIZE);

   logic [DATAWIDTH-1:0] memory [0:SIZE-1];
   initial for (int i = 0; i < SIZE; i++) memory[i] = '0;

   logic [SIZEBITS-1:0] wrcnt   = '0;
   logic [SIZEBITS-1:0] rdcnt   = '0;
   logic [SIZEBITS-1:0] fifocnt = '0;

   logic                full_wire;
   logic                empty_wire;
   logic [SIZEBITS-1:0] newCount;
   logic [SIZEBITS-1:0] rdcnt_next;

   assign full_wire  = (fifocnt == {SIZEBITS{1'b1}});
   assign empty_wire = (fifocnt == '0);
   assign rdcnt_next = rdcnt + 1'd1;

   always_comb begin
      newCount = fifocnt;
      if (Wr && !full_wire) begin
         if (!Rd || empty_wire)
            newCount = newCount + 1'd1;
      end else if (Rd && !empty_wire) begin
         newCount = newCount - 1'd1;
      end
   end

   always_ff @(posedge clk) begin
      if (reset) begin
         wrcnt   <= '0;
         rdcnt   <= '0;
         fifocnt <= '0;
         Full    <= 1'b0;
         Empty   <= 1'b1;
      end else begin
         NearFull  <= (fifocnt >= NEARFULLDISTANCE);
         NearEmpty <= !(fifocnt >= NEAREMPTYDISTANCE);

         if (Wr && !full_wire) begin
            memory[wrcnt] <= Din;
            wrcnt         <= wrcnt + 1'd1;
         end

         if (Rd && !empty_wire) begin
            rdcnt <= rdcnt_next;
            Dout  <= memory[rdcnt_next];
         end else begin
            Dout  <= memory[rdcnt];
         end

         Empty <= (newCount == '0 || empty_wire || (fifocnt == 1 && Rd));
         Full  <= (newCount == {SIZEBITS{1'b1}} || full_wire);

         fifocnt <= newCount;
      end
   end

endmodule
