// Verilog rewrite of PSX_MiSTer rtl/SyncFifo.vhd (Robert Peip, GPLv2).

module SyncFifo #(
   parameter int SIZE             = 4,
   parameter int DATAWIDTH        = 8,
   parameter int NEARFULLDISTANCE = 1
)(
   input  logic                 clk,
   input  logic                 reset,

   input  logic [DATAWIDTH-1:0] Din,
   input  logic                 Wr,
   output logic                 Full,
   output logic                 NearFull,

   output logic [DATAWIDTH-1:0] Dout,
   input  logic                 Rd,
   output logic                 Empty
);

   localparam int SIZEBITS = $clog2(SIZE);

   logic [DATAWIDTH-1:0] memory [0:SIZE-1];

   logic [SIZEBITS-1:0] wrcnt   = '0;
   logic [SIZEBITS-1:0] rdcnt   = '0;
   logic [SIZEBITS-1:0] fifocnt = '0;

   logic [SIZEBITS-1:0] wrcnt_next;
   logic                full_wire;
   logic                empty_wire;

   assign wrcnt_next = wrcnt + 1'd1;
   assign full_wire  = (rdcnt == wrcnt_next);
   assign empty_wire = (rdcnt == wrcnt);

   always_ff @(posedge clk) begin
      if (reset) begin
         wrcnt   <= '0;
         rdcnt   <= '0;
         fifocnt <= '0;
      end else begin
         if (Wr && !full_wire) begin
            if (!Rd || empty_wire)
               fifocnt <= fifocnt + 1'd1;
         end else if (Rd && !empty_wire) begin
            fifocnt <= fifocnt - 1'd1;
         end

         NearFull <= (fifocnt >= NEARFULLDISTANCE);

         if (Wr && !full_wire) begin
            memory[wrcnt] <= Din;
            wrcnt         <= wrcnt_next;
         end

         if (Rd && !empty_wire) begin
            Dout  <= memory[rdcnt];
            rdcnt <= rdcnt + 1'd1;
         end
      end
   end

   assign Full  = full_wire;
   assign Empty = empty_wire;

endmodule
