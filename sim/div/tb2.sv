module tb(input clk);
  reg [31:0] seed = 1;
  reg signed [31:0] num; reg signed [21:0] den;
  wire [31:0] q;
  divider_xil #(.Width(32), .Regs(32'h04104081)) d(.clk(clk), .numerator(num), .denominator({{10{den[21]}},den}), .quotient(q));
  // reference = Laxer's verilator model
  reg signed [31:0] num1,num2,num3,num4,num5; reg signed [21:0] den1,den2,den3,den4,den5;
  always @(posedge clk) begin num5<=num4; den5<=den4; num4<=num3; den4<=den3; num3<=num2; den3<=den2; num2<=num1; den2<=den1; num1<=num; den1<=den; end
  wire signed [31:0] divisor = {{10{den5[21]}},den5};
  wire signed [31:0] ref_q = (divisor==0) ? 0 : num5 / divisor;
  integer cyc = 0, errs = 0, dz=0;
  always @(posedge clk) begin
    seed <= seed * 1103515245 + 12345;
    num <= $signed({seed[30:0], seed[0]}) >>> (seed[3:0]);
    den <= (seed[13:8] == 0) ? 22'd0 : $signed(seed[27:6]) >>> seed[7:4];
    cyc <= cyc + 1;
    if (cyc > 20) begin if (divisor==0) dz=dz+1; else if (q != ref_q) errs = errs + 1; end
    if (cyc == 300000) begin $display("errors=%0d (div by zero cases skipped=%0d)", errs, dz); $finish; end
  end
endmodule
