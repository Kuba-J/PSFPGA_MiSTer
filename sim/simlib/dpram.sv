// Behavioral simulation model of dpram / dpram_dif (rtl/psf/dpram.sv uses altsyncram).

module dpram #(
   parameter int addr_width = 8,
   parameter int data_width = 8
)(
   input  logic                  clock_a,
   input  logic                  clken_a,
   input  logic [addr_width-1:0] address_a,
   input  logic [data_width-1:0] data_a,
   input  logic                  wren_a,
   output logic [data_width-1:0] q_a,

   input  logic                  clock_b,
   input  logic                  clken_b,
   input  logic [addr_width-1:0] address_b,
   input  logic [data_width-1:0] data_b,
   input  logic                  wren_b,
   output logic [data_width-1:0] q_b
);

   logic [data_width-1:0] ram [0:2**addr_width-1];
   initial for (int i = 0; i < 2**addr_width; i++) ram[i] = '0;

   always @(posedge clock_a) begin
      if (clken_a) begin
         if (wren_a) begin
            ram[address_a] <= data_a;
            q_a            <= data_a;
         end else begin
            q_a            <= ram[address_a];
         end
      end
   end

   always @(posedge clock_b) begin
      if (clken_b) begin
         if (wren_b) begin
            ram[address_b] <= data_b;
            q_b            <= data_b;
         end else begin
            q_b            <= ram[address_b];
         end
      end
   end

endmodule


module dpram_dif #(
   parameter int addr_width_a = 8,
   parameter int data_width_a = 8,
   parameter int addr_width_b = 8,
   parameter int data_width_b = 8
)(
   input  logic                    clock_a,
   input  logic [addr_width_a-1:0] address_a,
   input  logic [data_width_a-1:0] data_a,
   input  logic                    clken_a,
   input  logic                    wren_a,
   output logic [data_width_a-1:0] q_a,
   input  logic                    cs_a,

   input  logic                    clock_b,
   input  logic [addr_width_b-1:0] address_b,
   input  logic [data_width_b-1:0] data_b,
   input  logic                    clken_b,
   input  logic                    wren_b,
   output logic [data_width_b-1:0] q_b,
   input  logic                    cs_b
);

   // storage in units of the narrower port
   localparam int NW     = (data_width_a < data_width_b) ? data_width_a : data_width_b;
   localparam int AW     = (data_width_a < data_width_b) ? addr_width_a : addr_width_b;
   localparam int RATIOA = data_width_a / NW;
   localparam int RATIOB = data_width_b / NW;

   logic [NW-1:0] ram [0:2**AW-1];
   initial for (int i = 0; i < 2**AW; i++) ram[i] = '0;

   logic [data_width_a-1:0] q0;
   logic [data_width_b-1:0] q1;

   assign q_a = cs_a ? q0 : '1;
   assign q_b = cs_b ? q1 : '1;

   always @(posedge clock_a) begin
      if (clken_a) begin
         for (int i = 0; i < RATIOA; i++) begin
            if (wren_a && cs_a) begin
               ram[address_a * RATIOA + i] <= data_a[i*NW +: NW];
               q0[i*NW +: NW]              <= data_a[i*NW +: NW];
            end else begin
               q0[i*NW +: NW]              <= ram[address_a * RATIOA + i];
            end
         end
      end
   end

   always @(posedge clock_b) begin
      if (clken_b) begin
         for (int i = 0; i < RATIOB; i++) begin
            if (wren_b && cs_b) begin
               ram[address_b * RATIOB + i] <= data_b[i*NW +: NW];
               q1[i*NW +: NW]              <= data_b[i*NW +: NW];
            end else begin
               q1[i*NW +: NW]              <= ram[address_b * RATIOB + i];
            end
         end
      end
   end

endmodule
