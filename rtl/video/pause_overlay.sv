// SPDX-License-Identifier: GPL-3.0-or-later
/*  This file is part of Raiden_MiSTer.

    Raiden_MiSTer is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version.

    Raiden_MiSTer is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License
    along with Raiden_MiSTer.  If not, see <http://www.gnu.org/licenses/>.

    Author: Umberto Parisi (rmonic79)
    Version: 1.0
    Date: 2026

*/

// pause_overlay.sv — pause overlay (RGB 8 bits per component), a standalone module.
//
// Raster coordinates: render_x and render_y on 9 bits (0..511).
//
// Layout, in the game's own (upright) coordinates, on a 224-pixel-wide area:
//   - logo: 48x48 source scaled 2x = 96x96, centred
//   - SUPPORTERS header at the top, centred (10 characters x 1 row)
//   - patrons list scrolling vertically (30 characters x 24 visible rows, MSG_ROWS = 65)
//
// pause = 1: the video is dimmed and the overlay drawn on top. clean = 1 (OSD option) keeps
// only the dimmed picture.

module pause_overlay #(
	// Direction of a vertical game. 0 = ROT270: the overlay is turned 90 degrees
	// counter-clockwise. 1 = ROT90: the game is turned the other way, and the overlay
	// with it, clockwise (otherwise it comes out upside down). With ROT90 the visible
	// lines are 16..239.
	parameter ROT90 = 0
)(
	input  wire        clk,
	input  wire        pause,
	input  wire        clean,    // OSD option: no logo, no text
	input  wire        vblank,   // external vertical blanking, for the scroll tick
	input  wire        rotate_en,// 1 = the HPS rotates the frame buffer, 0 = landscape display
	                             //   (the overlay follows the game's orientation, not the screen's)
	// 1 = vertical game (TATE): overlay turned by 90 degrees.
	// 0 = horizontal game: overlay upright and centred.
	input  wire        tate,

	input  wire [8:0]  render_x_in,
	input  wire [8:0]  render_y_in,

	input  wire [7:0]  rgb_r_in,
	input  wire [7:0]  rgb_g_in,
	input  wire [7:0]  rgb_b_in,

	output wire [7:0]  rgb_r_out,
	output wire [7:0]  rgb_g_out,
	output wire [7:0]  rgb_b_out
);

// Effective overlay: pause on and clean off.
wire overlay_on = pause & ~clean;

// Coordinate transform for the orientation of the overlay.
//
// A vertical game is drawn in the game's own coordinates, so the overlay must appear upright
// with respect to the game: on a landscape screen this means turned by 90 degrees. When the
// HPS rotates the frame buffer, it rotates the whole picture, overlay included, so the same
// transform is right in both cases (measured on hardware: with rotate_en = 1 the
// counter-clockwise transform gives an upright overlay, the clockwise one an upside-down one).
//
// CCW 90: new_x = y, new_y = (W - 1) - x  (W = 256)
// CW  90: new_x = (H - 1) - y, new_y = x
wire [8:0] x_ccw = render_y_in;
wire [8:0] y_ccw = 9'd255 - render_x_in;

// HORIZONTAL GAME (tate = 0): no rotation. The content is drawn on an area 224 pixels wide
// (see LOGO_X and ORIGIN_X); on a 296-pixel-wide picture it is centred by moving x by
// (296 - 224) / 2 = 36. In height it already fits (up to 224 of 240). The x values below 36
// wrap on 9 bits beyond the areas and stay outside.
wire [8:0] x_land = render_x_in - 9'd36;

// CW 90 (ROT90): the logical x goes down with the line, the logical y is the column.
// Visible lines 16..239 -> logical x 223..0, columns 0..255 -> y 0..255.
wire [8:0] x_cw = 9'd239 - render_y_in;
wire [8:0] y_cw = render_x_in;

wire [8:0] render_x = !tate ? x_land : ROT90 ? x_cw : x_ccw;
wire [8:0] render_y = !tate ? render_y_in : ROT90 ? y_cw : y_ccw;

// Vertical blanking pulse: rising edge of the external vblank (frame boundary).
reg vblank_d;
always @(posedge clk) vblank_d <= vblank;
wire vblank_pulse = vblank & ~vblank_d;

// =====================================================================
// Logo placement: 48x48 source, scaled 2x -> 96x96, centred on the 224-pixel area.
// =====================================================================
localparam [8:0] LOGO_X    = 9'd64;   // (224 - 96) / 2 = 64
localparam [8:0] LOGO_Y    = 9'd64;   // (224 - 96) / 2 = 64
localparam [8:0] LOGO_XEND = LOGO_X + 9'd96;
localparam [8:0] LOGO_YEND = LOGO_Y + 9'd96;

// One clock of read-ahead for the block RAM
wire [8:0] x_ahead   = render_x + 9'd1;
wire [8:0] dx_screen = x_ahead - LOGO_X;
wire [8:0] dy_screen = render_y - LOGO_Y;

wire in_logo_ahead = overlay_on &&
	(x_ahead   >= LOGO_X) && (x_ahead   < LOGO_XEND) &&
	(render_y  >= LOGO_Y) && (render_y  < LOGO_YEND);

// Scale 2x: dx / 2, dy / 2
wire [5:0] dx = dx_screen[6:1];
wire [5:0] dy = dy_screen[6:1];
// addr = dy * 48 + dx = (dy << 5) + (dy << 4) + dx, at most 2303
wire [11:0] logo_addr = {1'b0, dy, 5'd0} + {2'b0, dy, 4'd0} + {6'd0, dx};

// =====================================================================
// Logo block RAM, 2304 x 2 bits, loaded from logo/logo.mem
// =====================================================================
reg [1:0] logo_rom [0:2303] /* synthesis ramstyle = "M10K" */;
initial $readmemb("logo/logo.mem", logo_rom);
reg [1:0] logo_pix;
reg       in_logo_now;
always @(posedge clk) begin
	logo_pix    <= logo_rom[logo_addr];
	in_logo_now <= in_logo_ahead;
end

// Logo palette: 0 = black, 1 = magenta, 2 = cyan, 3 = white
reg [7:0] lr, lg, lb;
always @(*) case (logo_pix)
	2'd0: {lr, lg, lb} = 24'h000000;
	2'd1: {lr, lg, lb} = 24'hFF00FF;
	2'd2: {lr, lg, lb} = 24'h00E6E4;
	2'd3: {lr, lg, lb} = 24'hFFFFFF;
endcase

// The logo is always opaque (black included).
wire logo_opaque = 1'b1;

// =====================================================================
// "SUPPORTERS" header: top, centred. 10 characters x 8 = 80 pixels.
// =====================================================================
wire       header_on;
wire [1:0] header_tier;
pause_text #(
	.W_CHARS      (10),
	.H_CHARS      (1),
	.MSG_ROWS     (1),
	.ORIGIN_X     (10'd72),    // (224 - 80) / 2 = 72
	.ORIGIN_Y     (9'd16),     // 16-pixel top margin
	.SCROLL_EN    (0),
	.FONT_FILE    ("logo/font_darius.hex"),
	.MSG_FILE     ("logo/header.mem")
) u_header (
	.clk          (clk),
	.active       (overlay_on),
	.vblank_pulse (vblank_pulse),
	.render_x     ({1'b0, render_x}),
	.render_y     (render_y),
	.pixel_on     (header_on),
	.pixel_tier   (header_tier)
);

// =====================================================================
// Patrons scroll: central area. 30 characters x 8 = 240 pixels, 24 visible rows x 8 = 192.
// MSG_ROWS = 65: the rows of logo/patrons.txt, 4 blank at the end before it starts again.
// patrons.mem = gen_msg.py patrons.txt patrons.mem 30 65. ORIGIN_Y = 32 (below the header).
// =====================================================================
wire       patron_on;
wire [1:0] patron_tier;
pause_text #(
	.W_CHARS       (30),
	.H_CHARS       (24),
	.MSG_ROWS      (65),
	.ORIGIN_X      (10'd0),     // 240 pixels on a 224-pixel area: no left margin
	.ORIGIN_Y      (9'd32),     // below the header
	.SCROLL_EN     (1),
	.SCROLL_PERIOD (3),
	.FONT_FILE     ("logo/font_darius.hex"),
	.MSG_FILE      ("logo/patrons.mem")
) u_patron (
	.clk          (clk),
	.active       (overlay_on),
	.vblank_pulse (vblank_pulse),
	.render_x     ({1'b0, render_x}),
	.render_y     (render_y),
	.pixel_on     (patron_on),
	.pixel_tier   (patron_tier)
);

// =====================================================================
// Tier palette:
//   tier 0 = white
//   tier 1 = cyan (bronze/base)
//   tier 2 = magenta (silver)
//   tier 3 = gold
// =====================================================================
function [23:0] tier_color;
	input [1:0] tier;
	begin
		case (tier)
			2'd0: tier_color = 24'hFFFFFF;
			2'd1: tier_color = 24'h00E6E4;
			2'd2: tier_color = 24'hFF00FF;
			2'd3: tier_color = 24'hFFD700;
		endcase
	end
endfunction

wire [23:0] header_rgb = 24'hFFD700;             // gold
wire [23:0] patron_rgb = tier_color(patron_tier);

// Priority: header > patrons > logo > dimmed > input
wire        text_on  = header_on | patron_on;
wire [23:0] text_rgb = header_on ? header_rgb : patron_rgb;

// =====================================================================
// Output mux
// =====================================================================
wire [7:0] dim_r = {1'b0, rgb_r_in[7:1]};
wire [7:0] dim_g = {1'b0, rgb_g_in[7:1]};
wire [7:0] dim_b = {1'b0, rgb_b_in[7:1]};

assign rgb_r_out = !overlay_on              ? rgb_r_in :
                   text_on                  ? text_rgb[23:16] :
                   in_logo_now & logo_opaque ? lr        :
                                              dim_r;
assign rgb_g_out = !overlay_on              ? rgb_g_in :
                   text_on                  ? text_rgb[15:8]  :
                   in_logo_now & logo_opaque ? lg        :
                                              dim_g;
assign rgb_b_out = !overlay_on              ? rgb_b_in :
                   text_on                  ? text_rgb[7:0]   :
                   in_logo_now & logo_opaque ? lb        :
                                              dim_b;

endmodule
