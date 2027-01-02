# PSFPGA timing constraints
# Author: Kuba-J

derive_pll_clocks
derive_clock_uncertainty

set sys_pll  {emu|pll|pll_inst|altera_pll_i|general}
set vid_cnt  {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter}
set hdmi_clk {pll_hdmi|pll_hdmi_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk}
set clk1x    "${sys_pll}\[0\].gpll~PLL_OUTPUT_COUNTER|divclk"
set clk2x    "${sys_pll}\[1\].gpll~PLL_OUTPUT_COUNTER|divclk"
set clk3x    "${sys_pll}\[2\].gpll~PLL_OUTPUT_COUNTER|divclk"
set clkvid   "${vid_cnt}|divclk"

create_generated_clock -name $clkvid -source "${vid_cnt}|vco0ph\[0\]" -divide_by 5 -multiply_by 1 -duty_cycle 50.00 $clkvid

# The video clock is asynchronous to everything else, crossings are synchronized in the logic.
foreach c [list $clk1x $clk2x FPGA_CLK1_50 FPGA_CLK2_50 $hdmi_clk] {
	set_false_path -from $c -to $clkvid
}
foreach c [list $clk1x $clk2x $hdmi_clk {sysmem|fpga_interfaces|clocks_resets|h2f_user0_clk} FPGA_CLK1_50] {
	set_false_path -from $clkvid -to $c
}

# clk1x -> clk3x: registers are used at the second clk3x edge after the clk1x edge,
# so these paths have two clk3x periods.
set_multicycle_path -from [get_clocks $clk1x] -to [get_clocks $clk3x] -setup -end 2
set_multicycle_path -from [get_clocks $clk1x] -to [get_clocks $clk3x] -hold -end 1

# sdram_spu.sv: t1 (clk1x toggle) -> t1_d (clk3x) must arrive within one clk3x period, otherwise 'sample' moves from the 2nd to the 3rd clk3x edge after
# the clk1x edge and a read issued right after a write is delivered one clk3x too late (the design
# has zero margin there: ready 11 clk3x after sampling, needed 11) -> stale SPU RAM data, audio noise,
# different per compile. The clock-wide multicycle 2 above (needed for the SPU address/data/rd/wr
# captured at 'sample') was also applied to this path. Node-level exceptions override clock-level ones.
set_multicycle_path -from [get_registers {*sdram_spu:*|t1}] -to [get_registers {*sdram_spu:*|t1_d}] -setup -end 1
set_multicycle_path -from [get_registers {*sdram_spu:*|t1}] -to [get_registers {*sdram_spu:*|t1_d}] -hold -end 0

# axi256_ddr: cmd_* is loaded only while the AXI side is idle, i.e. while the DDR side (clk2x) is in D_IDLE and does not
# load c_addr/c_din/c_be. The hold check of these clk1x -> clk2x paths (same edge, 0.9 ns clock skew) does not apply.
set_false_path -hold -from [get_registers {*axi256_ddr:u_axi_main|cmd_*}] -to [get_registers {*axi256_ddr:u_axi_main|c_*}]
# GPU and its VRAM adapter now share clk2x. Do not mask their hold checks.


# sdram_spu.sv. t1 (clk1x toggle) -> t1_d (clk3x) must arrive within ONE clk3x period so that 'sample'
# is always the 2nd clk3x edge after a clk1x edge (where the clk1x request registers are used directly,
# covered by the clk1x -> clk3x multicycle 2 above). Node-level exceptions override clock-level ones.
set_multicycle_path -from [get_registers {*axi32_sdram:*|t1}] -to [get_registers {*axi32_sdram:*|t1_d}] -setup -end 1
set_multicycle_path -from [get_registers {*axi32_sdram:*|t1}] -to [get_registers {*axi32_sdram:*|t1_d}] -hold -end 0

# sdram_shared.sv (main RAM + SPU sound RAM in one SDRAM module): same phase detector.
set_multicycle_path -from [get_registers {*sdram_shared:*|t1}] -to [get_registers {*sdram_shared:*|t1_d}] -setup -end 1
set_multicycle_path -from [get_registers {*sdram_shared:*|t1}] -to [get_registers {*sdram_shared:*|t1_d}] -hold -end 0
