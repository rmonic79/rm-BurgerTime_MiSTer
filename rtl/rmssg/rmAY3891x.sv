// This file is part of rmYamahaSSG_PSG, a Yamaha YM2149 / AY-3-8910 sound generator in SystemVerilog.
// Copyright (c) 2026 Umberto Parisi (rmonic79)
//
// rmYamahaSSG_PSG is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
// License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any
// later version. It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the
// implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for
// more details: LICENSE in the root of the repository, or <https://www.gnu.org/licenses/>.
//
// A commercial license, for use without the obligations of the GPL (for example in closed-source products), is
// available from the author, who can also be contacted for other licensing needs.

// rmAY3891x - the General Instrument AY-3-8910, AY-3-8912 and AY-3-8913 as members of rmYM2149 (docs/04-ay-3-891x.md).
// The generator is rmYM2149 with the parameter bits of the family (ENV16, LVL16, NO_SEL) and, per member, the I/O ports
// the package has: two on the AY-3-8910, port A only on the AY-3-8912, none on the AY-3-8913. Nothing else is added.
//
// Bus as an arcade or computer host has it after its own BDIR / BC1 decoding and address latch: `addr` is the register
// (0..15), a write is `wr` high for one clock with `din`, at any clock; it is held here and reaches the generator at
// the first clock enable after that clock (a second write before that clock enable replaces the first). `dout` is the
// register addressed by `addr`, at every clock.
// Outputs: `lvl_a/b/c` the level of each channel (0..15: the 16 levels of the D/A converter; 0 also when the mixer is
// low), `a/b/c` its voltage on 10 bits (level n > 0: 1023 x 2^(-(15 - n) / 2), 3 dB per level, PROVISIONAL), `sound`
// their sum, `sample` one pulse every 8 clock enables. Every output changes on a clock enable only.
// Save state: words 0..14 are those of rmYM2149 (docs/02-save-state.md); word 15 is the write held here
// (bit 12 pending, bits 11-8 register, bits 7-0 data). Registered read, as in rmYM2149.
/* verilator lint_off DECLFILENAME */   // one file for the family: the generic wrapper and the three members
module rmAY3891x #(parameter bit NO_IOA = 0, parameter bit NO_IOB = 0) (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        clk_en,
    input  logic [3:0]  addr,
    input  logic        wr,
    input  logic [7:0]  din,
    output logic [7:0]  dout,
    output logic [11:0] sound,
    output logic [9:0]  a, b, c,
    output logic [3:0]  lvl_a, lvl_b, lvl_c,
    output logic        sample,
    input  logic [7:0]  ioa_in,
    output logic [7:0]  ioa_out,
    output logic        ioa_oe,
    input  logic [7:0]  iob_in,
    output logic [7:0]  iob_out,
    output logic        iob_oe,
    input  logic [3:0]  ss_addr,
    input  logic [31:0] ss_wdata,
    input  logic        ss_we,
    output logic [31:0] ss_rdata
);
    // the write of the host, held until the clock enable that takes it
    logic       w_pend; logic [3:0] w_a; logic [7:0] w_d;
    always_ff @(posedge clk)
        if (!rst_n) begin w_pend <= 1'b0; w_a <= '0; w_d <= '0; end
        else if (ss_we && ss_addr == 4'd15) begin w_pend <= ss_wdata[12]; w_a <= ss_wdata[11:8]; w_d <= ss_wdata[7:0]; end
        else if (wr) begin w_pend <= 1'b1; w_a <= addr; w_d <= din; end
        else if (clk_en) w_pend <= 1'b0;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [4:0]  g_a, g_b, g_c;            // bit 0 says only "level above 0"
    /* verilator lint_on UNUSEDSIGNAL */
    logic [31:0] ss_chip;
    logic        ss15_q; logic [12:0] ss15_d;
    always_ff @(posedge clk) begin ss15_q <= (ss_addr == 4'd15); ss15_d <= {w_pend, w_a, w_d}; end
    assign ss_rdata = ss15_q ? {19'd0, ss15_d} : ss_chip;
    rmYM2149 #(.STANDALONE(1'b1), .ENV16(1'b1), .LVL16(1'b1), .NO_SEL(1'b1), .NO_IOA(NO_IOA), .NO_IOB(NO_IOB)) u_psg (
        .clk(clk), .rst_n(rst_n), .clk_en(clk_en),
        .bus_en(1'b0), .reg_en(1'b0), .pend_en(1'b0), .pend_clr(1'b0), .pend_ok(1'b0), .pend_addr_v(1'b0), .pend_addr(4'd0),
        .pend_keep(1'b0), .pend_ld(1'b0),
        .addr(w_pend ? w_a : addr), .cs_n(~w_pend), .wr_n(~w_pend), .din(w_d), .sel(1'b1), .unit(2'd1),
        .dout(dout), .sound(sound), .a(a), .b(b), .c(c), .lvl_a(g_a), .lvl_b(g_b), .lvl_c(g_c), .sample(sample),
        .ioa_in(ioa_in), .ioa_out(ioa_out), .ioa_oe(ioa_oe), .iob_in(iob_in), .iob_out(iob_out), .iob_oe(iob_oe),
        .ss_addr(ss_addr), .ss_wdata(ss_wdata), .ss_we(ss_we & (ss_addr != 4'd15)), .ss_rdata(ss_chip));
    // level n of the 16-level converter: the step of the generator is 0 or 2n + 1
    assign lvl_a = g_a[4:1]; assign lvl_b = g_b[4:1]; assign lvl_c = g_c[4:1];
endmodule

// AY-3-8910: two I/O ports
module rmAY38910 (
    input  logic clk, input logic rst_n, input logic clk_en, input logic [3:0] addr, input logic wr, input logic [7:0] din,
    output logic [7:0] dout, output logic [11:0] sound, output logic [9:0] a, b, c, output logic [3:0] lvl_a, lvl_b, lvl_c,
    output logic sample,
    input  logic [7:0] ioa_in, output logic [7:0] ioa_out, output logic ioa_oe,
    input  logic [7:0] iob_in, output logic [7:0] iob_out, output logic iob_oe,
    input  logic [3:0] ss_addr, input logic [31:0] ss_wdata, input logic ss_we, output logic [31:0] ss_rdata
);
    rmAY3891x #(.NO_IOA(1'b0), .NO_IOB(1'b0)) u (.*);
endmodule

// AY-3-8912: port A only
module rmAY38912 (
    input  logic clk, input logic rst_n, input logic clk_en, input logic [3:0] addr, input logic wr, input logic [7:0] din,
    output logic [7:0] dout, output logic [11:0] sound, output logic [9:0] a, b, c, output logic [3:0] lvl_a, lvl_b, lvl_c,
    output logic sample,
    input  logic [7:0] ioa_in, output logic [7:0] ioa_out, output logic ioa_oe,
    input  logic [3:0] ss_addr, input logic [31:0] ss_wdata, input logic ss_we, output logic [31:0] ss_rdata
);
    /* verilator lint_off PINCONNECTEMPTY */
    rmAY3891x #(.NO_IOA(1'b0), .NO_IOB(1'b1)) u (.iob_in(8'hFF), .iob_out(), .iob_oe(), .*);
    /* verilator lint_on PINCONNECTEMPTY */
endmodule

// AY-3-8913: no I/O port
module rmAY38913 (
    input  logic clk, input logic rst_n, input logic clk_en, input logic [3:0] addr, input logic wr, input logic [7:0] din,
    output logic [7:0] dout, output logic [11:0] sound, output logic [9:0] a, b, c, output logic [3:0] lvl_a, lvl_b, lvl_c,
    output logic sample,
    input  logic [3:0] ss_addr, input logic [31:0] ss_wdata, input logic ss_we, output logic [31:0] ss_rdata
);
    /* verilator lint_off PINCONNECTEMPTY */
    rmAY3891x #(.NO_IOA(1'b1), .NO_IOB(1'b1)) u (.ioa_in(8'hFF), .ioa_out(), .ioa_oe(), .iob_in(8'hFF), .iob_out(), .iob_oe(), .*);
    /* verilator lint_on PINCONNECTEMPTY */
endmodule
