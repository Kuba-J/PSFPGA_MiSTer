module pll(input refclk, input rst, output outclk_0, output outclk_1, output outclk_2, output locked);
assign outclk_0=refclk; assign outclk_1=refclk; assign outclk_2=refclk; assign locked=1; endmodule
module pll2(input refclk, input rst, output outclk_0, input [63:0] reconfig_to_pll, output [63:0] reconfig_from_pll);
assign outclk_0=refclk; assign reconfig_from_pll=0; endmodule
module pll_cfg(input mgmt_clk, input mgmt_reset, output mgmt_waitrequest, input mgmt_read, output [31:0] mgmt_readdata, input mgmt_write, input [5:0] mgmt_address, input [31:0] mgmt_writedata, output [63:0] reconfig_to_pll, input [63:0] reconfig_from_pll);
assign mgmt_waitrequest=0; assign mgmt_readdata=0; assign reconfig_to_pll=0; endmodule
