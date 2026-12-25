// SPDX-License-Identifier: GPL-3.0-or-later
/*  BurgerTime_MiSTer — video: line renderer (characters, background, sprites), palette, and the
    column renderer of CRT Rotate (btime_video_rot) next to it.
    Author: Umberto Parisi (rmonic79)

    Board reference: reference/btime.cpp (screen_update_btime, draw_chars, draw_background,
    draw_sprites, gfx_btime). Coordinates are those of that bitmap: the screen is 384 x 272 at
    6 MHz, visible x 8..247, y 8..247 (docs/btime_memory_map.md §3). The raster (hcnt, vcnt) comes
    from Template.sv; the pixel (hcnt, vcnt) is presented while hcnt holds it and taken by the
    ce_pix that closes it.

    Line renderer: at the start of line V the line V+1 is drawn into one half of a double line
    buffer (about 470 clocks of the 3072 of a line at 48 MHz), while line V is read from the other.
      1. characters and background, one pixel per clock, 4-stage pipeline;
      2. the 8 sprites in order 0..7, so a later sprite covers an earlier one.
    Flip: characters and background are the mirror of the 256 x 256 space, (X,Y) -> (255-X,255-Y),
    and the background page moves by one (tilemap start 0 instead of 1). Sprites follow the
    formulas of draw_sprites literally (their Y is not a plain mirror: 2 lines of difference).

    With rot_en the memories go to btime_video_rot and the output is its pixel.

    Flip Screen of the core (core_flip): an exact 180-degree turn of the final picture, not the
    game's flip (whose sprites are not a plain mirror). The line renderer draws content line
    255-Y on display line Y and writes pixel x at 255-x; the visible window 8..247 maps onto
    itself. With CRT Rotate the turn is CCW <-> CW, done in Template.sv on rot_ccw.
*/

module btime_video (
	input              clk,
	input              reset,

	// raster of the game (Template.sv)
	input        [8:0] hcnt,
	input        [8:0] vcnt,
	input              hblank,
	input              vblank,

	// CRT Rotate (Template.sv): output pixel and blanks of the turned raster
	input              rot_en,
	input              rot_ccw,
	input        [7:0] rot_px,
	input              rot_hblank,
	input              rot_vblank,

	// Flip Screen of the core (MRA DIP, latched at the end of the frame in Template.sv): the
	// whole picture turned by 180 degrees, (X,Y) -> (255-X,255-Y), on top of the game's flip
	input              core_flip,

	// video of the board (btime_top, docs/btime_driver_boards.md §3)
	input        [1:0] pal_mode,       // format of the palette bytes (btime_pal)
	input              spr_yadj,       // sprite top line 240 - Y - yadj ...
	input              spr_fadj,       // ... with flip Y + 2 fadj - yadj
	input              bg8,            // cookrace: background of 8 x 8 tiles from the background RAM
	input        [7:0] bgr_q,          // background RAM, at bgr_addr, same latency as vram_q
	output       [9:0] bgr_addr,
	input              bnj,            // bnj: background bitmap 512 x 256 from the background RAM, char priority
	input              spr_g3,         // sprites from gfx3 (tisland, zoar: gfx_zoar), else from gfx1
	input              bg16,           // tisland: 16-page map (4 KB), 4004 bit 3 = map address bit 11
	input              bg_pen8,        // background pens 8-15 (btime, cookrace) or 0-7 (gfx_zoar)
	input        [7:0] bgscroll,       // background fine scroll (tisland 4005, bnj_scroll[1])
	input              fg_pen8,        // characters and sprites on pens 8-15 (zoar), else 0-7
	input              zoar,           // zoar: background on = bgctl bit 2, tile map from zscr, 2 sprite tables
	input       [31:0] zscr,           // zoar: the 4 bytes of the background tile map (zoar_scrollram)
	input              sprm,           // disco: sprites from the sprite RAM (i*4: attribute, code, Y, X)
	input      [255:0] sprram,

	// control registers of the board
	input              flip,
	input        [7:0] bgctl,          // write at 4004: bit 4 background on, bit 2 and bits 1-0 page
	input      [127:0] palette,        // 16 x 8 bit, raw bytes as written by the CPU

	// OSD layers
	input              layer_chr_en,
	input              layer_bg_en,
	input              layer_spr_en,

	// memories (1 clock latency)
	output       [9:0] vram_addr,
	input        [7:0] vram_q,
	input        [7:0] cram_q,
	output      [12:0] gfx1_addr,
	input        [7:0] gfx1_q0,        // plane 0 (bit 0 of the pen), region 0x0000
	input        [7:0] gfx1_q1,        // plane 1, region 0x2000
	input        [7:0] gfx1_q2,        // plane 2, region 0x4000
	input        [7:0] gfx3_q0,        // gfx3 (sprites of gfx_zoar), read at gfx1_addr
	input        [7:0] gfx3_q1,
	input        [7:0] gfx3_q2,
	output      [11:0] gfx2_addr,
	input        [7:0] gfx2_q0,
	input        [7:0] gfx2_q1,
	input        [7:0] gfx2_q2,
	output      [11:0] bgmap_addr,
	input        [7:0] bgmap_q,

	output      [23:0] rgb
);

// =========================================================================
// Line buffer: 2 x 256 pens of 4 bits
// =========================================================================
reg        lb_we;
reg  [8:0] lb_waddr;
reg  [3:0] lb_wdata;
wire [3:0] lb_q;

btime_dpram #(.DW(4), .AW(9)) u_linebuf (
	.clk(clk),
	.cen_a(1'b1), .addr_a(lb_waddr), .d_a(lb_wdata), .we_a(lb_we), .q_a(),
	.cen_b(1'b1), .addr_b({vcnt[0], hcnt[7:0]}), .d_b(4'd0), .we_b(1'b0), .q_b(lb_q)
);

// palette, in the format of the board
wire [23:0] pal_rgb;
btime_pal u_pal (.mode(pal_mode), .b(palette[lb_q*8 +: 8]), .rgb(pal_rgb));

reg [23:0] n_rgb;
always @(posedge clk)
	n_rgb <= (hblank | vblank) ? 24'd0 : pal_rgb;

// =========================================================================
// Line renderer
// =========================================================================
reg [8:0] hcnt_d;
always @(posedge clk) hcnt_d <= hcnt;
wire line_start = (hcnt == 9'd0) && (hcnt_d != 9'd0);       // first clock of line vcnt
wire [8:0] next_line = (vcnt == 9'd271) ? 9'd0 : vcnt + 9'd1;
// content line shown on display line next_line: with core_flip line Y shows line 255-Y, and the
// pixels are written mirrored (x -> 255-x); the half of the buffer stays the display parity
wire [7:0] cline = core_flip ? ~next_line[7:0] : next_line[7:0];

localparam [3:0] S_IDLE = 4'd0, S_TILE = 4'd1, S_SA = 4'd2, S_SCALC = 4'd3,
                 S_SG = 4'd4, S_SD = 4'd5;
reg  [3:0] st = S_IDLE;

reg  [7:0] ry;          // line being drawn (screen Y, 0..255)
reg        rbuf;        // half of the line buffer
reg  [7:0] ym;          // Y of characters/background (mirrored with flip)
reg        rflip;
reg        rcf;         // core_flip of the line being drawn
reg        bg_on;
reg  [3:0] page;
reg  [7:0] rscr;        // background fine scroll of the line
reg  [1:0] rcrs;        // coarse scroll of the line (bgctl bits 1-0)
reg [31:0] rzs;         // zoar tile map of the line
reg  [8:0] rbx;         // bnj: offset from screen x to the background bitmap x (scroll, flip)
reg [255:0] prio;       // bnj: pixels of the line held by a high-priority character (code bit 7 = 0)
reg        c7_3, c7_4;  // bnj: code bit 7 of the character in stage 3, 4

reg  [9:0] n_vram_addr;
reg [12:0] n_gfx1_addr;
reg [11:0] n_gfx2_addr;
reg [11:0] n_bgmap_addr;
reg  [9:0] n_bgr_addr;

// --- characters and background ---
reg  [8:0] tx;          // 0..255, 256 = feeding done
// stage 1-2: VRAM, CRAM and map read; stage 3-4: graphics read; write at the end of stage 4
reg        v1, v2, v3, v4;
reg  [7:0] x1, x2, x3, x4, xm1, xm2, xm3, xm4, xb1, xb2, xb3, xb4;   // xb: background plane, see qx0

wire [7:0] tx8 = tx[7:0];
wire [7:0] xm0 = rflip ? ~tx8 : tx8;
// position in the background plane (draw_background): 254 - x + fine scroll + 256 x coarse scroll, on
// 10 bits with sign (-1..509); low 8 bits = tile column, half and pixel; qoff = page step -1, 0 or +1.
// x = 255, visible on the 256-wide boards (zoar), gives fine - 1, the previous page when the fine scroll
// is 0: computed as 255 - (x + 1) on 8 bits it wrapped to the other end of the plane (a column of the
// wrong tiles at the right edge, at x = 0 with flip)
wire [9:0] qx0  = {2'b00, rscr} + 10'd254 - {2'b00, xm0};
wire [1:0] qoff = qx0[9] ? 2'b11 : {1'b0, qx0[8]};
// zoar: the page is the byte of the tile map at (coarse + step) mod 4 (draw_background, tmap[i & 3])
wire [1:0] zidx = rcrs + qoff;
wire [3:0] zpg  = rzs[{zidx, 3'b000} +: 4];
// bnj (screen_update_bnj): bitmap x = screen x + rbx; tile column 31 - X/16 (flip X/16), tile pixel
// X mod 16 (flip mirrored); tile row and line from ry (flip mirrored); RAM offset {col4, row3, col3-0,
// row2-0}; tile code 32 + 16*row3 + (byte >> 4); gfx2 byte {code, 3 - px/4, py} in both halves
wire [8:0] bjx  = {1'b0, tx8} + rbx;
wire [4:0] bjc  = rflip ? bjx[8:4] : ~bjx[8:4];
wire [3:0] bjp  = rflip ? ~bjx[3:0] : bjx[3:0];
wire [3:0] bjr  = rflip ? ~ry[7:4] : ry[7:4];
wire [3:0] bjy  = rflip ? ~ry[3:0] : ry[3:0];
wire [1:0] bjk  = xb4[1:0];                          // pixel inside the nibble, stage 4

wire [2:0] cpix = {gfx1_q2[~xm4[2:0]], gfx1_q1[~xm4[2:0]], gfx1_q0[~xm4[2:0]]} &
                  {3{layer_chr_en}};
// background pixel: 16 x 16 tiles on xb (btime), or 8 x 8 tiles on the character grid (cookrace)
wire [2:0] bsel = bg8 ? ~xm4[2:0] : xb4[2:0];
wire [2:0] bpix = bnj ? {gfx2_q1[{1'b0, ~bjk}], gfx2_q0[{1'b1, ~bjk}], gfx2_q0[{1'b0, ~bjk}]}
                     : {gfx2_q2[bsel], gfx2_q1[bsel], gfx2_q0[bsel]};
wire [3:0] tpen = (bg_on && layer_bg_en) ? ((cpix != 3'd0) ? {fg_pen8, cpix} : {bg_pen8, bpix})
                                          : {fg_pen8, cpix};

// --- sprites ---
reg  [3:0] si;          // sprite index (zoar: 0-7 table at column 1F, 8-15 table at column 00)
reg  [2:0] sk;          // step inside a phase
reg  [7:0] s_attr, s_code, s_y, s_x;
reg  [8:0] sx;          // signed X of the left column
reg  [3:0] sr;          // source row
reg        sfx;
reg  [7:0] gl0, gl1, gl2, gr0, gr1, gr2;   // left half (columns 0-7), right half (8-15)
reg  [3:0] sc;          // column 0..15

wire [7:0] s_top  = rflip ? (s_y + {6'd0, spr_fadj, 1'b0} - {7'd0, spr_yadj})
                          : (8'd240 - s_y - {7'd0, spr_yadj});
wire [7:0] s_ry   = ry - s_top;
wire       s_hit  = s_attr[0] && (s_ry[7:4] == 4'd0);
wire       s_fy   = rflip ? ~s_attr[1] : s_attr[1];
wire       s_fx   = rflip ? ~s_attr[2] : s_attr[2];
wire [8:0] s_x0   = rflip ? {1'b0, s_x} : (9'd240 - {1'b0, s_x});

wire [3:0] scs    = sfx ? ~sc : sc;            // source column
wire [2:0] sbit   = ~scs[2:0];
wire [2:0] spix   = scs[3] ? {gr2[sbit], gr1[sbit], gr0[sbit]}
                           : {gl2[sbit], gl1[sbit], gl0[sbit]};
wire [8:0] spx    = sx + {5'd0, sc};
wire [4:0] scol   = (zoar && !si[3]) ? 5'h1F : 5'h00;    // column of the sprite table
wire [3:0] slast  = zoar ? 4'd15 : 4'd7;

always @(posedge clk) begin
	lb_we <= 1'b0;

	if (reset) begin
		st <= S_IDLE;
		{v1, v2, v3, v4} <= 4'd0;
	end else begin
		// pipeline of characters/background (fed in S_TILE)
		v1 <= (st == S_TILE) && !tx[8];
		v2 <= v1;  v3 <= v2;  v4 <= v3;
		x1 <= tx8;  xm1 <= xm0;  xb1 <= bnj ? {4'd0, bjp} : qx0[7:0];
		x2 <= x1;   xm2 <= xm1;  xb2 <= xb1;
		x3 <= x2;   xm3 <= xm2;  xb3 <= xb2;
		x4 <= x3;   xm4 <= xm3;  xb4 <= xb3;

		if (v2) begin
			n_gfx1_addr <= {cram_q[1:0], vram_q, ym[2:0]};
			n_gfx2_addr <= bnj ? {1'b1, bjr[3], bgr_q[7:4], ~xb2[3:2], bjy}
			             : bg8 ? {1'b0, bgr_q, ym[2:0]} : {1'b0, bgmap_q[5:0], xb2[3], ym[3:0]};
			c7_3 <= vram_q[7];
		end
		if (v3) begin
			c7_4 <= c7_3;
		end
		if (v4) begin
			prio[x4] <= bnj && bg_on && (cpix != 3'd0) && !c7_4;
			lb_we    <= 1'b1;
			lb_waddr <= {rbuf, rcf ? ~x4 : x4};
			lb_wdata <= tpen;
		end

		case (st)
			S_IDLE: if (line_start && !next_line[8] && !rot_en) begin
				ry    <= cline;
				rbuf  <= next_line[0];
				rflip <= flip;
				rcf   <= core_flip;
				ym    <= flip ? ~cline : cline;
				bg_on <= zoar ? bgctl[2] : bnj ? (bgctl != 8'd0) : (bgctl[4] | bg8);
				// page base: btime +1 (flip +0); tisland +0 (flip +3), docs/btime_driver_boards.md section 5
				page  <= {bg16 & bgctl[3], bgctl[2], bgctl[1:0] + (flip ? {bg16, bg16} : {1'b0, ~bg16})};
				rscr  <= bgscroll;
				rcrs  <= bgctl[1:0];
				rbx   <= flip ? (9'd1 + {1'b0, bgscroll} - {bgctl[1], 8'd0}) : (9'd256 + {bgctl[1], 8'd0} - {1'b0, bgscroll});
				rzs   <= zscr;
				tx    <= 9'd0;
				st    <= S_TILE;
			end

			S_TILE: begin
				if (!tx[8]) begin
					n_vram_addr  <= {~xm0[7:3], ym[7:3]};
					n_bgr_addr   <= bnj ? {1'b0, bjc[4], bjr[3], bjc[3:0], bjr[2:0]} : {~xm0[7:3], ym[7:3]};
					n_bgmap_addr <= zoar ? {zpg, qx0[7:4], ym[7:4]}
					                     : {page[3], page[2], page[1:0] + qoff, qx0[7:4], ym[7:4]};
					tx           <= tx + 9'd1;
				end else if (!v1 && !v2 && !v3 && !v4) begin
					si <= 4'd0;
					sk <= 3'd0;
					st <= layer_spr_en ? S_SA : S_IDLE;
				end
			end

			// sprite i: attribute, code, Y, X at i*0x80 + k*0x20
			S_SA: begin
				sk <= sk + 3'd1;
				if (sk < 3'd4) n_vram_addr <= {si[2:0], sk[1:0], scol};
				case (sk)
					3'd2: s_attr <= sprm ? sprram[{si[2:0], 2'd0, 3'd0} +: 8] : vram_q;
					3'd3: s_code <= sprm ? sprram[{si[2:0], 2'd1, 3'd0} +: 8] : vram_q;
					3'd4: s_y    <= sprm ? sprram[{si[2:0], 2'd2, 3'd0} +: 8] : vram_q;
					3'd5: begin s_x <= sprm ? sprram[{si[2:0], 2'd3, 3'd0} +: 8] : vram_q; st <= S_SCALC; end
					default: ;
				endcase
			end

			S_SCALC: begin
				sx  <= s_x0;
				sr  <= s_fy ? ~s_ry[3:0] : s_ry[3:0];
				sfx <= s_fx;
				sk  <= 3'd0;
				if (s_hit) st <= S_SG;
				else if (si == slast) st <= S_IDLE;
				else begin si <= si + 4'd1; st <= S_SA; end
			end

			// left half = bytes 16+row, right half = bytes row
			S_SG: begin
				sk <= sk + 3'd1;
				case (sk)
					3'd0: n_gfx1_addr <= {s_code, 1'b1, sr};
					3'd1: n_gfx1_addr <= {s_code, 1'b0, sr};
					3'd2: begin gl0 <= spr_g3 ? gfx3_q0 : gfx1_q0; gl1 <= spr_g3 ? gfx3_q1 : gfx1_q1;
					            gl2 <= spr_g3 ? gfx3_q2 : gfx1_q2; end
					3'd3: begin gr0 <= spr_g3 ? gfx3_q0 : gfx1_q0; gr1 <= spr_g3 ? gfx3_q1 : gfx1_q1;
					            gr2 <= spr_g3 ? gfx3_q2 : gfx1_q2;
					            sc <= 4'd0; st <= S_SD; end
					default: ;
				endcase
			end

			S_SD: begin
				if (spix != 3'd0 && !spx[8] && !(bnj && prio[spx[7:0]])) begin
					lb_we    <= 1'b1;
					lb_waddr <= {rbuf, rcf ? ~spx[7:0] : spx[7:0]};
					lb_wdata <= {fg_pen8, spix};
				end
				sc <= sc + 4'd1;
				if (sc == 4'd15) begin
					sk <= 3'd0;
					if (si == slast) st <= S_IDLE;
					else begin si <= si + 4'd1; st <= S_SA; end
				end
			end

			default: st <= S_IDLE;
		endcase
	end
end

// =========================================================================
// Column renderer (CRT Rotate) and the switch between the two
// =========================================================================
wire  [9:0] r_vram_addr;
wire [12:0] r_gfx1_addr;
wire [11:0] r_gfx2_addr;
wire  [9:0] r_bgr_addr;
wire [11:0] r_bgmap_addr;
wire [23:0] r_rgb;

btime_video_rot u_rot (
	.clk(clk), .reset(reset),
	.hcnt(hcnt), .vcnt(vcnt), .rot_px(rot_px), .o_hblank(rot_hblank), .o_vblank(rot_vblank),
	.ccw(rot_ccw),
	.flip(flip), .bgctl(bgctl), .palette(palette),
	.spr_g3(spr_g3), .bg16(bg16), .bg_pen8(bg_pen8), .bgscroll(bgscroll),
	.fg_pen8(fg_pen8), .zoar(zoar), .zscr(zscr), .sprm(sprm), .sprram(sprram),
	.bnj(bnj), .bgr_addr(r_bgr_addr),
	.gfx3_q0(gfx3_q0), .gfx3_q1(gfx3_q1), .gfx3_q2(gfx3_q2),
	.pal_mode(pal_mode), .spr_yadj(spr_yadj), .spr_fadj(spr_fadj), .bg8(bg8), .bgr_q(bgr_q),
	.layer_chr_en(layer_chr_en), .layer_bg_en(layer_bg_en), .layer_spr_en(layer_spr_en),
	.vram_addr(r_vram_addr), .vram_q(vram_q), .cram_q(cram_q),
	.gfx1_addr(r_gfx1_addr), .gfx1_q0(gfx1_q0), .gfx1_q1(gfx1_q1), .gfx1_q2(gfx1_q2),
	.gfx2_addr(r_gfx2_addr), .gfx2_q0(gfx2_q0), .gfx2_q1(gfx2_q1), .gfx2_q2(gfx2_q2),
	.bgmap_addr(r_bgmap_addr), .bgmap_q(bgmap_q),
	.rgb(r_rgb)
);

assign vram_addr  = rot_en ? r_vram_addr  : n_vram_addr;
assign gfx1_addr  = rot_en ? r_gfx1_addr  : n_gfx1_addr;
assign gfx2_addr  = rot_en ? r_gfx2_addr  : n_gfx2_addr;
assign bgmap_addr = rot_en ? r_bgmap_addr : n_bgmap_addr;
assign bgr_addr   = rot_en ? r_bgr_addr   : n_bgr_addr;
assign rgb        = rot_en ? r_rgb        : n_rgb;

endmodule
