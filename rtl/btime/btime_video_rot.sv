// SPDX-License-Identifier: GPL-3.0-or-later
/*  BurgerTime_MiSTer — CRT Rotate: the game drawn already turned by 90 degrees, one game COLUMN
    per CRT line, at 15 kHz, without a frame buffer.
    Author: Umberto Parisi (rmonic79)

    Same technique as rmTSamurai (MiSTer_Discovery_Docs doc 22): all the graphics are in BRAM,
    so a second renderer can compute the picture by columns instead of rows.

    OUTPUT RASTER (generated in Template.sv). Same lines as the game (272, one every 3072 clk at
    48 MHz: 15.625 kHz, 57.44 Hz) and same VSync; the pixel is written at 8 MHz (6 clk), 512 per
    line, so the output line restarts on the same clock as the game line (crt_adjust_sys reads it
    at 7 clk in sys_top, for the 15:16 shape). Visible 240 x 240:
      - output lines vcnt 8..247 (the same window as the normal mode) = game columns;
      - output pixels rot_px 0..239 = game rows 8..247.

    COORDINATES. (x, y) = pixel of the normal screen of the game (x column, y row, visible
    8..247), (L, P) = line and pixel of the CRT (L = vcnt - 8, P = rot_px).
        anticlockwise (CCW, upright for this ROT270 game):  x = 247 - L,  y = 8 + P
        clockwise     (CW):                                 x = L + 8,    y = 247 - P
    CCW is CW turned by 180 degrees. The column to prepare and the read index:
        cx = ccw ? 247 - L : L + 8          cy = ccw ? 8 + P : 247 - P
    The flip of the board is NOT folded into this (unlike rmTSamurai): on Burger Time the
    sprites are not a plain 180-degree mirror under flip (2 lines of difference, draw_sprites),
    so each column is computed with the same formulas as the row renderer, flip included, and
    the rotated picture is exactly the transposed normal picture.

    HOW IT WORKS. The output line vcnt + 1 is prepared during line vcnt, into one bank of a
    column buffer (256 pens of 4 bits, indexed by the game row), while the other bank is shown.
    Reads go in a queue: one address per clock, the data comes two clocks later, and the queue
    carries where the pixel goes and which bit to take. Passes, in drawing order:
      background  16 tiles x (3 steps for the map byte + 16 graphics reads)      = 304
      characters  30 tiles x (3 steps for code and colour + 8 reads)             = 330
      sprites      8 x (6 steps for the four bytes + 16 reads)                   = 176
    about 820 clocks of the 3072 of a line. The background writes every row of the column
    (its pen, or 0 when it is off), so the buffer needs no clearing; characters and sprites
    write only non-zero pixels, and a later sprite covers an earlier one, as in MAME.
*/

module btime_video_rot (
	input             clk,
	input             reset,

	// raster
	input       [8:0] hcnt,          // only for the start of the line
	input       [8:0] vcnt,
	input       [7:0] rot_px,        // output pixel inside the window, 0..239
	input             o_hblank,
	input             o_vblank,
	input             ccw,

	// board registers
	input             flip,
	input       [7:0] bgctl,
	input     [127:0] palette,

	// video of the board (btime_top, docs/btime_driver_boards.md §3)
	input       [1:0] pal_mode,
	input             spr_yadj,
	input             spr_fadj,
	input             bg8,           // cookrace: 32 tiles of 8 x 8 from the background RAM
	input       [7:0] bgr_q,         // background RAM, read at bgr_addr (same latency as vram_q)
	output reg  [9:0] bgr_addr,
	input             bnj,           // bnj: background bitmap from the background RAM, char priority
	input             spr_g3,        // sprites from gfx3 (gfx_zoar)
	input             bg16,          // tisland: 16-page map (4 KB), 4004 bit 3 = map address bit 11
	input             bg_pen8,       // background pens 8-15, or 0-7 (gfx_zoar)
	input       [7:0] bgscroll,      // background fine scroll
	input             fg_pen8,       // characters and sprites on pens 8-15 (zoar)
	input             zoar,          // zoar: background on = bgctl bit 2, tile map from zscr, 2 sprite tables
	input      [31:0] zscr,
	input             sprm,          // disco: sprites from the sprite RAM
	input     [255:0] sprram,

	input             layer_chr_en,
	input             layer_bg_en,
	input             layer_spr_en,

	// memories (data one clock after the address reaches them)
	output reg  [9:0] vram_addr,
	input       [7:0] vram_q,
	input       [7:0] cram_q,
	output reg [12:0] gfx1_addr,
	input       [7:0] gfx1_q0, gfx1_q1, gfx1_q2,
	input       [7:0] gfx3_q0, gfx3_q1, gfx3_q2,
	output reg [11:0] gfx2_addr,
	input       [7:0] gfx2_q0, gfx2_q1, gfx2_q2,
	output reg [11:0] bgmap_addr,
	input       [7:0] bgmap_q,

	output reg [23:0] rgb
);

// =========================================================================
// Column buffer: {bank, game row}
// =========================================================================
reg        bank;                 // bank SHOWN; the other one is prepared
reg        cb_we;
reg  [8:0] cb_waddr;
reg  [3:0] cb_wdata;
wire [3:0] cb_q;
wire [7:0] ry;

btime_dpram #(.DW(4), .AW(9)) u_colbuf (
	.clk(clk),
	.cen_a(1'b1), .addr_a(cb_waddr), .d_a(cb_wdata), .we_a(cb_we), .q_a(),
	.cen_b(1'b1), .addr_b({bank, ry}), .d_b(4'd0), .we_b(1'b0), .q_b(cb_q)
);

reg [8:0] hcnt_d;
always @(posedge clk) hcnt_d <= hcnt;
wire line_start = (hcnt == 9'd0) && (hcnt_d != 9'd0);

// output line vcnt + 1 is prepared now: x = vcnt + 1 (CW) or 254 - vcnt (CCW)
wire [7:0] cx_now = ccw ? (8'd254 - vcnt[7:0]) : (vcnt[7:0] + 8'd1);

reg        p_ccw, d_ccw;         // ccw of the column prepared / shown
reg  [7:0] cx;                   // game column being prepared
reg        rflip;
reg        bg_on;                // background drawn (control register and OSD)
reg  [3:0] page;

wire [7:0] xm = rflip ? ~cx : cx;          // characters and background: mirrored with flip
reg  [7:0] rscr;                           // fine scroll of the column
// position in the background plane: 254 - x + fine scroll (+ 256 x coarse in the page), on 10 bits with
// sign (-1..509): q[7:0] = tile column, half, pixel; qoff = page step -1, 0 or +1 (x = 255 -> fine - 1,
// as in the row renderer)
wire [9:0] qw    = {2'b00, rscr} + 10'd254 - {2'b00, xm};
wire [7:0] q     = qw[7:0];
wire [1:0] qoff  = qw[9] ? 2'b11 : {1'b0, qw[8]};
wire [1:0] zidx  = rcrs + qoff;
wire [3:0] zpg   = rzs[{zidx, 3'b000} +: 4];
wire [4:0] scol  = (zoar && !si[3]) ? 5'h1F : 5'h00;
wire [3:0] slast = zoar ? 4'd15 : 4'd7;

// =========================================================================
// Read queue: p1 = the clock the memory takes the address, p2 = data ready, written
// =========================================================================
localparam [1:0] LY_BG = 2'd0, LY_CH = 2'd1, LY_SP = 2'd2;

reg       p1_v, p2_v;
reg       p1_c7, p2_c7;          // bnj: code bit 7 of the character (0 = above the sprites)
reg [1:0] p1_l, p2_l;
reg [7:0] p1_y, p2_y;            // game row = place in the buffer
reg [2:0] p1_b, p2_b;            // pixel inside the byte, 0 = bit 7

// =========================================================================
// Sequencer
// =========================================================================
localparam [3:0] S_IDLE = 4'd0,
                 S_B1 = 4'd1, S_B2 = 4'd2, S_B3 = 4'd3, S_BI = 4'd4,
                 S_C1 = 4'd5, S_C2 = 4'd6, S_C3 = 4'd7, S_CI = 4'd8,
                 S_A1 = 4'd9, S_A2 = 4'd10, S_A3 = 4'd11, S_A4 = 4'd12, S_A5 = 4'd13,
                 S_A6 = 4'd14, S_SI = 4'd15;

reg [3:0] st;
reg [4:0] t;                     // tile of the column
reg [8:0] rbx;                   // bnj: offset from game x to background bitmap x (scroll, flip)
// bnj: the column of the bitmap is fixed for the whole output line (screen_update_bnj)
wire [8:0] bjx  = {1'b0, cx} + rbx;
wire [4:0] bcol = rflip ? bjx[8:4] : ~bjx[8:4];
wire [3:0] bpx  = rflip ? ~bjx[3:0] : bjx[3:0];
wire [3:0] brow = rflip ? ~t[3:0] : t[3:0];
reg [3:0] bi;                    // read being issued
reg [5:0] b_code;
reg [7:0] b8_code;               // cookrace background tile
reg [9:0] c_code;
reg [3:0] si;                    // sprite (zoar: 0-7 table at column 1F, 8-15 at column 00)
reg [1:0] rcrs;                  // coarse scroll of the column
reg [31:0] rzs;                  // zoar tile map of the column
reg [7:0] s_attr, s_code, s_y;
reg [7:0] s_sy;
reg [3:0] s_sc;
reg       s_fy;

// background: tile row j = t[3:0], tile column and pixel from q
wire [7:0] b_ym   = {t[3:0], bi};                 // row inside the 256 of the page
// characters: tile row t (1..30), pixel column xm[2:0]
wire [7:0] c_ym   = {t, bi[2:0]};
// sprites: the four bytes at i*0x80 + k*0x20 of the video RAM
wire [7:0] s_xb   = sprm ? sprram[{si[2:0], 2'd3, 3'd0} +: 8] : vram_q;      // X byte
wire [8:0] s_sx   = rflip ? {1'b0, s_xb} : (9'd240 - {1'b0, s_xb});
wire [9:0] s_dx   = {2'b00, cx} - {s_sx[8], s_sx};    // column inside the sprite
wire       s_hit  = s_attr[0] && !s_dx[9] && (s_dx[8:4] == 5'd0);
wire       s_fx   = rflip ^ s_attr[2];
wire       s_fyw  = rflip ^ s_attr[1];
wire [7:0] s_top  = rflip ? (s_y + {6'd0, spr_fadj, 1'b0} - {7'd0, spr_yadj})
                          : (8'd240 - s_y - {7'd0, spr_yadj});
wire [3:0] s_scw  = s_fx ? ~s_dx[3:0] : s_dx[3:0];
wire [3:0] s_row  = s_fy ? ~bi : bi;

always @(posedge clk) begin
	p1_v <= 1'b0;
	p2_v <= p1_v;  p2_l <= p1_l;  p2_y <= p1_y;  p2_b <= p1_b;  p2_c7 <= p1_c7;

	if (reset) begin
		st   <= S_IDLE;
		bank <= 1'b0;
		p2_v <= 1'b0;
	end else if (line_start) begin
		bank  <= ~bank;
		d_ccw <= p_ccw;
		p_ccw <= ccw;
		cx    <= cx_now;
		rflip <= flip;
		bg_on <= (zoar ? bgctl[2] : bnj ? (bgctl != 8'd0) : (bgctl[4] | bg8)) & layer_bg_en;
		// page base: btime +1 (flip +0); tisland +0 (flip +3), docs/btime_driver_boards.md section 5
		page  <= {bg16 & bgctl[3], bgctl[2], bgctl[1:0] + (flip ? {bg16, bg16} : {1'b0, ~bg16})};
		rscr  <= bgscroll;
		rcrs  <= bgctl[1:0];
		rzs   <= zscr;
		rbx   <= flip ? (9'd1 + {1'b0, bgscroll} - {bgctl[1], 8'd0}) : (9'd256 + {bgctl[1], 8'd0} - {1'b0, bgscroll});
		t     <= 5'd0;
		st    <= S_B1;
	end else case (st)

	// ------------------------------ BACKGROUND ------------------------------
	// btime: 16 tiles of 16 x 16 from the map; cookrace (bg8): 32 tiles of 8 x 8 from the
	// background RAM, on the character grid (pixel column xm[2:0])
	S_B1: begin
		if (bnj)      bgr_addr   <= {1'b0, bcol[4], brow[3], bcol[3:0], brow[2:0]};
		else if (bg8) begin vram_addr <= {~xm[7:3], t}; bgr_addr <= {~xm[7:3], t}; end
		else     bgmap_addr <= zoar ? {zpg, q[7:4], t[3:0]}
		                        : {page[3], page[2], page[1:0] + qoff, q[7:4], t[3:0]};
		st <= S_B2;
	end
	S_B2: st <= S_B3;
	S_B3: begin
		p1_v <= 1'b1;  p1_l <= LY_BG;
		bi   <= 4'd1;
		st   <= S_BI;
		if (bnj) begin
			b8_code   <= bgr_q;
			gfx2_addr <= {1'b1, brow[3], bgr_q[7:4], ~bpx[3:2], rflip ? 4'd15 : 4'd0};
			p1_y <= {t[3:0], 4'd0};
		end else if (bg8) begin
			b8_code   <= bgr_q;
			gfx2_addr <= {1'b0, bgr_q, 3'd0};
			p1_y <= rflip ? ~{t, 3'd0} : {t, 3'd0};
			p1_b <= xm[2:0];
		end else begin
			b_code    <= bgmap_q[5:0];
			gfx2_addr <= {1'b0, bgmap_q[5:0], q[3], 4'd0};
			p1_y <= rflip ? ~{t[3:0], 4'd0} : {t[3:0], 4'd0};
			p1_b <= ~q[2:0];
		end
	end
	S_BI: begin
		p1_v <= 1'b1;  p1_l <= LY_BG;
		bi   <= bi + 4'd1;
		if (bnj) begin
			gfx2_addr <= {1'b1, brow[3], b8_code[7:4], ~bpx[3:2], rflip ? ~bi : bi};
			p1_y <= {t[3:0], bi};
			if (bi == 4'd15) begin
				if (t[3:0] == 4'd15) begin t <= 5'd1; st <= S_C1; end
				else begin t <= t + 5'd1; st <= S_B1; end
			end
		end else if (bg8) begin
			gfx2_addr <= {1'b0, b8_code, bi[2:0]};
			p1_y <= rflip ? ~{t, bi[2:0]} : {t, bi[2:0]};  p1_b <= xm[2:0];
			if (bi[2:0] == 3'd7) begin
				if (t == 5'd31) begin t <= 5'd1; st <= S_C1; end
				else begin t <= t + 5'd1; st <= S_B1; end
			end
		end else begin
			gfx2_addr <= {1'b0, b_code, q[3], bi};
			p1_y <= rflip ? ~b_ym : b_ym;  p1_b <= ~q[2:0];
			if (bi == 4'd15) begin
				if (t[3:0] == 4'd15) begin t <= 5'd1; st <= S_C1; end
				else begin t <= t + 5'd1; st <= S_B1; end
			end
		end
	end

	// ------------------------------ CHARACTERS ------------------------------
	S_C1: begin vram_addr <= {~xm[7:3], t}; st <= S_C2; end
	S_C2: st <= S_C3;
	S_C3: begin
		c_code    <= {cram_q[1:0], vram_q};
		gfx1_addr <= {cram_q[1:0], vram_q, 3'd0};
		p1_v <= 1'b1;  p1_l <= LY_CH;  p1_y <= rflip ? ~{t, 3'd0} : {t, 3'd0};  p1_c7 <= vram_q[7];
		p1_b <= xm[2:0];
		bi   <= 4'd1;
		st   <= S_CI;
	end
	S_CI: begin
		gfx1_addr <= {c_code, bi[2:0]};
		p1_v <= 1'b1;  p1_l <= LY_CH;  p1_y <= rflip ? ~c_ym : c_ym;  p1_b <= xm[2:0];  p1_c7 <= c_code[7];
		bi   <= bi + 4'd1;
		if (bi[2:0] == 3'd7) begin
			if (t == 5'd30) begin si <= 4'd0; st <= layer_spr_en ? S_A1 : S_IDLE; end
			else begin t <= t + 5'd1; st <= S_C1; end
		end
	end

	// ------------------------------ SPRITES ------------------------------
	S_A1: begin vram_addr <= {si[2:0], 2'd0, scol}; st <= S_A2; end            // attribute
	S_A2: begin vram_addr <= {si[2:0], 2'd1, scol}; st <= S_A3; end            // code
	S_A3: begin s_attr <= sprm ? sprram[{si[2:0], 2'd0, 3'd0} +: 8] : vram_q; vram_addr <= {si[2:0], 2'd2, scol}; st <= S_A4; end   // Y
	S_A4: begin s_code <= sprm ? sprram[{si[2:0], 2'd1, 3'd0} +: 8] : vram_q; vram_addr <= {si[2:0], 2'd3, scol}; st <= S_A5; end   // X
	S_A5: begin s_y    <= sprm ? sprram[{si[2:0], 2'd2, 3'd0} +: 8] : vram_q; st <= S_A6; end
	S_A6: begin
		// X has arrived: if the sprite touches the column its first row starts now
		s_sy <= s_top;
		s_sc <= s_scw;
		s_fy <= s_fyw;
		if (s_hit) begin
			gfx1_addr <= {s_code, ~s_scw[3], s_fyw ? 4'd15 : 4'd0};
			p1_v <= 1'b1;  p1_l <= LY_SP;  p1_y <= s_top;  p1_b <= s_scw[2:0];
			bi   <= 4'd1;
			st   <= S_SI;
		end else if (si == slast) st <= S_IDLE;
		else begin si <= si + 4'd1; st <= S_A1; end
	end
	S_SI: begin
		gfx1_addr <= {s_code, ~s_sc[3], s_row};
		p1_v <= 1'b1;  p1_l <= LY_SP;  p1_y <= s_sy + {4'd0, bi};  p1_b <= s_sc[2:0];
		bi   <= bi + 4'd1;
		if (bi == 4'd15) begin
			if (si == slast) st <= S_IDLE;
			else begin si <= si + 4'd1; st <= S_A1; end
		end
	end

	default: ;
	endcase
end

// =========================================================================
// Write, two clocks after the issue
// =========================================================================
wire       w_g3 = spr_g3 && (p2_l == LY_SP);
wire [7:0] w0 = (p2_l == LY_BG) ? gfx2_q0 : w_g3 ? gfx3_q0 : gfx1_q0;
wire [7:0] w1 = (p2_l == LY_BG) ? gfx2_q1 : w_g3 ? gfx3_q1 : gfx1_q1;
wire [7:0] w2 = (p2_l == LY_BG) ? gfx2_q2 : w_g3 ? gfx3_q2 : gfx1_q2;
wire [2:0] w_bit = ~p2_b;
wire [1:0] bk    = bpx[1:0];
wire [2:0] w_pix = (bnj && p2_l == LY_BG) ? {gfx2_q1[{1'b0, ~bk}], gfx2_q0[{1'b1, ~bk}], gfx2_q0[{1'b0, ~bk}]}
                                          : {w2[w_bit], w1[w_bit], w0[w_bit]};
reg [255:0] cprio;               // bnj: rows of the column held by a high-priority character

always @(posedge clk) begin
	cb_we    <= 1'b0;
	if (line_start) cprio <= 256'd0;
	cb_waddr <= {~bank, p2_y};
	if (p2_v) begin
		case (p2_l)
			LY_BG:   begin cb_we <= 1'b1; cb_wdata <= bg_on ? {bg_pen8, w_pix} : 4'd0; end
			LY_CH:   if (w_pix != 3'd0 && layer_chr_en) begin cb_we <= 1'b1; cb_wdata <= {fg_pen8, w_pix};
			                                                  if (bnj && bg_on && !p2_c7) cprio[p2_y] <= 1'b1; end
			default: if (w_pix != 3'd0 && !(bnj && cprio[p2_y])) begin cb_we <= 1'b1; cb_wdata <= {fg_pen8, w_pix}; end
		endcase
	end
end

// =========================================================================
// Show: the shown bank at the game row of the output pixel, through the palette
// =========================================================================
assign ry = d_ccw ? (8'd8 + rot_px) : (8'd247 - rot_px);

wire [23:0] pal_rgb;
btime_pal u_pal (.mode(pal_mode), .b(palette[cb_q*8 +: 8]), .rgb(pal_rgb));

always @(posedge clk)
	rgb <= (o_hblank | o_vblank) ? 24'd0 : pal_rgb;

endmodule
