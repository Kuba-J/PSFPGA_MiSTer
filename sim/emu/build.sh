set -e
R=/home/claude/psf_mister/rtl; S=/home/claude/psf_mister/sys
F=$(bash /home/claude/tools/psf_files.sh)
V="$R/mister/ddr_arb.sv $R/mister/axi256_ddr.sv $R/mister/axi256_vram_fast.sv $R/mister/psx_pad_emu.sv $R/mister/psx_memcard.sv $R/mister/psf_dummies.sv $R/mister/psf_mdec_laxer.sv $R/mister/psf_spu_laxer.sv $R/mister/sdram_spu.sv /home/claude/psf_mister/sim/simlib/sdram_model.sv $R/mister/psf_core.sv $R/mister/hps_ext.v $R/psf/pGPU.sv /home/claude/psf_mister/sim/simlib/dpram.sv $R/psf/SyncFifo.sv $R/psf/SyncFifoFallThrough.sv $R/psf/psf_dma.sv $R/psf/cd_xa_zigzag.sv $R/psf/cd_xa.sv $R/psf/cd_top.sv $R/psf/gpu_videoout_async.sv $R/psf/gpu_videoout.sv $R/mister/psf_bus_seq.sv $R/mister/psf_cdrom.sv $R/mister/psf_video.sv"
verilator -DPSF_FULL -DSIM_SDRAM_MODEL --cc --exe --build -j 8 -O2 --x-assign fast --x-initial fast --noassert \
  -Wno-fatal -Wno-lint -Wno-style -Wno-MULTIDRIVEN -Wno-UNOPTFLAT -Wno-COMBDLY -Wno-BLKANDNBLK \
  -I/home/claude/psf_mister -I../lint -I$R/laxer/gte -I$R/laxer/gpu -I$R/laxer/mdec -I$R/laxer/spu -I$R/psfpga/cpu -I$R/psfpga/periph \
  --top-module emu_tb stubs_emu.sv /home/claude/psf_mister/PSFPGA.sv $S/video_freak.sv $S/math.sv $S/gamma_corr.sv $F $V tb_emu.cpp -o vemu \
  -CFLAGS "-O1" 2>&1 | grep -E "%Error|error:" | head -30
