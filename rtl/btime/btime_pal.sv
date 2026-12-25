// SPDX-License-Identifier: GPL-3.0-or-later
/*  BurgerTime_MiSTer — colour of one palette byte, in the format of the board.
    Author: Umberto Parisi (rmonic79)

    Board reference: reference/btime.cpp.
      mode 0: palette RAM of btime (palette_device BGR_233_inverted): bits 0-2 red, 3-5 green,
              6-7 blue, all inverted, levels by bit replication;
      mode 1: colour PROM of btime_palette (cookrace): bits 0-2 red, 3-5 green, 6-7 blue;
      mode 2: colour PROM of lnc_palette (Lock'n'Chase family): bits 7-5 red, 4-2 green, 1-0 blue.
    PROM levels: 3 bits 0x21 / 0x47 / 0x97 (lowest bit first), 2 bits 0x52 / 0xAD.
*/

module btime_pal (
	input        [1:0] mode,
	input        [7:0] b,
	output reg  [23:0] rgb
);

function automatic [7:0] w3(input b0, input b1, input b2);
	w3 = (b0 ? 8'h21 : 8'h00) + (b1 ? 8'h47 : 8'h00) + (b2 ? 8'h97 : 8'h00);
endfunction

function automatic [7:0] w2(input b0, input b1);
	w2 = (b0 ? 8'h52 : 8'h00) + (b1 ? 8'hAD : 8'h00);
endfunction

wire [7:0] n = ~b;

always @(*) begin
	case (mode)
		2'd1:    rgb = {w3(b[0], b[1], b[2]), w3(b[3], b[4], b[5]), w2(b[6], b[7])};
		2'd2:    rgb = {w3(b[7], b[6], b[5]), w3(b[4], b[3], b[2]), w2(b[1], b[0])};
		default: rgb = {{n[2:0], n[2:0], n[2:1]}, {n[5:3], n[5:3], n[5:4]}, {4{n[7:6]}}};
	endcase
end

endmodule
