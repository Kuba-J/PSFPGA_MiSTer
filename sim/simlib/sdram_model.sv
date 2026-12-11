// Behavioural SDRAM (x16, 4 banks) for simulation of sdram_spu.sv. Zero-delay, clocked on the
// SDRAM clock (= inverted clk3x). CAS latency 2, burst length 1.
// Checks tRCD (>= 2 clocks), tRC (>= 6 clocks, ACT->ACT same bank), tRFC and commands to an
// active bank, and prints a message on any violation.
module sdram_model
#(parameter ROWBITS = 7)
(
	input             clk,          // SDRAM clock
	input       [2:0] cmd,          // {nRAS, nCAS, nWE}
	input       [1:0] ba,
	input      [12:0] a,
	input      [15:0] dq_in,
	output reg [15:0] dq_out,
	output reg        dq_oe
);
localparam [2:0] NOP = 3'b111, ACT = 3'b011, RD = 3'b101, WR = 3'b100, PRE = 3'b010, REF = 3'b001, LMR = 3'b000;

reg [15:0] mem [0:(1<<(ROWBITS+11))-1];
reg  [ROWBITS-1:0] row  [0:3];
reg        open [0:3];
integer    t_act[0:3];
integer    t_ref = -100;
integer    now = 0;
integer    errors = 0;
reg  [1:0] rd_pipe = 0;
reg [15:0] rd_data [0:1];
integer i;
initial begin
	for (i = 0; i < 4; i = i + 1) begin open[i] = 0; t_act[i] = -100; end
	dq_oe = 0;
end

always @(posedge clk) begin
	now = now + 1;
	// read pipeline (CL2)
	dq_oe   <= rd_pipe[1];
	if (rd_pipe[1]) dq_out <= rd_data[1];
	rd_pipe    <= {rd_pipe[0], 1'b0};
	rd_data[1] <= rd_data[0];

	case (cmd)
		ACT: begin
			if (now - t_act[ba] < 6) begin errors = errors + 1; if (errors < 20) $display("SDRAM: tRC violation bank %0d (%0d)", ba, now - t_act[ba]); end
			if (now - t_ref < 7) begin errors = errors + 1; if (errors < 20) $display("SDRAM: tRFC violation"); end
			row[ba]   <= a[ROWBITS-1:0];
			open[ba]  <= 1'b1;
			t_act[ba] = now;
		end
		RD, WR: begin
			if (now - t_act[ba] < 2) begin errors = errors + 1; if (errors < 20) $display("SDRAM: tRCD violation"); end
			if (!open[ba]) begin errors = errors + 1; if (errors < 20) $display("SDRAM: access to closed bank %0d", ba); end
			if (cmd == RD) begin
				rd_data[0] <= mem[{row[ba], ba, a[8:0]}];
				rd_pipe[0] <= 1'b1;
			end else begin
				if (!a[11]) mem[{row[ba], ba, a[8:0]}][7:0]  <= dq_in[7:0];
				if (!a[12]) mem[{row[ba], ba, a[8:0]}][15:8] <= dq_in[15:8];
			end
			if (a[10]) open[ba] <= 1'b0;
		end
		PRE: begin
			if (a[10]) for (i = 0; i < 4; i = i + 1) open[i] <= 1'b0; else open[ba] <= 1'b0;
		end
		REF: begin
			for (i = 0; i < 4; i = i + 1) if (open[i]) begin errors = errors + 1; if (errors < 20) $display("SDRAM: refresh with open bank"); end
			t_ref = now;
		end
		default: ;
	endcase
end
endmodule

// simulation stub of the Altera DDIO output used for SDRAM_CLK
module altddio_out #(parameter extend_oe_disable="OFF", intended_device_family="", invert_output="OFF",
	lpm_hint="", lpm_type="", oe_reg="", power_up_high="OFF", width=1)
(
	input [width-1:0] datain_h, datain_l, input outclock, output [width-1:0] dataout,
	input aclr, aset, oe, outclocken, sclr, sset
);
assign dataout = outclock ? datain_h : datain_l;
endmodule
