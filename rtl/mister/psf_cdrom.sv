// ---------------------------------------------------------------------------------------------
// psf_cdrom : PSX_MiSTer CD-ROM controller (Robert Peip, cd_top) with the ps-fpga peripheral
//             interface. Replaces ps-fpga's RISC-V based CD-ROM so that MiSTer's HPS can stream
//             CUE/BIN/CHD images (same protocol as the official PSX core).
// License: GPLv2
// ---------------------------------------------------------------------------------------------

module psf_cdrom (
   input  logic               clk1x,
   input  logic               reset,

   input  logic        [31:0] cfg_addr_i,
   input  logic        [31:0] cfg_data_wr_i,
   input  logic               cfg_stb_i,
   input  logic               cfg_cyc_i,
   input  logic         [3:0] cfg_sel_i,
   input  logic               cfg_we_i,
   output logic        [31:0] cfg_data_rd_o,
   output logic               cfg_stall_o,
   output logic               cfg_ack_o,
   output logic               cfg_err_o,
   output logic               irq_o,
   input  logic               p2m_dma_en_i,
   input  logic        [31:0] p2m_dma_bs_i,
   output logic               p2m_dreq_o,
   output logic               p2m_valid_o,
   output logic        [31:0] p2m_data_o,
   input  logic               p2m_accept_i,

   // options
   input  logic               hasCD,
   input  logic               LIDopen,
   input  logic               fastCD,
   input  logic         [1:0] region,
   output logic         [1:0] region_out,

   // SPU link
   input  logic               spu_tick,
   output logic signed [15:0] cd_left,
   output logic signed [15:0] cd_right,

   // HPS
   output logic               cd_hps_req,
   output logic        [31:0] cd_hps_lba,
   input  logic               cd_hps_ack,
   input  logic               cd_hps_write,
   input  logic        [15:0] cd_hps_data,
   input  logic        [31:0] trackinfo_data,
   input  logic         [8:0] trackinfo_addr,
   input  logic               trackinfo_write,
   output logic               resetFromCD
);

   logic [12:0] bus_addr;
   logic  [7:0] bus_dataWrite;
   logic        bus_read;
   logic        bus_write;
   logic  [7:0] bus_dataRead;

   logic        dma_read;
   logic  [7:0] dma_readdata;
   logic        dma_readvalid;

   psf_bus_seq #(.DW(8)) ibus (
      .clk           (clk1x),
      .reset         (reset),
      .cfg_addr      (cfg_addr_i),
      .cfg_data_wr   (cfg_data_wr_i),
      .cfg_stb       (cfg_stb_i),
      .cfg_we        (cfg_we_i),
      .cfg_sel       (cfg_sel_i),
      .cfg_data_rd   (cfg_data_rd_o),
      .cfg_ack       (cfg_ack_o),
      .cfg_stall     (cfg_stall_o),
      .bus_addr      (bus_addr),
      .bus_dataWrite (bus_dataWrite),
      .bus_read      (bus_read),
      .bus_write     (bus_write),
      .bus_dataRead  (bus_dataRead)
   );
   assign cfg_err_o = 1'b0;

   cd_top icd_top (
      .clk1x          (clk1x),
      .ce             (1'b1),
      .reset          (reset),

      .INSTANTSEEK    (fastCD),
      .FORCECDSPEED   (3'b000),
      .LIMITREADSPEED (1'b0),
      .hasCD          (hasCD),
      .LIDopen        (LIDopen),
      .fastCD         (1'b0),
      .testSeek       (1'b0),
      .pauseOnCDSlow  (1'b0),
      .region         (region),
      .region_out     (region_out),

      .pauseCD        (),
      .Pause_idle_cd  (),
      .fullyIdle      (),
      .cdSlow         (),
      .error          (),
      .LBAdisplay     (),

      .irqOut         (irq_o),

      .spu_tick       (spu_tick),
      .cd_left        (cd_left),
      .cd_right       (cd_right),

      .mdec_idle      (1'b1),

      .bus_addr       (bus_addr[3:0]),
      .bus_dataWrite  (bus_dataWrite),
      .bus_read       (bus_read),
      .bus_write      (bus_write),
      .bus_dataRead   (bus_dataRead),

      .dma_read       (dma_read),
      .dma_readdata   (dma_readdata),
      .dma_readvalid  (dma_readvalid),

      .cd_hps_req     (cd_hps_req),
      .cd_hps_lba     (cd_hps_lba),
      .cd_hps_lba_sim (),
      .cd_hps_ack     (cd_hps_ack),
      .cd_hps_write   (cd_hps_write),
      .cd_hps_data    (cd_hps_data),

      .trackinfo_data  (trackinfo_data),
      .trackinfo_addr  (trackinfo_addr),
      .trackinfo_write (trackinfo_write),
      .resetFromCD     (resetFromCD),

      .SS_reset       (reset),
      .SS_DataWrite   (32'd0),
      .SS_Adr         (14'd0),
      .SS_wren        (1'b0),
      .SS_rden        (1'b0),
      .SS_DataRead    (),
      .SS_idle        ()
   );

   assign p2m_dreq_o  = 1'b1;
   assign p2m_valid_o = 1'b1;
   assign p2m_data_o  = {24'h000000, dma_readdata};
   assign dma_read    = p2m_accept_i;

endmodule
