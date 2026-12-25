// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (c) Umberto Parisi (rmonic79). GPL v3 or later.
//
// pause_text.sv — text renderer for the pause overlay, from block RAM.
//
// Draws a layer of characters (8x8 font) on a rectangular area of the screen
// (W_CHARS x H_CHARS characters), reading a block RAM loaded from a file (.mem).
//
// Modes:
//   SCROLL_EN = 0: static text, the RAM holds exactly W_CHARS x H_CHARS characters.
//   SCROLL_EN = 1: text scrolling vertically from bottom to top, the RAM holds
//                  W_CHARS x MSG_ROWS characters (MSG_ROWS can be larger than H_CHARS).
//                  Speed: 1 pixel every SCROLL_PERIOD frames.
//
// Output: pixel_on = 1 when the pixel of the character at (render_x, render_y) is lit;
//         the caller applies its own palette.
//
// Block RAM:
//   font_rom: 1024 bytes = 1 M10K (the same FONT_FILE for every instance)
//   msg_rom:  W_CHARS x MSG_ROWS words (1 M10K below about 4 KB)

module pause_text #(
	parameter        W_CHARS      = 41,           // width of the area in characters (8 pixels each)
	parameter        H_CHARS      = 18,           // height of the visible area in characters
	parameter        MSG_ROWS     = 18,           // rows in the buffer (>= H_CHARS)
	parameter [9:0]  ORIGIN_X     = 10'd16,       // x of the top-left corner
	parameter [8:0]  ORIGIN_Y     = 9'd40,        // y of the top-left corner
	parameter        SCROLL_EN    = 0,            // 0 = static, 1 = vertical scroll
	parameter        SCROLL_PERIOD = 3,           // 1 pixel every N frames (with SCROLL_EN = 1)
	parameter        FONT_FILE    = "logo/font_darius.hex",
	parameter        MSG_FILE     = "logo/links.mem"
) (
	input  wire        clk,
	input  wire        active,        // overlay on (pause & ~clean)
	input  wire        vblank_pulse,  // one clock per frame, for the scroll tick

	input  wire [9:0]  render_x,
	input  wire [8:0]  render_y,

	output reg         pixel_on,      // 1 = lit pixel of the character
	output reg  [1:0]  pixel_tier     // colour tier (0..3) of the current pixel
);

localparam W_PX = W_CHARS * 8;
localparam H_PX = H_CHARS * 8;

// =====================================================================
// Scroll counter: vertical pixel offset (0..MSG_ROWS*8-1, wrapping)
// =====================================================================
localparam MSG_PX = MSG_ROWS * 8;
localparam SCRPOSW = $clog2(MSG_PX + 1);

reg [SCRPOSW-1:0] scrpos;
reg [3:0]         scr_div;

always @(posedge clk) begin
	if (!active) begin
		scrpos  <= '0;
		scr_div <= 4'd0;
	end else if (SCROLL_EN && vblank_pulse) begin
		if (scr_div == SCROLL_PERIOD - 1) begin
			scr_div <= 4'd0;
			if (scrpos == MSG_PX - 1)
				scrpos <= '0;
			else
				scrpos <= scrpos + 1'b1;
		end else begin
			scr_div <= scr_div + 4'd1;
		end
	end
end

// =====================================================================
// One pixel of read-ahead on render_x, to align the block RAM pipeline
// =====================================================================
wire [9:0] x_ahead = render_x + 10'd1;

// In-bounds check (on the pixel ahead)
wire in_area_ahead = active &&
	(x_ahead   >= ORIGIN_X) && (x_ahead   < ORIGIN_X + W_PX) &&
	(render_y  >= ORIGIN_Y) && (render_y  < ORIGIN_Y + H_PX);

// Pixel relative to the area (0..W_PX-1, 0..H_PX-1)
wire [9:0] dx = x_ahead - ORIGIN_X;
wire [9:0] dy_rel = {1'b0, render_y} - {1'b0, ORIGIN_Y};

// Effective y (with the scroll wrap)
// SCROLL_EN = 1: dy_eff = (dy_rel + scrpos) mod MSG_PX
// SCROLL_EN = 0: dy_eff = dy_rel (always inside the H_CHARS x 8 buffer)
// The sum has ONE MORE BIT: it reaches H_PX-1 + MSG_PX-1, and with MSG_ROWS = 53
// (MSG_PX 424, 9 bits) it went past 511 and wrapped at 512 instead of MSG_PX:
// in the last part of the cycle the lower part of the window jumped by 11 rows.
wire [SCRPOSW:0]   dy_sum   = {1'b0, dy_rel[SCRPOSW-1:0]} + {1'b0, scrpos};
wire [SCRPOSW-1:0] dy_wrap  = (dy_sum >= MSG_PX) ? (dy_sum - MSG_PX) : dy_sum[SCRPOSW-1:0];
wire [SCRPOSW-1:0] dy_eff   = SCROLL_EN ? dy_wrap : dy_rel[SCRPOSW-1:0];

// Char column / pixel column (within char)
wire [$clog2(W_CHARS+1)-1:0] char_col = dx[$clog2(W_CHARS*8+1)-1:3];
wire [2:0]                    pix_col = dx[2:0];

// Char row / pixel row (within char)
wire [$clog2(MSG_ROWS+1)-1:0] char_row = dy_eff[SCRPOSW-1:3];
wire [2:0]                    pix_row = dy_eff[2:0];

// =====================================================================
// MSG ROM: W_CHARS x MSG_ROWS words, 9 bits per character (2-bit tier + 7-bit ASCII)
// =====================================================================
localparam MSG_DEPTH = W_CHARS * MSG_ROWS;
localparam MSG_AW    = $clog2(MSG_DEPTH);

(* ramstyle = "M10K" *) reg [8:0] msg_rom [0:MSG_DEPTH-1];
initial $readmemh(MSG_FILE, msg_rom);

wire [MSG_AW-1:0] msg_addr = char_row * W_CHARS + char_col;
reg  [8:0] msg_q;
always @(posedge clk) msg_q <= msg_rom[msg_addr];

wire [1:0] msg_tier  = msg_q[8:7];
wire [6:0] msg_ascii = msg_q[6:0];

// =====================================================================
// FONT ROM: 1024 bytes = 128 characters x 8 rows
// The same contents for every instance (shared init file).
// =====================================================================
(* ramstyle = "M10K" *) reg [7:0] font_rom [0:1023];
initial $readmemh(FONT_FILE, font_rom);

// pix_row is delayed by one clock to line up with msg_q
reg [2:0] pix_row_d;
reg [2:0] pix_col_d;
reg       in_area_d;
always @(posedge clk) begin
	pix_row_d <= pix_row;
	pix_col_d <= pix_col;
	in_area_d <= in_area_ahead;
end

wire [9:0] font_addr = {msg_ascii, pix_row_d};
reg  [7:0] font_row;
reg  [1:0] tier_d;
always @(posedge clk) begin
	font_row <= font_rom[font_addr];
	tier_d   <= msg_tier;
end

// pix_col is delayed by two clocks in all (msg_q -> font_addr -> font_row)
reg [2:0] pix_col_dd;
reg       in_area_dd;
reg [1:0] tier_dd;
always @(posedge clk) begin
	pix_col_dd <= pix_col_d;
	in_area_dd <= in_area_d;
	tier_dd    <= tier_d;
end

// Output: bit pix_col_dd of the current font_row, gated by in_area
always @(posedge clk) begin
	pixel_on   <= in_area_dd && font_row[7 - pix_col_dd];
	pixel_tier <= tier_dd;
end

endmodule
