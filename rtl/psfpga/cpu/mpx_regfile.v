//-----------------------------------------------------------------
//                          MPX Core
//                            V0.1
//                   github.com/ultraembedded
//                       Copyright 2020
//
//                   admin@ultra-embedded.com
//
//                     License: Apache 2.0
//-----------------------------------------------------------------
// Copyright 2020 Ultra-Embedded.com
// 
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// 
//     http://www.apache.org/licenses/LICENSE-2.0
// 
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//-----------------------------------------------------------------
module mpx_regfile
//-----------------------------------------------------------------
// Params
//-----------------------------------------------------------------
#(
     parameter SUPPORT_REGFILE_XILINX = 0
)
//-----------------------------------------------------------------
// Ports
//-----------------------------------------------------------------
(
    // Inputs
     input           clk_i
    ,input           rst_i
    ,input  [  4:0]  rd0_i
    ,input  [ 31:0]  rd0_value_i
    ,input  [  4:0]  ra0_i
    ,input  [  4:0]  rb0_i

    // Outputs
    ,output [ 31:0]  ra0_value_o
    ,output [ 31:0]  rb0_value_o
);

//-----------------------------------------------------------------
// Xilinx specific register file
//-----------------------------------------------------------------
generate
if (SUPPORT_REGFILE_XILINX)
begin: REGFILE_XILINX_SINGLE

    mpx_xilinx_2r1w
    u_reg
    (
        // Inputs
         .clk_i(clk_i)
        ,.rst_i(rst_i)
        ,.rd0_i(rd0_i)
        ,.rd0_value_i(rd0_value_i)
        ,.ra_i(ra0_i)
        ,.rb_i(rb0_i)

        // Outputs
        ,.ra_value_o(ra0_value_o)
        ,.rb_value_o(rb0_value_o)
    );
end
//-----------------------------------------------------------------
// Register file in MLAB: one copy per read port
//-----------------------------------------------------------------
else
begin: REGFILE
    (* ramstyle = "MLAB, no_rw_check" *) reg [31:0] ra_mem [0:31];
    (* ramstyle = "MLAB, no_rw_check" *) reg [31:0] rb_mem [0:31];

    // Reset writes 0 to all registers, one per clock (reset is much longer than 32 clocks).
    // Register 0 is never written afterwards, so it reads as 0.
    reg  [ 4:0] clr_q = 5'd0;
    wire        we_w = rst_i || (rd0_i != 5'd0);
    wire [ 4:0] wa_w = rst_i ? clr_q : rd0_i;
    wire [31:0] wd_w = rst_i ? 32'd0 : rd0_value_i;

    // The last write, for a read in the next clock (the MLAB is not read while it is being written)
    reg  [ 4:0] last_q   = 5'd0;
    reg  [31:0] last_d_q = 32'd0;

    always @ (posedge clk_i)
    begin
        if (rst_i) clr_q <= clr_q + 5'd1;
        last_q   <= wa_w;
        last_d_q <= we_w ? wd_w : 32'd0;
    end

    always @ (posedge clk_i) if (we_w) ra_mem[wa_w] <= wd_w;
    always @ (posedge clk_i) if (we_w) rb_mem[wa_w] <= wd_w;

    assign ra0_value_o = (ra0_i == last_q) ? last_d_q : ra_mem[ra0_i];
    assign rb0_value_o = (rb0_i == last_q) ? last_d_q : rb_mem[rb0_i];

    `ifdef verilator
    function [31:0] get_register; /*verilator public*/
        input [4:0] r;
        get_register = (r == last_q) ? last_d_q : ra_mem[r];
    endfunction
    `endif
end
endgenerate

endmodule
