// Verilog rewrite of PSX_MiSTer rtl/dpram.vhd (Robert Peip, GPLv2).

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

   altsyncram #(
      .address_reg_b                 ("CLOCK1"),
      .clock_enable_input_a          ("NORMAL"),
      .clock_enable_input_b          ("NORMAL"),
      .clock_enable_output_a         ("BYPASS"),
      .clock_enable_output_b         ("BYPASS"),
      .indata_reg_b                  ("CLOCK1"),
      .intended_device_family        ("Cyclone V"),
      .lpm_type                      ("altsyncram"),
      .numwords_a                    (2**addr_width),
      .numwords_b                    (2**addr_width),
      .operation_mode                ("BIDIR_DUAL_PORT"),
      .outdata_aclr_a                ("NONE"),
      .outdata_aclr_b                ("NONE"),
      .outdata_reg_a                 ("UNREGISTERED"),
      .outdata_reg_b                 ("UNREGISTERED"),
      .power_up_uninitialized        ("FALSE"),
      .read_during_write_mode_port_a ("NEW_DATA_NO_NBE_READ"),
      .read_during_write_mode_port_b ("NEW_DATA_NO_NBE_READ"),
      .widthad_a                     (addr_width),
      .widthad_b                     (addr_width),
      .width_a                       (data_width),
      .width_b                       (data_width),
      .width_byteena_a               (1),
      .width_byteena_b               (1),
      .wrcontrol_wraddress_reg_b     ("CLOCK1")
   ) altsyncram_component (
      .address_a (address_a),
      .address_b (address_b),
      .clock0    (clock_a),
      .clock1    (clock_b),
      .clocken0  (clken_a),
      .clocken1  (clken_b),
      .data_a    (data_a),
      .data_b    (data_b),
      .wren_a    (wren_a),
      .wren_b    (wren_b),
      .q_a       (q_a),
      .q_b       (q_b)
   );

endmodule


// Dual port Block RAM different parameters on ports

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

   logic [data_width_a-1:0] q0;
   logic [data_width_b-1:0] q1;
   logic                    wren_a_comb;
   logic                    wren_b_comb;

   assign q_a = cs_a ? q0 : {data_width_a{1'b1}};
   assign q_b = cs_b ? q1 : {data_width_b{1'b1}};

   assign wren_a_comb = wren_a & cs_a;
   assign wren_b_comb = wren_b & cs_b;

   altsyncram #(
      .address_reg_b                 ("CLOCK1"),
      .clock_enable_input_a          ("NORMAL"),
      .clock_enable_input_b          ("NORMAL"),
      .clock_enable_output_a         ("BYPASS"),
      .clock_enable_output_b         ("BYPASS"),
      .indata_reg_b                  ("CLOCK1"),
      .intended_device_family        ("Cyclone V"),
      .lpm_type                      ("altsyncram"),
      .numwords_a                    (2**addr_width_a),
      .numwords_b                    (2**addr_width_b),
      .operation_mode                ("BIDIR_DUAL_PORT"),
      .outdata_aclr_a                ("NONE"),
      .outdata_aclr_b                ("NONE"),
      .outdata_reg_a                 ("UNREGISTERED"),
      .outdata_reg_b                 ("UNREGISTERED"),
      .power_up_uninitialized        ("FALSE"),
      .read_during_write_mode_port_a ("NEW_DATA_NO_NBE_READ"),
      .read_during_write_mode_port_b ("NEW_DATA_NO_NBE_READ"),
      .widthad_a                     (addr_width_a),
      .widthad_b                     (addr_width_b),
      .width_a                       (data_width_a),
      .width_b                       (data_width_b),
      .width_byteena_a               (1),
      .width_byteena_b               (1),
      .wrcontrol_wraddress_reg_b     ("CLOCK1")
   ) altsyncram_component (
      .address_a (address_a),
      .address_b (address_b),
      .clock0    (clock_a),
      .clock1    (clock_b),
      .clocken0  (clken_a),
      .clocken1  (clken_b),
      .data_a    (data_a),
      .data_b    (data_b),
      .wren_a    (wren_a_comb),
      .wren_b    (wren_b_comb),
      .q_a       (q0),
      .q_b       (q1)
   );

endmodule
