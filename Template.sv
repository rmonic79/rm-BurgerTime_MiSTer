// SPDX-License-Identifier: GPL-3.0-or-later
/*  This file is part of BurgerTime_MiSTer.
    GPL-3.
    Based on the MiSTer core Template by Sorgelig.
    Author: Umberto Parisi (rmonic79)
*/

// Burger Time (Data East 1982) — MiSTer core
// clk_sys 48 MHz. main 6502 + DECO CPU-7 opcode fetch @1.5 MHz, sound 6502 @500 kHz, 2x AY-3-8910 @1.5 MHz,
// 240x240 visible on 384x272 @6 MHz, ROT270. CPUs: rm6502. Everything in BRAM; DDRAM: HDMI
// rotation and savestate. Shell: rmTSamurai (CRT Adjust sys-side, CRT Rotate, HDMI rotate that
// never touches the analog output).

module emu
(
	input         CLK_50M,
	input         RESET,
	inout  [48:0] HPS_BUS,
	output        CLK_VIDEO,
	output        CE_PIXEL,
	output [12:0] VIDEO_ARX,
	output [12:0] VIDEO_ARY,
	output  [7:0] VGA_R,
	output  [7:0] VGA_G,
	output  [7:0] VGA_B,
	output        VGA_HS,
	output        VGA_VS,
	output        VGA_DE,
	output        VGA_F1,
	output [1:0]  VGA_SL,
	output        VGA_SCALER,
	output        VGA_DISABLE,

	// CRT Adjust (sys-side): OSD values + the TRUE VBlank, forwarded to crt_vsize /
	// crt_adjust_sys in sys_top (analog VGA branch only).
	output              CRT_ON,
	output signed [4:0] CRT_HSIZE,
	output signed [8:0] CRT_HPOS,
	output signed [5:0] CRT_VSHIFT,
	output signed [5:0] CRT_VSIZE,
	output              CRT_VSMODE,
	output              CRT_VBL,
	// base of the CRT read generator in sys_top, in SIXTEENTHS of clk per pixel
	output        [8:0] CRT_RD_BASE,
	// pixels per line of the raster that goes out (384 normal, 512 CRT Rotate)
	output        [9:0] CRT_HTOTAL,

	input  [11:0] HDMI_WIDTH,
	input  [11:0] HDMI_HEIGHT,
	output        HDMI_FREEZE,
	output        HDMI_BLACKOUT,
	output        HDMI_BOB_DEINT,

`ifdef MISTER_FB
	output        FB_EN,
	output  [4:0] FB_FORMAT,
	output [11:0] FB_WIDTH,
	output [11:0] FB_HEIGHT,
	output [31:0] FB_BASE,
	output [13:0] FB_STRIDE,
	input         FB_VBL,
	input         FB_LL,
	output        FB_FORCE_BLANK,
`ifdef MISTER_FB_PALETTE
	output        FB_PAL_CLK,
	output  [7:0] FB_PAL_ADDR,
	output [23:0] FB_PAL_DOUT,
	input  [23:0] FB_PAL_DIN,
	output        FB_PAL_WR,
`endif
`endif

	output        LED_USER,
	output  [1:0] LED_POWER,
	output  [1:0] LED_DISK,
	output  [1:0] BUTTONS,

	input         CLK_AUDIO,
	output [15:0] AUDIO_L,
	output [15:0] AUDIO_R,
	output        AUDIO_S,
	output  [1:0] AUDIO_MIX,

	inout   [3:0] ADC_BUS,

	output        SD_SCK,
	output        SD_MOSI,
	input         SD_MISO,
	output        SD_CS,
	input         SD_CD,

	output        DDRAM_CLK,
	input         DDRAM_BUSY,
	output  [7:0] DDRAM_BURSTCNT,
	output [28:0] DDRAM_ADDR,
	input  [63:0] DDRAM_DOUT,
	input         DDRAM_DOUT_READY,
	output        DDRAM_RD,
	output [63:0] DDRAM_DIN,
	output  [7:0] DDRAM_BE,
	output        DDRAM_WE,

	output        SDRAM_CLK,
	output        SDRAM_CKE,
	output [12:0] SDRAM_A,
	output  [1:0] SDRAM_BA,
	inout  [15:0] SDRAM_DQ,
	output        SDRAM_DQML,
	output        SDRAM_DQMH,
	output        SDRAM_nCS,
	output        SDRAM_nCAS,
	output        SDRAM_nRAS,
	output        SDRAM_nWE,

`ifdef MISTER_DUAL_SDRAM
	input         SDRAM2_EN,
	output        SDRAM2_CLK,
	output [12:0] SDRAM2_A,
	output  [1:0] SDRAM2_BA,
	inout  [15:0] SDRAM2_DQ,
	output        SDRAM2_nCS,
	output        SDRAM2_nCAS,
	output        SDRAM2_nRAS,
	output        SDRAM2_nWE,
`endif

	input         UART_CTS,
	output        UART_RTS,
	input         UART_RXD,
	output        UART_TXD,
	output        UART_DTR,
	input         UART_DSR,

	input   [6:0] USER_IN,
	output  [6:0] USER_OUT,

	input         OSD_STATUS
);

///////// Unused ports /////////
assign ADC_BUS  = 'Z;
assign USER_OUT = '1;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;
// DDRAM: savestate and HDMI rotate. The ROMs are in BRAM.
assign DDRAM_CLK      = clk_sys;
assign FB_FORCE_BLANK = 0;

assign VGA_SL = 0;
assign VGA_F1 = 0;
// VGA_SCALER stays 0: the analog CRT must NEVER change routing when the HDMI rotate is on.
// The HDMI rotation is done by screen_rotate through the HPS frame buffer, not by VGA_SCALER:
// tying it to video_rotated would send the analog output through the scaler too.
assign VGA_SCALER  = 0;
assign VGA_DISABLE = 0;

wire [15:0] joy0, joy1;
// Pause: toggle on the rising edge of joy[12]
reg pause_toggle;
reg joy_pause_prev;
always @(posedge clk_sys) begin
	if (reset) begin
		pause_toggle   <= 1'b0;
		joy_pause_prev <= 1'b0;
	end else begin
		joy_pause_prev <= joy0[12] | joy1[12];
		if ((joy0[12] | joy1[12]) && !joy_pause_prev)
			pause_toggle <= ~pause_toggle;
	end
end
wire pause       = pause_toggle;
wire clean_pause = status[35];
assign HDMI_FREEZE    = 1'b0;
assign HDMI_BLACKOUT  = 0;
assign HDMI_BOB_DEINT = 0;

assign AUDIO_S = 1;   // signed
wire signed [15:0] game_audio_l, game_audio_r;
wire paused_safe;     // from the game: pause aligned to VBlank, held by the savestate
assign AUDIO_L = game_audio_l;
assign AUDIO_R = game_audio_r;
assign AUDIO_MIX = 0;

assign LED_USER  = 0;
assign LED_DISK  = 0;
assign LED_POWER = 0;
assign BUTTONS   = 0;


//////////////////////////////////////////////////////////////////

wire [1:0] ar = status[122:121];

`include "build_id.v"
localparam CONF_STR = {
	"BurgerTime;SS3E000000:200000;",
	"-;",
	"O[109:105],Savestate Slot,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32;",
	"R[110],Save state (Alt-F1);",
	"R[111],Restore state (F1);",
	"-;",
	"P1,Video;",
	"P1O[122:121],Aspect ratio,Original,Full Screen,[ARC1],[ARC2];",
	"P1O[21:19],Scale,Normal,V-Integer,Narrower HV-Integer,Wider HV-Integer,HV-Integer;",
	"P1O[2:1],Rotate,No,CCW,CW;",
	"P1O[3],Flip 180,Off,On;",
	"P1O[112],CRT Adjust,Off,On;",
	"H1P1O[66:62],CRT H-Size,0,+1,+2,+3,+4,+5,+6,+7,+8,+9,+10,+11,+12,+13,+14,+15,-16,-15,-14,-13,-12,-11,-10,-9,-8,-7,-6,-5,-4,-3,-2,-1;",
	"H1P1O[104:98],CRT H-Position,0,+1,+2,+3,+4,+5,+6,+7,+8,+9,+10,+11,+12,+13,+14,+15,+16,+17,+18,+19,+20,+21,+22,+23,+24,+25,+26,+27,+28,+29,+30,+31,+32,+33,+34,+35,+36,+37,+38,+39,+40,+41,+42,+43,+44,+45,+46,+47,+48,-48,-47,-46,-45,-44,-43,-42,-41,-40,-39,-38,-37,-36,-35,-34,-33,-32,-31,-30,-29,-28,-27,-26,-25,-24,-23,-22,-21,-20,-19,-18,-17,-16,-15,-14,-13,-12,-11,-10,-9,-8,-7,-6,-5,-4,-3,-2,-1;",
	"H1P1O[61:56],CRT V-Shift,0,+1,+2,+3,+4,+5,+6,+7,+8,+9,+10,+11,+12,+13,+14,+15,+16,+17,+18,+19,+20,+21,+22,+23,+24,+25,+26,+27,+28,+29,+30,+31,-32,-31,-30,-29,-28,-27,-26,-25,-24,-23,-22,-21,-20,-19,-18,-17,-16,-15,-14,-13,-12,-11,-10,-9,-8,-7,-6,-5,-4,-3,-2,-1;",
	"H1P1O[116:113],CRT V-Size,0,+1,+2,+3,+4,+5,+6,+7,-8,-7,-6,-5,-4,-3,-2,-1;",
	"H1P1O[117],CRT V-Size Mode,PVM,Cabinet;",
	"H1P1O[118],CRT HSync,Board,Shifted;",
	"H1P1O[120:119],CRT Rotate,Off,CCW,CW;",
	"-;",
	"O[35],Clean Pause,Off,On;",
	"-;",
	"O[29],Background,On,Off;",
	"O[30],Characters,On,Off;",
	"O[31],Sprites,On,Off;",
	"-;",
	"P3,Audio Mixer;",
	"P3O[10:7],AY-3-8910 #1 Volume,Default,Mute,25%,50%,75%,100%,125%,150%,200%,250%,300%,400%,500%,700%,1000%;",
	"P3O[14:11],AY-3-8910 #2 Volume,Default,Mute,25%,50%,75%,100%,125%,150%,200%,250%,300%,400%,500%,700%,1000%;",
	"-;",
	"DIP;",
	"-;",
	"T[0],Reset;",
	"R[0],Reset and close OSD;",
	"-;",
	// J1: bit 4 = Pepper (A), 10 = Start 1, 11 = Coin 1, 12 = Pause, 13 = Start 2, 14 = Coin 2
	"J1,Pepper,-,-,-,-,-,Start,Coin,Pause,Start 2P,Coin 2P;",
	"jn,A,,,,,,Start,R,L,Select,;",
	"V,v",`BUILD_DATE
};

wire forced_scandoubler;
wire [21:0] gamma_bus;   // OSD framework <-> gamma_fast
wire  [1:0] buttons;
wire [127:0] status;
wire [10:0] ps2_key;
wire        ioctl_download;
wire [15:0] ioctl_index;
wire        ioctl_wr;
wire [26:0] ioctl_addr;
wire  [7:0] ioctl_dout;   // WIDE=0
wire        ioctl_wait = 1'b0;   // ROMs in BRAM: the write is taken in the clock it arrives

hps_io #(.CONF_STR(CONF_STR), .WIDE(0)) hps_io
(
	.clk_sys(clk_sys),
	.HPS_BUS(HPS_BUS),
	.EXT_BUS(),
	.gamma_bus(gamma_bus),
	.forced_scandoubler(forced_scandoubler),
	.buttons(buttons),
	.status(status),
	// H1: CRT Adjust group visible only when On
	.status_menumask({14'd0, ~status[112], 1'b0}),
	.ps2_key(ps2_key),
	.joystick_0(joy0),
	.joystick_1(joy1),
	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wait(ioctl_wait)
);

// === Savestate UI: Alt+F1-F4 / F1-F4, gamepad, OSD ===
wire        ss_save, ss_load;
wire [4:0]  ss_slot;        // 32 slots: [4:3] = file .ss1-.ss4, [2:0] = sub-slot
wire [15:0] joy_all = joy0 | joy1;
savestate_ui #(.INFO_TIMEOUT_BITS(24)) u_ss_ui (   // 2^24 clk at 48 MHz = 0.35 s
	.clk         (clk_sys),
	.ps2_key     (ps2_key),
	.allow_ss    (1'b1),
	.joySS       (joy_all[13]),   // Select
	.joyRight    (joy_all[0]),
	.joyLeft     (joy_all[1]),
	.joyDown     (joy_all[2]),
	.joyUp       (joy_all[3]),
	.joyStart    (joy_all[12]),
	.joyRewind   (1'b0),
	.rewindEnable(1'b0),
	.status_slot (status[109:105]),
	.autoincslot (1'b0),
	.OSD_saveload(status[111:110]),  // R[110] = save, R[111] = restore
	.ss_save     (ss_save),
	.ss_load     (ss_load),
	.ss_info_req (),
	.ss_info     (),
	.statusUpdate(),
	.selected_slot(ss_slot)
);

// --- Board of the driver (MRA index 1, downloaded before the ROMs: MiSTer_Discovery_Docs doc 16;
// codes in docs/btime_driver_boards.md §1). Only the download writes it: a soft reset keeps it.
reg [7:0] board = 8'h00;
always @(posedge clk_sys)
	if (ioctl_wr && (ioctl_index == 16'd1)) board <= ioctl_dout;
wire bd_lncf = (board == 8'h01) | (board == 8'h02) | (board == 8'h03);   // Lock'n'Chase family
wire bd_ckr  = (board == 8'h04);                                         // Cook Race
wire bd_zor  = (board == 8'h06);                                         // Zoar
wire bd_dsc  = (board == 8'h07) | (board == 8'h08);                      // Disco No.1, Pro Tennis
wire bd_bnj  = (board == 8'h09) | (board == 8'h0A);                                       // Bump 'n' Jump family
wire bd_egg  = (board == 8'h0B) | (board == 8'h0C) | (board == 8'h0D);   // Scrambled Egg family
wire bd_wide = bd_zor | bd_bnj;                                          // 256 x 240 boards (zoar, bnj)

// --- Inputs (reference/btime.cpp, INPUT_PORTS of each board) ---
// Joystick bits 0 Right, 1 Left, 2 Up, 3 Down, 4 button. Bits that MAME does not define read 0.
//   btime:    P1/P2 active low (5-7 = 1); SYSTEM 0 Start 1, 1 Start 2, 2 Tilt (low, = 1),
//             3-5 = 1, 6 Coin 1, 7 Coin 2 (high)
//   lnc, wtennis, mmonkey: P1/P2 active low (5-7 = 1); SYSTEM 0 Start 1, 1 Start 2, 6 Coin 1,
//             7 Coin 2, all low, 2-5 = 0
//   cookrace: P1/P2 active high (P2 bit 5 = button 2); SYSTEM 3 Start 1, 4 Start 2 (high),
//             6 Coin 2, 7 Coin 1 (low)
//   zoar:     all low; P1/P2 bit 4 button 1, bit 5 button 2; SYSTEM 0 Start 1, 1 Start 2,
//             2 button 3 (P1), 3 button 3 (P2), 4-5 = 1, 6 Coin 1, 7 Coin 2
//   disco, protenn: P1/P2 active high, bit 7 = Start 1 / Start 2; SYSTEM 0-4 = 1, 6 Coin 1,
//             7 Coin 2 (high)
//   bnj:      all low; SYSTEM 0 Tilt (= 1), 1-2 = 1, 3 Start 1, 4 Start 2, 5 = 1, 6 Coin 1, 7 Coin 2
//   scregg:   all low; P1 6 Coin 1, 7 Coin 2; P2 6 Start 1, 7 Start 2 (read by the program, no interrupt)
// The boards have 4-way joysticks (World Tennis 8-way). Diagonals are not filtered here, as on
// the other cores: whoever plays with a pad decides, and the program reads the bits it finds.
// MiSTer joy: [0] Right [1] Left [2] Down [3] Up [4] A [5] B [10] Start [11] Coin [13] Start 2P [14] Coin 2P
wire [4:0] jp1 = {joy0[4], joy0[2], joy0[3], joy0[1], joy0[0]};
wire [4:0] jp2 = {joy1[4], joy1[2], joy1[3], joy1[1], joy1[0]};
wire       coin1  = joy0[11];
wire       coin2  = joy0[14] | joy1[11];
wire       start1 = joy0[10];
wire       start2 = joy0[13] | joy1[10];
wire [1:0] coins  = {coin2, coin1};
wire [7:0] p1_port  = bd_egg ? ~{coin2, coin1, 1'b0, jp1} :
                      bd_ckr ? {3'b000, jp1}           : bd_zor ? ~{2'b00, joy0[5], jp1} :
                      bd_dsc ? {start1, 2'b00, jp1}     : ~{3'b000, jp1};
wire [7:0] p2_port  = bd_egg ? ~{start2, start1, 1'b0, jp2} :
                      bd_ckr ? {2'b00, joy1[5], jp2}   : bd_zor ? ~{2'b00, joy1[5], jp2} :
                      bd_dsc ? {start2, 2'b00, jp2}     : ~{3'b000, jp2};
wire [7:0] sys_port = bd_ckr  ? {~coin1, ~coin2, 1'b0, start2, start1, 3'b000} :
                      bd_dsc  ? {coin2, coin1, 1'b0, 5'b11111} :
                      bd_bnj  ? ~{coin2, coin1, 1'b0, start2, start1, 3'b000} :
                      bd_zor  ? ~{coin2, coin1, 2'b00, joy1[6], joy0[6], start2, start1} :
                      bd_lncf ? {~coin2, ~coin1, 4'b0000, ~start2, ~start1} :
                                {coin2, coin1, 4'b1111, ~start2, ~start1};

// DIP switches from the MRA (index 254): byte 0 = DSW1, byte 1 = DSW2. MAME defaults 3F / EB.
// Byte 2 = the OPTIONS OF THE CORE, which the game does not see (as on rmTSamurai): bit 0 =
// Flip Screen. Burger Time has no flip DIP of its own (the Cabinet DIP only makes the game flip
// for player 2 in cocktail), so the core turns the whole picture by 180 degrees, on CRT and HDMI.
reg [15:0] dsw_port = 16'hEB3F;
reg  [7:0] dsw_core = 8'h00;
always @(posedge clk_sys)
	if (ioctl_wr && (ioctl_index == 16'd254)) begin
		if (ioctl_addr[26:0] == 27'd0) dsw_port[7:0]  <= ioctl_dout;
		if (ioctl_addr[26:0] == 27'd1) dsw_port[15:8] <= ioctl_dout;
		if (ioctl_addr[26:0] == 27'd2) dsw_core       <= ioctl_dout;
	end
wire dip_flip = dsw_core[0];

///////////////////////   CLOCKS   ///////////////////////////////

wire clk_sys;
wire pll_locked;
pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_sys),   // 48 MHz (PLL of rmTSamurai)
	.locked(pll_locked)
);

// game reset: held during the download and for 2^17 clocks after its cause drops
wire reset_cause = RESET | status[0] | buttons[1] | ~pll_locked | ioctl_download;
reg [16:0] reset_hold_cnt = 17'h1FFFF;
always @(posedge clk_sys) begin
	if (reset_cause) reset_hold_cnt <= 17'h1FFFF;
	else if (reset_hold_cnt != 17'd0) reset_hold_cnt <= reset_hold_cnt - 17'd1;
end
wire reset = (reset_hold_cnt != 17'd0);
wire video_reset = ~pll_locked;   // sync always running, also during reset and download

///////////////////////   SDRAM: not used   ///////////////////////////
assign SDRAM_A    = 13'd0;
assign SDRAM_BA   = 2'd0;
assign SDRAM_DQ   = 16'bZZZZZZZZZZZZZZZZ;
assign SDRAM_DQML = 1'b1;
assign SDRAM_DQMH = 1'b1;
assign SDRAM_nCS  = 1'b1;
assign SDRAM_nCAS = 1'b1;
assign SDRAM_nRAS = 1'b1;
assign SDRAM_nWE  = 1'b1;
assign SDRAM_CKE  = 1'b0;
assign SDRAM_CLK  = 1'b0;

///////////////////////   CLOCK ENABLES   ///////////////////////////////
// clk_sys is 48 MHz: every clock of the board divides it exactly (pixel 6 MHz = 48/8, main
// CPU and AY 1.5 MHz = 48/32, sound CPU 500 kHz = 48/96), as on rmTSamurai. The CPUs and the
// AY have their enables in btime_top.
reg [2:0] ce_pix_cnt;
reg       ce_pix_r;
always @(posedge clk_sys) begin
	if (video_reset) begin
		ce_pix_cnt <= 3'd0;
		ce_pix_r   <= 1'b0;
	end else begin
		ce_pix_cnt <= ce_pix_cnt + 3'd1;
		ce_pix_r   <= (ce_pix_cnt == 3'd7);
	end
end
wire ce_pix = ce_pix_r;

// Output pixel of CRT Rotate: 48/6 = 8 MHz, 512 per line (as rmTSamurai). The line lasts
// 512 x 6 = 384 x 8 = 3072 clocks, the same as the game's, and the two counters come out of the
// same reset: the output line starts on the same clock as the game line, by construction.
reg [2:0] ce_o_cnt;
reg       ce_o_r;
always @(posedge clk_sys) begin
	if (video_reset) begin
		ce_o_cnt <= 3'd0;
		ce_o_r   <= 1'b0;
	end else begin
		ce_o_cnt <= (ce_o_cnt == 3'd5) ? 3'd0 : ce_o_cnt + 3'd1;
		ce_o_r   <= (ce_o_cnt == 3'd5);
	end
end
wire ce_o = ce_o_r;

// OSD
wire [3:0] osd_sel_ay1 = status[10:7];
wire [3:0] osd_sel_ay2 = status[14:11];
wire layer_bg_en  = ~status[29];
wire layer_chr_en = ~status[30];
wire layer_spr_en = ~status[31];

// =========================================================================
// SAVESTATE — framework of rtl/ss (Raiden / rmTSamurai / KanekoPandora).
// SS_IDX_*: index of each block of state. NOT to be changed after the first save (the layout of
// the slot depends on it).
// =========================================================================
localparam SS_IDX_CPUM = 0;   // main CPU rm6502 (parallel state)
localparam SS_IDX_CPUS = 1;   // sound CPU rm6502
localparam SS_IDX_MRAM = 2;   // main RAM 16 KB
localparam SS_IDX_VRAM = 3;   // video RAM 1 KB
localparam SS_IDX_CRAM = 4;   // colour RAM 1 KB
localparam SS_IDX_SRAM = 5;   // sound RAM 1 KB
localparam SS_IDX_REGS = 6;   // board registers, palette
localparam SS_IDX_BRAM = 7;   // background RAM 1 KB (cookrace)
localparam SS_IDX_CHR0 = 8;   // gfx1 plane 0 (graphics RAM of disco/protenn)
localparam SS_IDX_CHR1 = 9;   // gfx1 plane 1
localparam SS_IDX_CHR2 = 10;  // gfx1 plane 2
localparam SS_IDX_AY1  = 11;  // AY1 rmAY38910, 16 words
localparam SS_IDX_AY2  = 12;  // AY2 rmAY38910, 16 words
localparam SS_NSLAVES  = 13;
localparam SS_MS_COUNT = 16;  // power of 2 >= NSLAVES

ddr_if     ddr_game();
ddr_if     ddr_rot();
ddr_if     ddr_host();
ddr_if     ddr_ss();
ssbus_if   ssbus();
ssbus_if   ssb[SS_NSLAVES]();

wire ss_busy;
wire ss_slot_empty;
wire ss_mgr_pause;
wire ss_mgr_wr, ss_mgr_rd;

raiden_ss_manager u_ss_mgr (
	.clk           (clk_sys),
	.reset         (reset),
	.ss_save       (ss_save),
	.ss_load       (ss_load),
	.paused_safe   (paused_safe),
	.ss_busy       (ss_busy),
	.slot_empty    (ss_slot_empty),
	.ss_pause      (ss_mgr_pause),
	.write_start   (ss_mgr_wr),
	.read_start    (ss_mgr_rd),
	.ss_cpu_reload ()
);

save_state_data #(.COUNT(SS_MS_COUNT)) u_ss_data (
	.clk         (clk_sys),
	.reset       (reset),
	.ddr         (ddr_ss),
	.read_start  (ss_mgr_rd),
	.write_start (ss_mgr_wr),
	.index       (ss_slot),
	.busy        (ss_busy),
	.slot_empty  (ss_slot_empty),
	.ssbus       (ssbus)
);

ssbus_mux #(.COUNT(SS_NSLAVES)) u_ssbus_mux (
	.clk    (clk_sys),
	.masters(ssb),
	.slave  (ssbus)
);

// DDR: client A unused (no ROM in DDR), client B = rotation FIFO; mux -> savestate gate -> pins
wire ss_hold, ss_ddr_grant;
wire ss_tx_inflight = ddr_ss.read | ddr_ss.write;

assign ddr_game.addr       = 32'd0;
assign ddr_game.wdata      = 64'd0;
assign ddr_game.read       = 1'b0;
assign ddr_game.write      = 1'b0;
assign ddr_game.burstcnt   = 8'd1;
assign ddr_game.byteenable = 8'd0;
assign ddr_game.acquire    = 1'b0;

raiden_ddr_mux u_ddr_mux (
	.clk     (clk_sys),
	.ss_hold (ss_hold),
	.x       (ddr_host),
	.a       (ddr_game),
	.b       (ddr_rot)
);

ss_ddr_gate #(.AW(29), .DRAIN_TH(3)) u_ss_ddr_gate (
	.clk             (clk_sys),
	.reset           (reset),
	.ss_busy         (ss_busy),
	.ss_tx_inflight  (ss_tx_inflight),
	.game_burstcnt   (ddr_host.burstcnt),
	.game_addr       (ddr_host.addr[31:3]),
	.game_rd         (ddr_host.read),
	.game_din        (ddr_host.wdata),
	.game_be         (ddr_host.byteenable),
	.game_we         (ddr_host.write),
	.ss_burstcnt     (ddr_ss.burstcnt),
	.ss_addr         (ddr_ss.addr[31:3]),
	.ss_rd           (ddr_ss.read),
	.ss_din          (ddr_ss.wdata),
	.ss_be           (ddr_ss.byteenable),
	.ss_we           (ddr_ss.write),
	.DDRAM_BUSY      (DDRAM_BUSY),
	.DDRAM_DOUT_READY(DDRAM_DOUT_READY),
	.DDRAM_BURSTCNT  (DDRAM_BURSTCNT),
	.DDRAM_ADDR      (DDRAM_ADDR),
	.DDRAM_RD        (DDRAM_RD),
	.DDRAM_DIN       (DDRAM_DIN),
	.DDRAM_BE        (DDRAM_BE),
	.DDRAM_WE        (DDRAM_WE),
	.ss_hold         (ss_hold),
	.ss_ddr_grant    (ss_ddr_grant)
);

assign ddr_host.rdata       = DDRAM_DOUT;
assign ddr_host.rdata_ready = ss_ddr_grant ? 1'b0 : DDRAM_DOUT_READY;
assign ddr_host.busy        = (ss_ddr_grant | ss_hold) ? 1'b1 : DDRAM_BUSY;
assign ddr_ss.rdata         = DDRAM_DOUT;
assign ddr_ss.rdata_ready   = ss_ddr_grant ? DDRAM_DOUT_READY : 1'b0;
assign ddr_ss.busy          = ss_ddr_grant ? DDRAM_BUSY : 1'b1;

///////////////////////   VIDEO RASTER   ///////////////////////////////

// Burger Time: pixel 6 MHz, line 384, frame 272 -> 15.625 kHz, 57.44 Hz; visible x 8..247,
// y 8..247 (set_raw(12_MHz_XTAL / 2, 384, 8, 248, 272, 8, 248)). ROT270. The syncs are not in
// the source: front porch 32 pixels, pulse 32, VSync lines 252..254.
wire HBlank, VBlank, HSync, VSync;

reg [9:0] hcnt, vcnt;
always @(posedge clk_sys) begin
	if (video_reset) begin
		hcnt <= 10'd0;
		vcnt <= 10'd0;
	end else if (ce_pix) begin
		if (hcnt == 10'd383) begin
			hcnt <= 10'd0;
			vcnt <= (vcnt == 10'd271) ? 10'd0 : vcnt + 10'd1;   // 272 lines
		end else hcnt <= hcnt + 10'd1;
	end
end

// CRT HSync (OSD, CRT Adjust group, status[118]). Board = the values below, by default.
// Shifted = HSync 16 pixels later and 24 wide: 296..319, the picture moves 16 pixels left on
// the tube. Only with CRT Adjust on; sampled at the end of the line. HDMI does not see it.
reg crt_hs_late = 1'b0;
always @(posedge clk_sys)
	if (ce_pix && (hcnt == 10'd383))
		crt_hs_late <= status[112] & ~forced_scandoubler & status[118];

// visible x 8..247 (240), or 0..255 on the 256 x 240 boards (zoar, bnj: visarea 0*8, 32*8-1)
assign HBlank = bd_wide ? ~(hcnt < 10'd256) : ~((hcnt >= 10'd8) && (hcnt < 10'd248));
assign VBlank = ~((vcnt >= 10'd8) && (vcnt < 10'd248));
assign HSync  = crt_hs_late ? ((hcnt >= 10'd296) && (hcnt < 10'd320))
                            : ((hcnt >= 10'd280) && (hcnt < 10'd312));
assign VSync  = (vcnt >= 10'd252) && (vcnt < 10'd255);

// -- CRT Rotate ---------------------------------------------------------------
// The game comes out ALREADY TURNED on the horizontal CRT, at 15 kHz: btime_video_rot draws it
// by columns, without a frame in memory. Every CRT line is a game column
// (MiSTer_Discovery_Docs doc 22).
//
// OUTPUT RASTER. Same lines as the game (272, one every 3072 clocks) and same VSync; the pixel
// is written at 8 MHz (ce_o, 6 clocks), 512 per line. ohcnt wraps on the same clock as hcnt
// (same reset, 512 x 6 = 384 x 8), so everything that depends on time stays where it is:
//   - visible 240 x 240: ohcnt 6..245 are the game rows 8..247, vcnt 8..247 the game columns
//     8..247 (the same lines as the normal mode).
//   - HSync at the same microseconds: Board ohcnt 373..415 (46.6..51.9 us, normal hcnt 280..311),
//     Shifted 395..426 (49.4..53.3 us, normal 296..319).
// Proportions. On the tube the normal picture has the shape S = 16:15 (the same shape given to
// HDMI, see Aspect ratio). Turned, it must be 1/S = 15:16: the lines are the same 240, so the
// width must be 15:16 of the height, which needs a pixel of t x (15/16)^2 = 7.03 clocks
// (t = 8, the normal pixel). 7 clocks do not divide the 3072-clock line: the raster is written
// at 6 clocks and crt_adjust_sys reads it at 7 (CRT_RD_BASE 112 sixteenths, the slower read, as
// with a positive H-Size): 0.933 at H-Size 0 against 0.9375. The read restarts on the HSync and
// pixel k of the line comes out 7k clocks after it: the window is placed at ohcnt 6..245
// (k = 145..384 from the HSync at 373) so that the picture comes out centred like the normal
// one (1021 clocks from the start of the line, against 1024). The H-Size moves around 112.
//
// The mode changes only at the end of the frame, and only with CRT Adjust on and without
// scandoubler, like the rest of the group. The GAME stays on its VBlank: only the video changes.
// Flip Screen of the core (dip_flip) changes at the same moment: on the normal raster the line
// renderer turns the picture by 180 degrees; with CRT Rotate the 180-degree turn of CCW is CW,
// so the flip is an XOR on rot_ccw (renderer and overlay follow it).
reg rot_on  = 1'b0;
reg rot_ccw = 1'b0;
reg cflip   = 1'b0;
wire [1:0] crt_rot_req = (status[112] & ~forced_scandoubler) ? status[120:119] : 2'd0;
always @(posedge clk_sys)
	if (ce_pix && (hcnt == 10'd383) && (vcnt == 10'd271)) begin
		rot_on  <= (crt_rot_req != 2'd0);
		rot_ccw <= (crt_rot_req == 2'd1) ^ dip_flip;   // CCW first: upright for this ROT270 game
		cflip   <= dip_flip;
	end

reg [9:0] ohcnt;
always @(posedge clk_sys) begin
	if (video_reset) ohcnt <= 10'd0;
	else if (ce_o)   ohcnt <= (ohcnt == 10'd511) ? 10'd0 : ohcnt + 10'd1;
end

wire [9:0] rot_px10   = ohcnt - 10'd6;
wire [7:0] rot_px     = rot_px10[7:0];
wire       rot_hblank = ~((ohcnt >= 10'd6) && (ohcnt < 10'd246));
wire       rot_vblank = VBlank;
wire       rot_hsync  = crt_hs_late ? ((ohcnt >= 10'd395) && (ohcnt < 10'd427))
                                    : ((ohcnt >= 10'd373) && (ohcnt < 10'd416));

// What goes out: the raster of the game or the turned one.
wire o_ce     = rot_on ? ce_o       : ce_pix;
wire o_hblank = rot_on ? rot_hblank : HBlank;
wire o_vblank = rot_on ? rot_vblank : VBlank;
wire o_hsync  = rot_on ? rot_hsync  : HSync;

///////////////////////   GAME   ///////////////////////////////

wire [23:0] game_rgb;

btime_top #(
	.SS_IDX_CPUM(SS_IDX_CPUM),
	.SS_IDX_CPUS(SS_IDX_CPUS),
	.SS_IDX_MRAM(SS_IDX_MRAM),
	.SS_IDX_VRAM(SS_IDX_VRAM),
	.SS_IDX_CRAM(SS_IDX_CRAM),
	.SS_IDX_SRAM(SS_IDX_SRAM),
	.SS_IDX_REGS(SS_IDX_REGS),
	.SS_IDX_BRAM(SS_IDX_BRAM),
	.SS_IDX_CHR0(SS_IDX_CHR0),
	.SS_IDX_CHR1(SS_IDX_CHR1),
	.SS_IDX_CHR2(SS_IDX_CHR2),
	.SS_IDX_AY1(SS_IDX_AY1),
	.SS_IDX_AY2(SS_IDX_AY2)
) game (
	.clk(clk_sys),
	.reset(reset),
	.pause(pause),

	.board(board),
	.coin(coins),

	.ss_pause(ss_mgr_pause),
	.ss_cpum (ssb[SS_IDX_CPUM]),
	.ss_cpus (ssb[SS_IDX_CPUS]),
	.ss_mram (ssb[SS_IDX_MRAM]),
	.ss_vram (ssb[SS_IDX_VRAM]),
	.ss_cram (ssb[SS_IDX_CRAM]),
	.ss_sram (ssb[SS_IDX_SRAM]),
	.ss_regs (ssb[SS_IDX_REGS]),
	.ss_bram (ssb[SS_IDX_BRAM]),
	.ss_chr0 (ssb[SS_IDX_CHR0]),
	.ss_chr1 (ssb[SS_IDX_CHR1]),
	.ss_chr2 (ssb[SS_IDX_CHR2]),
	.ss_ay1  (ssb[SS_IDX_AY1]),
	.ss_ay2  (ssb[SS_IDX_AY2]),
	.paused_safe(paused_safe),

	.p1_port(p1_port),
	.p2_port(p2_port),
	.sys_port(sys_port),
	.dsw_port(dsw_port),

	.ioctl_download(ioctl_download),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_index(ioctl_index),


	.osd_sel_ay1(osd_sel_ay1),
	.osd_sel_ay2(osd_sel_ay2),
	.layer_chr_en(layer_chr_en),
	.layer_bg_en(layer_bg_en),
	.layer_spr_en(layer_spr_en),

	.hcnt(hcnt[8:0]),
	.vcnt(vcnt[8:0]),
	.hblank(HBlank),
	.vblank(VBlank),
	.rot_en(rot_on),
	.rot_ccw(rot_ccw),
	.rot_px(rot_px),
	.rot_hblank(rot_hblank),
	.rot_vblank(rot_vblank),
	.core_flip(cflip),
	.rgb_out(game_rgb),

	.audio_l(game_audio_l),
	.audio_r(game_audio_r)
);

///////////////////////   VIDEO OUTPUT   ///////////////////////////////

wire [7:0] video_r = game_rgb[23:16];
wire [7:0] video_g = game_rgb[15:8];
wire [7:0] video_b = game_rgb[7:0];

assign CLK_VIDEO = clk_sys;

// HDMI rotation (TATE): screen_rotate -> FIFO -> DDR mux client B. Burger Time is ROT270: CCW
// first. With CRT Rotate the picture is already turned towards HDMI too: the frame-buffer
// rotate switches off, or it would turn it a second time.
wire [1:0] rotate_sel = ~rot_on ? status[2:1] : 2'd0;
wire rotate_en  = (rotate_sel != 2'd0);
wire rotate_ccw = (rotate_sel == 2'd1);
wire flip_180   = ~rot_on & status[3];
wire video_rotated;   // left unused on purpose: see VGA_SCALER

// -- Pause overlay ---------------------------------------------------------
// rmTSamurai / Raiden version; ROT270 like Raiden (ROT90 = 0). The overlay draws in a 224-wide
// logical frame: the coordinates are moved so that it sits in the middle of the 240 x 240
// visible area. Normal raster: logical x = render_y (vcnt - 16), logical y = 255 - render_x
// (hcnt + 16). With CRT Rotate the output is already upright: the overlay draws as for a
// horizontal game (tate = 0, which takes 36 off x) on the CRT coordinates, P + 28 and L - 8
// (L = vcnt - 8); in CW (the 180-degree turn of CCW) it turns with the picture.
// Flip Screen of the core on the normal raster: the overlay turns with the picture, so it is
// drawn at (255-hcnt, 255-vcnt) (the visible 8..247 maps onto itself); with CRT Rotate the flip
// is already in rot_ccw.
wire [8:0] ovl_hc = cflip ? (9'd255 - hcnt[8:0]) : hcnt[8:0];
wire [8:0] ovl_vc = cflip ? (9'd255 - vcnt[8:0]) : vcnt[8:0];
wire [8:0] ovl_x = !rot_on ? (ovl_hc + 9'd16)
                 : rot_ccw ? ({1'b0, rot_px} + 9'd28)
                 :           (9'd267 - {1'b0, rot_px});
wire [8:0] ovl_y = !rot_on ? (ovl_vc - 9'd16)
                 : rot_ccw ? (vcnt[8:0] - 9'd16)
                 :           (9'd239 - vcnt[8:0]);
wire [7:0] av_r, av_g, av_b;
pause_overlay #(.ROT90(0)) u_pause_ovl (
	.clk         (clk_sys),
	.pause       (paused_safe),
	.clean       (clean_pause),
	.vblank      (o_vblank),
	.rotate_en   (rotate_en),
	.tate        (~rot_on),
	.render_x_in (ovl_x),
	.render_y_in (ovl_y),
	.rgb_r_in    (video_r),
	.rgb_g_in    (video_g),
	.rgb_b_in    (video_b),
	.rgb_r_out   (av_r),
	.rgb_g_out   (av_g),
	.rgb_b_out   (av_b)
);

// -- CRT Adjust + V-Size: SYS-SIDE integration ----------------------------
// The two stages live in sys/sys_top.v, on the analog VGA branch only (between scanlines and
// vga_osd), so HDMI stays bit-identical while the CRT is adjusted. Here only the OSD is decoded
// and the values exported on the CRT_* ports (MiSTer_Discovery_Docs doc 17).
//
// Rule 1.6: with the scandoubler on the pixel CE doubles and the read base is no longer valid
// -> the whole group switches off. This core has no video_mixer: only forced_scandoubler.
wire crt_adj_on = status[112] & ~forced_scandoubler;

// H-Size: two's complement on 5 bits. 0 = native; +1..+15 larger (slower read); -1..-16
// smaller. Step = 1 sixteenth of a clock per pixel: 0.78 % of the normal pixel.
reg  signed [4:0] hsize_s;
always @(posedge clk_sys) if (ce_pix) hsize_s <= crt_adj_on ? $signed(status[66:62]) : 5'sd0;

// H-Position: the OSD list has 97 entries (0, +1..+48, -48..-1) and the menu saves the INDEX:
// the wrap is on the LENGTH OF THE LIST (97), not 128.
reg  [6:0] hsize_hoff_d;
always @(posedge clk_sys) if (ce_pix) hsize_hoff_d <= crt_adj_on ? status[104:98] : 7'd0;
wire signed [8:0] hsize_hoffset = (hsize_hoff_d <= 7'd48)
	? $signed({2'b0, hsize_hoff_d})
	: $signed({2'b0, hsize_hoff_d}) - 9'sd97;

// V-Shift: signed +-32 lines, sampled at the end of the line.
wire line_tick = ce_pix && (hcnt == 10'd383);
reg signed [5:0] osd_vga_vshift_d;
always @(posedge clk_sys) if (line_tick) osd_vga_vshift_d <= crt_adj_on ? $signed(status[61:56]) : 6'sd0;

// V-Size: one OSD step = 3 lines; the negation makes "+" = taller for the user.
//
// Travel CALCULATED ON THIS CORE (doc 17, 2bis), so that no OSD value eats lines or unhooks the
// television. Raster: 272 lines of 384 pixels at 8 clocks, 240 active (8..247), VSync 252..254
// at hcnt 0, HSync at 280; frame = 272 x 384 x 8 = 835,584 clocks at 48 MHz.
//  PVM (retimer, status[117] = 0): the frame has 272 + vsize lines.
//    frequency limits of the television (2963 / 3175 clocks at 48 MHz, as the other cores):
//    at most floor(835584 / 2963) = 282 lines (vsize +10), at least ceil(835584 / 3175) =
//    264 (vsize -8);
//    tail: output line 0 is the native 253 (the line after the one of the VSync), the picture
//    sits in lines 27..266 of the output frame and needs 267: vsize >= -5.
//    -> -5..+10.
//  Cabinet (native timing, status[117] = 1): shrinking loses nothing up to +24. Enlarging: the
//    first DE line is the 28th after the VSync (nl_top 28), the window starts at 30, and the
//    VSync can be delayed by up to 30 - 3 - 4 = 23 lines; the overflow is |vsize| lines, below
//    23 over the whole OSD travel (21 lines, "+7"): no loss. -> -21..+24.
//  CRT Rotate uses the same lines (vcnt 8..247) and VSync: same limits.
reg signed [5:0] crt_vsize;
reg              crt_vsmode;
wire signed [5:0] crt_vsz_step = $signed({{2{status[116]}}, status[116:113]});
wire signed [5:0] crt_vsz_req  = -(crt_vsz_step + (crt_vsz_step <<< 1));
wire signed [5:0] crt_vsz_min  = status[117] ? -6'sd21 : -6'sd5;
wire signed [5:0] crt_vsz_max  = status[117] ?  6'sd24 :  6'sd10;
wire signed [5:0] crt_vsz_lim  = (crt_vsz_req < crt_vsz_min) ? crt_vsz_min
                               : (crt_vsz_req > crt_vsz_max) ? crt_vsz_max
                               : crt_vsz_req;
always @(posedge clk_sys) if (ce_pix) begin
	crt_vsize  <= crt_adj_on ? crt_vsz_lim : 6'sd0;
	crt_vsmode <= status[117];
end

assign CRT_ON     = crt_adj_on;
assign CRT_HSIZE  = hsize_s;
assign CRT_HPOS   = hsize_hoffset;
assign CRT_VSHIFT = osd_vga_vshift_d;
assign CRT_VSIZE  = crt_vsize;
assign CRT_VSMODE = crt_vsmode;
assign CRT_VBL    = o_vblank;        // TRUE VBlank of what goes out, NEVER the combined blank

// CRT base = pixel period of the read in SIXTEENTHS of clk_sys: 48 / 6 = 8 clocks x 16 = 128,
// line of 384. CRT Rotate: written at 6 clocks (line of 512), read at 7 clocks x 16 = 112, so
// that the turned picture has the shape 15:16 at H-Size 0 (see CRT Rotate above).
assign CRT_RD_BASE = rot_on ? 9'd112  : 9'd128;
assign CRT_HTOTAL  = rot_on ? 10'd512 : 10'd384;

// -- GAMMA (gamma_fast) -----------------------------------------------------
// No video_mixer here, so the gamma is hooked by hand. On the NATIVE stream: the CRT
// adjustment is downstream, in sys_top, on the analog branch only.
wire [23:0] vid_rgb_out;
wire        vid_hs_out, vid_vs_out, vid_de_out;
gamma_fast u_gamma (
	.clk_vid   (clk_sys),
	.ce_pix    (o_ce),
	.gamma_bus (gamma_bus),
	.HSync     (o_hsync),
	.VSync     (VSync),
	.HBlank    (o_hblank | o_vblank),
	.VBlank    (1'b0),
	.DE        (~(o_hblank | o_vblank)),
	.RGB_in    ({av_r, av_g, av_b}),
	.HSync_out (vid_hs_out),
	.VSync_out (vid_vs_out),
	.HBlank_out(),
	.VBlank_out(),
	.DE_out    (vid_de_out),
	.RGB_out   (vid_rgb_out)
);

assign VGA_R    = vid_rgb_out[23:16];
assign VGA_G    = vid_rgb_out[15:8];
assign VGA_B    = vid_rgb_out[7:0];
assign VGA_HS   = vid_hs_out;
assign VGA_VS   = vid_vs_out;
assign CE_PIXEL = o_ce;

// Aspect ratio, Original = the shape the board's raster has on a 15 kHz tube, NOT MAME's 4:3
// (MAME gives 4:3 to any visible area, as if its pixels filled the whole width).
//   width:  240 pixels at 6 MHz = 40 us of the ~52.6 us visible part of a line -> 76 %
//   height: 240 active lines of 272; the tube shows ~91.4 % of a frame (240 of 262.5 in NTSC),
//           i.e. ~248.7 of 272 lines -> 96.5 %
//   shape:  0.76 x 4/3 / 0.965 = 1.05..1.06 : 1, almost square -> 16:15; turned (HDMI rotate or
//           CRT Rotate) 15:16. (With 3:4 the turned picture was 26 % too tall.)
// The visible area is square (240 x 240), so the integer scaling of video_freak, which measures the
// unrotated raster, holds also when the frame buffer turns it.
// same pixel as the 240-wide boards: 256 x 240 = 16:15 x 256/240 = 256:225 (CRT Rotate shows the
// 240 columns 8..247, as rmTSamurai: 15:16)
wire [11:0] arx = (!ar) ? (rot_on ? 12'd15 : rotate_en ? (bd_wide ? 12'd225 : 12'd15) : (bd_wide ? 12'd256 : 12'd16)) : (ar - 1'd1);
wire [11:0] ary = (!ar) ? (rot_on ? 12'd16 : rotate_en ? (bd_wide ? 12'd256 : 12'd16) : (bd_wide ? 12'd225 : 12'd15)) : 12'd0;

video_freak video_freak
(
	.CLK_VIDEO(clk_sys),
	.CE_PIXEL(o_ce),
	.VGA_VS(VSync),
	.HDMI_WIDTH(HDMI_WIDTH),
	.HDMI_HEIGHT(HDMI_HEIGHT),
	.VGA_DE(VGA_DE),
	.VIDEO_ARX(VIDEO_ARX),
	.VIDEO_ARY(VIDEO_ARY),
	.VGA_DE_IN(vid_de_out),
	.ARX(arx),
	.ARY(ary),
	.CROP_SIZE(12'd0),
	.CROP_OFF(5'd0),
	.SCALE(status[21:19])   // 0=Normal 1=V-Int 2=Narrower 3=Wider 4=HV-Integer
);

// -- HDMI rotate: screen_rotate -> FIFO -> ddr_if (client B of the DDR mux) ---------
wire [28:0] rot_addr;
wire [63:0] rot_data;
wire  [7:0] rot_be;
wire        rot_we;

screen_rotate u_screen_rotate
(
	.CLK_VIDEO     (clk_sys),
	.CE_PIXEL      (o_ce),

	.VGA_R         (VGA_R),
	.VGA_G         (VGA_G),
	.VGA_B         (VGA_B),
	.VGA_HS        (VGA_HS),
	.VGA_VS        (VGA_VS),
	.VGA_DE        (VGA_DE),

	.rotate_ccw    (rotate_ccw),
	.no_rotate     (~rotate_en),
	.flip          (flip_180),
	.video_rotated (video_rotated),

	.FB_EN         (FB_EN),
	.FB_FORMAT     (FB_FORMAT),
	.FB_WIDTH      (FB_WIDTH),
	.FB_HEIGHT     (FB_HEIGHT),
	.FB_BASE       (FB_BASE),
	.FB_STRIDE     (FB_STRIDE),
	.FB_VBL        (FB_VBL),
	.FB_LL         (FB_LL),

	.DDRAM_CLK     (),
	.DDRAM_BUSY    (1'b0),         // the FIFO absorbs the writes
	.DDRAM_BURSTCNT(),
	.DDRAM_ADDR    (rot_addr),
	.DDRAM_DIN     (rot_data),
	.DDRAM_BE      (rot_be),
	.DDRAM_WE      (rot_we),
	.DDRAM_RD      ()
);

btime_rotate_fifo u_rot_fifo (
	.clk      (clk_sys),
	.rot_addr (rot_addr),
	.rot_data (rot_data),
	.rot_be   (rot_be),
	.rot_we   (rot_we),
	.ddr      (ddr_rot)
);

endmodule
