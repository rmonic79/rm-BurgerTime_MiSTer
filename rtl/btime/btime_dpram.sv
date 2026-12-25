// SPDX-License-Identifier: GPL-3.0-or-later
/*  BurgerTime_MiSTer — true dual-port RAM (explicit altsyncram, standard MiSTer template).
    Written because Quartus 17.0 fails to infer block RAM from templates with two always
    blocks (read-during-write and asynchronous-read styles) and expands them into about
    150k combinational nodes. altsyncram BIDIR_DUAL_PORT always maps to M10K.
    UNREGISTERED outputs: one clock of latency, as the templates it replaces.
*/

// NW = number of words actually instantiated (default 2**AW). For memories whose size is
// not a power of two (e.g. 48K on AW = 16): altsyncram accepts any numwords and Quartus
// allocates only the M10K blocks needed.
module btime_dpram #(parameter DW=8, AW=10, NW=2**AW) (
	input               clk,
	// Port A
	input               cen_a,
	input  [AW-1:0]     addr_a,
	input  [DW-1:0]     d_a,
	input               we_a,
	output [DW-1:0]     q_a,
	// Port B
	input               cen_b,
	input  [AW-1:0]     addr_b,
	input  [DW-1:0]     d_b,
	input               we_b,
	output [DW-1:0]     q_b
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
	.numwords_a                    (NW),
	.numwords_b                    (NW),
	.operation_mode                ("BIDIR_DUAL_PORT"),
	.outdata_aclr_a                ("NONE"),
	.outdata_aclr_b                ("NONE"),
	.outdata_reg_a                 ("UNREGISTERED"),
	.outdata_reg_b                 ("UNREGISTERED"),
	.power_up_uninitialized        ("FALSE"),
	.read_during_write_mode_port_a ("NEW_DATA_NO_NBE_READ"),
	.read_during_write_mode_port_b ("NEW_DATA_NO_NBE_READ"),
	// CROSSED ports (the CPU writes on A while the renderer reads on B): without this
	// parameter the data read in the collision cycle is UNDEFINED on M10K.
	// OLD_DATA = the reader sees the previous value, as a real SRAM does.
	.read_during_write_mode_mixed_ports ("OLD_DATA"),
	.widthad_a                     (AW),
	.widthad_b                     (AW),
	.width_a                       (DW),
	.width_b                       (DW),
	.width_byteena_a               (1),
	.width_byteena_b               (1),
	.wrcontrol_wraddress_reg_b     ("CLOCK1")
) ram (
	.clock0         (clk),
	.clock1         (clk),
	.clocken0       (cen_a),
	.clocken1       (cen_b),
	.address_a      (addr_a),
	.address_b      (addr_b),
	.data_a         (d_a),
	.data_b         (d_b),
	.wren_a         (we_a),
	.wren_b         (we_b),
	.q_a            (q_a),
	.q_b            (q_b),
	.aclr0          (1'b0),
	.aclr1          (1'b0),
	.addressstall_a (1'b0),
	.addressstall_b (1'b0),
	.byteena_a      (1'b1),
	.byteena_b      (1'b1),
	.clocken2       (1'b1),
	.clocken3       (1'b1),
	.eccstatus      (),
	.rden_a         (1'b1),
	.rden_b         (1'b1)
);

endmodule
