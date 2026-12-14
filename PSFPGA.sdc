derive_pll_clocks
derive_clock_uncertainty

create_generated_clock -name {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk} -source {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|vco0ph[0]} -divide_by 5 -multiply_by 1 -duty_cycle 50.00 { emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk }

set_false_path -from {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk} -to {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk}
set_false_path -from {emu|pll|pll_inst|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk} -to {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk}
set_false_path -from {FPGA_CLK1_50} -to {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk}
set_false_path -from {FPGA_CLK2_50} -to {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk}
set_false_path -from {pll_hdmi|pll_hdmi_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk} -to {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk}

set_false_path -from {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk} -to {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}
set_false_path -from {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk} -to {emu|pll|pll_inst|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk}
set_false_path -from {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk} -to {pll_hdmi|pll_hdmi_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk}
set_false_path -from {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk} -to {sysmem|fpga_interfaces|clocks_resets|h2f_user0_clk}
set_false_path -from {emu|pll2|pll2_inst|altera_pll_i|cyclonev_pll|counter[0].output_counter|divclk} -to {FPGA_CLK1_50}
# edge after each clk1x edge (sdram_spu.sv 'sample'), so these paths have two clk3x periods.
set_multicycle_path -from [get_clocks {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}] -to [get_clocks {emu|pll|pll_inst|altera_pll_i|general[2].gpll~PLL_OUTPUT_COUNTER|divclk}] -setup -end 2
set_multicycle_path -from [get_clocks {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}] -to [get_clocks {emu|pll|pll_inst|altera_pll_i|general[2].gpll~PLL_OUTPUT_COUNTER|divclk}] -hold -end 1

# arrive within ONE clk3x period, otherwise 'sample' moves from the 2nd to the 3rd clk3x edge after
# the clk1x edge and a read issued right after a write is delivered one clk3x too late (the design
# has zero margin there: ready 11 clk3x after sampling, needed 11) -> stale SPU RAM data, audio noise,
# different per compile. The clock-wide multicycle 2 above (needed for the SPU address/data/rd/wr
# captured at 'sample') was also applied to this path. Node-level exceptions override clock-level ones.
set_multicycle_path -from [get_registers {*sdram_spu:*|t1}] -to [get_registers {*sdram_spu:*|t1_d}] -setup -end 1
set_multicycle_path -from [get_registers {*sdram_spu:*|t1}] -to [get_registers {*sdram_spu:*|t1_d}] -hold -end 0

# loaded only while the AXI side is idle, i.e. while the DDR side (clk2x) is in D_IDLE and does not
# load c_addr/c_din/c_be. The hold check of these clk1x -> clk2x paths (same edge, 0.9 ns clock skew)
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
