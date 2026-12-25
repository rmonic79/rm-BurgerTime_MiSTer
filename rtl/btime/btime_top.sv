// SPDX-License-Identifier: GPL-3.0-or-later
/*  BurgerTime_MiSTer — game top level.
    Author: Umberto Parisi (rmonic79)

    Burger Time (Data East, 1982), board reference: reference/btime.cpp (btime_map, audio_map,
    btime machine config, INPUT_PORTS btime). Map, clocks and ROM layout: docs/btime_memory_map.md.

      main CPU   rm6502 NMOS with the opcode-fetch option of the DECO CPU-7 (rule A of rm6502:
                 bits {6,5,3,4,2,7,1,0} when the last access was a write and A8 = A2 = 1),
                 12 MHz / 8 = 1.5 MHz;
      sound CPU  rm6502 NMOS, 12 MHz / 24 = 500 kHz;
      sound      2 x AY-3-8910 at 1.5 MHz (rmAY38910), filter of channel 2A in btime_audio;
      video      btime_video.

    The ROMs are the ones of the MAME set, assembled by the MRA (index 0), never transformed:
    the main CPU fetches the encrypted bytes and decodes them as the CPU-7 does.

    Clock 48 MHz: pixel 48/8 (Template.sv), main CPU and AY 48/32, sound CPU 48/96. One cen = one bus cycle
    of the 6502: address, R/W and data out stay stable for the whole cycle; reads take the data
    on the cen that closes the cycle, writes happen on that same cen.

    Savestate (framework of rtl/ss): both CPUs (parallel state of rm6502, auto_save_adaptor),
    the four RAMs (ss_ram_adaptor on port A, taken only while the game is paused), the board
    registers, and the internal state of the two rmAY38910 (16 words each, ss_chip_slave; the chips
    are stopped while saving or loading, their clock enable comes from the paused divider).
*/

module btime_top #(
	parameter SS_IDX_CPUM = 0,
	parameter SS_IDX_CPUS = 1,
	parameter SS_IDX_MRAM = 2,
	parameter SS_IDX_VRAM = 3,
	parameter SS_IDX_CRAM = 4,
	parameter SS_IDX_SRAM = 5,
	parameter SS_IDX_REGS = 6,
	parameter SS_IDX_BRAM = 7,
	parameter SS_IDX_CHR0 = 8,
	parameter SS_IDX_CHR1 = 9,
	parameter SS_IDX_CHR2 = 10,
	parameter SS_IDX_AY1  = 11,
	parameter SS_IDX_AY2  = 12
) (
	input         clk,             // 48 MHz
	input         reset,
	input         pause,

	// board of the driver (MRA index 1, docs/btime_driver_boards.md §1) and the two coin inputs
	// (active high, for the interrupt each board takes from them)
	input   [7:0] board,
	input   [1:0] coin,

	// savestate
	input         ss_pause,        // from raiden_ss_manager
	ssbus_if.slave ss_cpum,
	ssbus_if.slave ss_cpus,
	ssbus_if.slave ss_mram,
	ssbus_if.slave ss_vram,
	ssbus_if.slave ss_cram,
	ssbus_if.slave ss_sram,
	ssbus_if.slave ss_regs,
	ssbus_if.slave ss_bram,
	ssbus_if.slave ss_chr0,
	ssbus_if.slave ss_chr1,
	ssbus_if.slave ss_chr2,
	ssbus_if.slave ss_ay1,
	ssbus_if.slave ss_ay2,
	output        paused_safe,

	// inputs as the board reads them (polarity of each board, built in Template.sv) and the DIP
	// switches {DSW2, DSW1}
	input   [7:0] p1_port,
	input   [7:0] p2_port,
	input   [7:0] sys_port,
	input  [15:0] dsw_port,

	// ROM download (index 0, layout in docs/btime_memory_map.md §5)
	input         ioctl_download,
	input         ioctl_wr,
	input  [26:0] ioctl_addr,
	input   [7:0] ioctl_dout,
	input  [15:0] ioctl_index,

	// OSD
	input   [3:0] osd_sel_ay1,
	input   [3:0] osd_sel_ay2,
	input         layer_chr_en,
	input         layer_bg_en,
	input         layer_spr_en,

	// raster of the game (Template.sv): 384 x 272 at 6 MHz, visible x 8..247, y 8..247
	input   [8:0] hcnt,
	input   [8:0] vcnt,
	input         hblank,
	input         vblank,
	// CRT Rotate (Template.sv)
	input         rot_en,
	input         rot_ccw,
	input   [7:0] rot_px,
	input         rot_hblank,
	input         rot_vblank,
	input         core_flip,           // Flip Screen of the core (180 degrees, CRT and HDMI)
	output [23:0] rgb_out,

	// audio
	output signed [15:0] audio_l,
	output signed [15:0] audio_r
);

// =========================================================================
// Clock enables (the pixel enable is in Template.sv)
// =========================================================================
// 96 clocks: main CPU and AY on 31, 63, 95; sound CPU on 47 (never with the main CPU)
reg [6:0] cdiv = 7'd0;
reg       ce_m_r = 1'b0, ce_s_r = 1'b0;
always @(posedge clk) begin
	ce_m_r <= 1'b0;
	ce_s_r <= 1'b0;
	if (reset)
		cdiv <= 7'd0;
	else if (!paused_safe) begin
		cdiv   <= (cdiv == 7'd95) ? 7'd0 : cdiv + 7'd1;
		ce_m_r <= (cdiv[4:0] == 5'd31);
		ce_s_r <= (cdiv == 7'd47);
	end
end
// prot_busy (mmonkey protection) holds it while a command runs (MAME runs it in zero time).
reg  prot_busy = 1'b0;
// 750 kHz (48/64) for the main CPU of disco and protenn (12 MHz / 16): its own counter
reg [5:0] c64 = 6'd0;
reg       ce_m7 = 1'b0;
always @(posedge clk) begin
	ce_m7 <= 1'b0;
	if (reset) c64 <= 6'd0;
	else if (!paused_safe) begin c64 <= c64 + 6'd1; ce_m7 <= (c64 == 6'd63); end
end

// =========================================================================
// Pause aligned to the vertical blank; held while the savestate works
// =========================================================================
wire vblank_beam = vblank;      // VBLANK read on DSW1 bit 7: 1 outside lines 8..247
wire v3_beam     = vcnt[3];     // 8VCK, NMI of the sound CPU
reg  paused_safe_r = 1'b0;
always @(posedge clk) begin
	if (reset)
		paused_safe_r <= 1'b0;
	else if (vblank_beam) begin
		if (ss_pause & paused_safe_r) paused_safe_r <= 1'b1;
		else                          paused_safe_r <= pause | ss_pause;
	end
end
assign paused_safe = paused_safe_r;

// =========================================================================
// ROM download
// =========================================================================
// Layout of docs/btime_driver_boards.md §2, the same for every board.
reg  [16:0] dl_addr;
reg   [7:0] dl_data;
reg         dl_we = 1'b0;
always @(posedge clk) begin
	dl_we <= 1'b0;
	if (ioctl_wr && ioctl_download && (ioctl_index == 16'd0) && (ioctl_addr[26:17] == 10'd0)) begin
		dl_addr <= ioctl_addr[16:0];
		dl_data <= ioctl_dout;
		dl_we   <= 1'b1;
	end
end

wire        dl_main  = dl_we && (dl_addr <  17'h06000);
wire        dl_snd   = dl_we && (dl_addr >= 17'h06000) && (dl_addr < 17'h07000);
wire        dl_gfx1  = dl_we && (dl_addr >= 17'h07000) && (dl_addr < 17'h0D000);
wire        dl_gfx2  = dl_we && (dl_addr >= 17'h0D000) && (dl_addr < 17'h0F000);
wire        dl_gfx3  = dl_we && (dl_addr >= 17'h0F000) && (dl_addr < 17'h15000);
wire        dl_bgmap = dl_we && (dl_addr >= 17'h15000) && (dl_addr < 17'h16000);
wire        dl_prom  = dl_we && (dl_addr >= 17'h16000) && (dl_addr < 17'h16040);
wire [16:0] gfx1_rel = dl_addr - 17'h07000;                // planes of 0x2000
wire [16:0] gfx2_rel = dl_addr - 17'h0D000;                // planes of 0x800
wire [16:0] gfx3_rel = dl_addr - 17'h0F000;                // planes of 0x2000

// =========================================================================
// Board (docs/btime_driver_boards.md §1, §3)
// =========================================================================
reg b_bt = 1'b1, b_lnc = 1'b0, b_wtn = 1'b0, b_mmk = 1'b0, b_ckr = 1'b0, b_tis = 1'b0, b_zor = 1'b0;
reg b_dsc = 1'b0, b_ptn = 1'b0, b_bnj = 1'b0, b_sdt = 1'b0, b_egg = 1'b0, b_dom = 1'b0, b_rdk = 1'b0;
always @(posedge clk) begin
	b_lnc <= (board == 8'h01);
	b_wtn <= (board == 8'h02);
	b_mmk <= (board == 8'h03);
	b_ckr <= (board == 8'h04);
	b_tis <= (board == 8'h05);
	b_zor <= (board == 8'h06);
	b_dsc <= (board == 8'h07);
	b_ptn <= (board == 8'h08);
	b_bnj <= (board == 8'h09);
	b_sdt <= (board == 8'h0A);
	b_egg <= (board == 8'h0B);
	b_dom <= (board == 8'h0C);
	b_rdk <= (board == 8'h0D);
	b_bt  <= (board != 8'h01) && (board != 8'h02) && (board != 8'h03) && (board != 8'h04) &&
	         (board != 8'h05) && (board != 8'h06) && (board != 8'h07) && (board != 8'h08) &&
	         (board != 8'h09) && (board != 8'h0A) && (board != 8'h0B) && (board != 8'h0C) && (board != 8'h0D);
end
wire g_lnc = b_lnc | b_wtn | b_mmk;            // Lock'n'Chase map
wire g_btm = b_bt | b_tis;                     // btime map (tisland: + 4005, ROM from 9000)
wire g_dsc = b_dsc | b_ptn;                    // disco map (graphics in RAM)
wire g_bnj = b_bnj | b_sdt;                    // bnj board (sdtennis: + sound CPU with rule B)
wire g_egg = b_egg | b_rdk;                    // eggs map (scregg, eggs, rockduck)
wire g_scr = g_egg | b_dom;                    // no sound CPU: the main CPU writes the AYs, IRQ every 8 lines
wire ce_snd  = ce_s_r & ~g_scr;
wire ce_main = ((g_dsc | g_bnj) ? ce_m7 : ce_m_r) & ~prot_busy;

// AY: 1.5 MHz (48/32), zoar 3 MHz (48/16)
reg  ce_ay3 = 1'b0;
always @(posedge clk) ce_ay3 <= !reset && !paused_safe && (cdiv[3:0] == 4'd15);
wire ce_ay   = b_zor ? ce_ay3 : ce_m_r;

// data of the memories (instances below)
wire [7:0] mrom_q, srom_q, mram_q, vram_q, cram_q, sram_q, bgr_q;

// colour PROM: the first 64 bytes (lnc 8 entries, cookrace 16, zoar 64), static after the download
reg [7:0] prom [0:63];
always @(posedge clk) if (dl_prom) prom[dl_addr[5:0]] <= dl_data;

// =========================================================================
// Board registers
// =========================================================================
reg [127:0] palette;           // 0C00-0C0F
reg   [7:0] soundlatch;        // write 4003
reg         snd_pending;       // data_pending of the latch: IRQ of the sound CPU
reg         snd_nmi_en;        // write C000-DFFF of the sound CPU, bit 0
reg         flip;              // write 4002, bit 0
reg   [7:0] bgctl;             // write 4004
reg         main_irq;          // coin: IRQ held until the CPU takes it
reg   [1:0] coin_prev;
reg   [3:0] ay1_reg, ay2_reg;  // register address latches
reg         ay1_act, ay2_act;  // address latch valid (bits 7-4 of the address = 0000)
wire  [7:0] ay1_ioa;            // AY1 port A (register 14) and its output enable (register 7 bit 6)
wire        ay1_ioa_oe;
reg   [7:0] charbank;          // lnc: write 8003, colour RAM byte written with each character
reg         wtn_fc30;          // wtennis: after a read of C15F the ROM byte at FC30 reads 0
reg   [7:0] prot_cmd, prot_val, prot_ret;   // mmonkey protection: +C00, +E00 (write), +E00 (read)
reg  [47:0] prot_src;          // mmonkey protection: +D00-D05, two BCD numbers of 3 bytes
reg   [7:0] bgscroll;          // tisland: write 4005, background fine scroll (bnj_scroll[1])
reg  [31:0] zscr;              // zoar: writes 9800-9803, tile map of the background (zoar_scrollram)
reg   [1:0] zpal;              // zoar: write 9000 bits 5-4, palette bank (m_btime_palette / 2)
reg   [1:0] dpal;              // disco: write 9C00 bits 3-2, palette bank (m_btime_palette)
reg [255:0] sprram;            // disco: sprite RAM 8800-881F (8 sprites x 4 bytes, interleave 1)

localparam R_BITS = 128 + 8 + 1 + 1 + 1 + 8 + 1 + 2 + 4 + 1 + 4 + 1
                    + 8 + 1 + 8 + 8 + 8 + 48 + 8 + 32 + 2 + 2 + 256;             // 541
wire [R_BITS-1:0] regs_now = {palette, soundlatch, snd_pending, snd_nmi_en, flip, bgctl,
                              main_irq, coin_prev, ay1_reg, ay1_act, ay2_reg, ay2_act,
                              charbank, wtn_fc30, prot_cmd, prot_val, prot_ret, prot_src, bgscroll,
                              zscr, zpal, dpal, sprram};
wire [R_BITS-1:0] regs_ss;
wire              regs_ld;

auto_save_adaptor #(.N_BITS(R_BITS), .SS_IDX(SS_IDX_REGS)) u_ss_regs (
	.clk(clk), .ssbus(ss_regs),
	.bits_in(regs_now), .bits_out(regs_ss), .bits_wr(regs_ld)
);

// =========================================================================
// Main CPU
// =========================================================================
localparam int SSW_M = rm6502_pkg::rm6502_ss_width_z(4'd0, 1'b0, 1'b0, 1'b0, 1'b1, 1'b0);
localparam int SSW_S = rm6502_pkg::rm6502_ss_width_z(4'd0, 1'b0, 1'b0, 1'b0, 1'b1, 1'b0);   // OPC_RT

wire [15:0] ma;
wire        mrw;
wire  [7:0] mdo;
reg   [7:0] mdi;
wire [SSW_M-1:0] cpum_ss_in, cpum_ss_out;
wire             cpum_ss_ld;

auto_save_adaptor #(.N_BITS(SSW_M), .SS_IDX(SS_IDX_CPUM)) u_ss_cpum (
	.clk(clk), .ssbus(ss_cpum),
	.bits_in(cpum_ss_out), .bits_out(cpum_ss_in), .bits_wr(cpum_ss_ld)
);

// Opcode rule of the board (rm6502 docs/public/06-opcode-transform.md), chosen at runtime (rm6502
// OPC_RT, docs/07-integration.md §9): A on btime, B on the Lock'n'Chase family and Cook Race. The
// ports follow the board byte, which changes only during the download, with the core in reset.
wire        m_rule_a = g_btm | b_zor | g_dsc;
wire        m_rule_b = g_lnc | b_ckr | g_bnj;
wire        m_xf     = m_rule_a | m_rule_b;
wire [23:0] m_perm   = m_rule_a ? {3'd6, 3'd5, 3'd3, 3'd4, 3'd2, 3'd7, 3'd1, 3'd0}
                                : {3'd7, 3'd5, 3'd6, 3'd4, 3'd3, 3'd2, 3'd1, 3'd0};

// coin: btime takes an IRQ on the edge (held until the vector, see the registers below); the
// Lock'n'Chase family and Cook Race take the NMI while a coin is pressed (coin_inserted_nmi_lo)
wire main_nmi_n = (g_btm | b_zor | g_dsc | g_scr) ? 1'b1 : ~(coin[0] | coin[1]);   // lnc, cookrace, bnj: NMI

rm6502 #(
	.OPC_RT   (1'b1)
) u_maincpu (
	.clk     (clk),
	.cen     (ce_main),
	.rst     (reset),
	.addr    (ma),
	.rw      (mrw),
	.sync    (),
	.data_out(mdo),
	.data_in (mdi),
	.irq_n   (~main_irq),
	.nmi_n   (main_nmi_n),
	.so_n    (1'b1),
	.rdy     (1'b1),
	.ss_load (cpum_ss_ld),
	.ss_din  (cpum_ss_in),
	.ss_dout (cpum_ss_out),
	.addr_hi (), .vma(), .hsm(),
	.irq1_n  (1'b1), .tiq_n(1'b1),
	.vda(), .vpa(), .vpb(), .mlb(), .emu(), .mx(),
	.abort_n (1'b1),
	.ind(), .map_n(),
	.opc_xf_i   (m_xf),
	.opc_perm_i (m_perm),
	.opc_cond_i (m_rule_a),
	.opc_amask_i(16'h0104)
);

wire m_wr   = ce_main & ~mrw;
wire m_rd   = ce_main &  mrw;

// --- btime (btime_map) ---
wire bt_ram  = g_btm & (ma[15:11] == 5'd0);          // 0000-07FF
wire bt_pal  = g_btm & (ma[15:4]  == 12'h0C0);       // 0C00-0C0F
wire bt_vram = g_btm & (ma[15:10] == 6'b000100);     // 1000-13FF
wire bt_cram = g_btm & (ma[15:10] == 6'b000101);     // 1400-17FF
wire bt_vmir = g_btm & (ma[15:10] == 6'b000110);     // 1800-1BFF, X and Y swapped
wire bt_cmir = g_btm & (ma[15:10] == 6'b000111);     // 1C00-1FFF, X and Y swapped
wire bt_rom  = g_btm & (ma >= (b_tis ? 16'h9000 : 16'hB000));   // B000-FFFF (tisland 9000-FFFF)
wire bt_io   = g_btm & (ma[15:3] == 13'h0800);       // 4000-4007

// --- Lock'n'Chase family (lnc_map, mmonkey program_map) ---
wire ln_ram  = g_lnc & (ma < 16'h3C00);             // 0000-3BFF
wire ln_vram = g_lnc & (ma[15:10] == 6'b001111);    // 3C00-3FFF: char, colour RAM = char bank
wire ln_cram = g_lnc & (ma[15:10] == 6'b011110);    // 7800-7BFF: colour RAM, write only
wire ln_vmir = g_lnc & (ma[15:10] == 6'b011111);    // 7C00-7FFF, X and Y swapped, as 3C00
wire ln_xram = (b_lnc | b_wtn) & (ma[15:9] == 7'b1011000);   // B000-B1FF
wire ln_prot = b_mmk & (ma[15:12] == 4'hB);         // B000-BFFF: protection
wire ln_rom  = g_lnc & (ma >= 16'hC000);            // C000-FFFF
wire ln_io8  = g_lnc & (ma[15:2] == 14'h2000);      // 8000-8003
wire ln_io9  = g_lnc & (ma[15:2] == 14'h2400);      // 9000-9003

// --- Cook Race (cookrace_map) ---
wire ck_ram  = b_ckr & (ma[15:10] == 6'd0);         // 0000-03FF
wire ck_rom  = b_ckr & (((ma >= 16'h0500) && (ma < 16'h4000)) || (ma >= 16'hFFF9));
wire ck_vram = b_ckr & (ma[15:10] == 6'b110000);    // C000-C3FF
wire ck_cram = b_ckr & (ma[15:10] == 6'b110001);    // C400-C7FF
wire ck_vmir = b_ckr & (ma[15:10] == 6'b110010);    // C800-CBFF, X and Y swapped
wire ck_cmir = b_ckr & (ma[15:10] == 6'b110011);    // CC00-CFFF, X and Y swapped
wire ck_xram = b_ckr & (ma[15:10] == 6'b110100);    // D000-D3FF
wire ck_bgr  = b_ckr & (ma[15:10] == 6'b110101);    // D400-D7FF: background RAM
wire ck_dsw1 = b_ckr & ((ma == 16'hE000) || (ma == 16'hE300));
wire ck_io   = b_ckr & (ma[15:3] == 13'h1C00);      // E000-E007

// --- Zoar (zoar_map) ---
wire zr_ram  = b_zor & (ma[15:11] == 5'd0);          // 0000-07FF
wire zr_vram = b_zor & (ma[15:10] == 6'b100000);     // 8000-83FF, write only
wire zr_cram = b_zor & (ma[15:10] == 6'b100001);     // 8400-87FF, write only
wire zr_vmir = b_zor & (ma[15:10] == 6'b100010);     // 8800-8BFF, write only, X and Y swapped
wire zr_cmir = b_zor & (ma[15:10] == 6'b100011);     // 8C00-8FFF, write only, X and Y swapped
wire zr_vctl = b_zor & (ma == 16'h9000);             // video control
wire zr_io   = b_zor & (ma[15:3] == 13'h1300);       // 9800-9807
wire zr_rom  = b_zor & (ma >= 16'hD000);             // D000-FFFF

// --- Disco No.1, Pro Tennis (disco_map, protenn_map) ---
wire ds_ram  = g_dsc & (ma < 16'h0500);              // 0000-04FF
wire ds_chr  = g_dsc & (ma >= 16'h2000) & (ma < 16'h8000);   // 2000-7FFF: graphics RAM (gfx1)
wire ds_vram = g_dsc & (ma[15:10] == 6'b100000);     // 8000-83FF
wire ds_cram = g_dsc & (ma[15:10] == 6'b100001);     // 8400-87FF
wire ds_spr  = g_dsc & (ma[15:5] == 11'h440);        // 8800-881F: sprite RAM
wire ds_rom  = g_dsc & (ma >= 16'hA000);             // A000-FFFF
wire ds_sys  = g_dsc & (ma == 16'h9000);
wire ds_p1   = g_dsc & (ma == 16'h9200);
wire ds_p2   = g_dsc & (ma == 16'h9400);
wire ds_dsw1 = g_dsc & (ma == 16'h9800);
wire ds_dsw2 = (b_dsc & (ma == 16'h9A00)) | (b_ptn & (ma == 16'h9A01));
wire ds_vbl  = g_dsc & (ma == 16'h9C00);             // read VBLANK, write video control
wire [15:0] chr_off = ma - 16'h2000;                 // planes of 0x2000 (bit 0, 1, 2 of the pen)

// --- Bump 'n' Jump family (bnj_map) ---
wire bj_ram  = g_bnj & (ma[15:11] == 5'd0);          // 0000-07FF
wire bj_io   = g_bnj & (ma[15:3] == 13'h0200);       // 1000-1007
wire bj_vram = g_bnj & (ma[15:10] == 6'b010000);     // 4000-43FF
wire bj_cram = g_bnj & (ma[15:10] == 6'b010001);     // 4400-47FF
wire bj_vmir = g_bnj & (ma[15:10] == 6'b010010);     // 4800-4BFF, X and Y swapped
wire bj_cmir = g_bnj & (ma[15:10] == 6'b010011);     // 4C00-4FFF, X and Y swapped
wire bj_bgr  = g_bnj & (ma[15:9] == 7'b0101000);     // 5000-51FF: background RAM
wire bj_xram = g_bnj & (ma[15:9] == 7'b0101001);     // 5200-53FF: RAM (main RAM 0800-09FF)
wire bj_scr0 = g_bnj & (ma[15:10] == 6'b010101);     // 5400: bnj_scroll[0]
wire bj_scr1 = g_bnj & (ma[15:10] == 6'b010110);     // 5800: bnj_scroll[1]
wire bj_pal  = g_bnj & (ma[15:4] == 12'h5C0);        // 5C00-5C0F: palette RAM
wire bj_rom  = g_bnj & (ma >= 16'hA000);             // A000-FFFF

// --- Scrambled Egg, Eggs, Rock Duck (eggs_map) and Dommy (dommy_map) ---
wire eg_ram  = g_scr & (ma[15:11] == 5'd0);          // 0000-07FF
wire eg_vram = (g_egg & (ma[15:10] == 6'b000100)) | (b_dom & (ma[15:10] == 6'b001000));   // 1000 / 2000
wire eg_cram = (g_egg & (ma[15:10] == 6'b000101)) | (b_dom & (ma[15:10] == 6'b001001));   // 1400 / 2400
wire eg_vmir = (g_egg & (ma[15:10] == 6'b000110)) | (b_dom & (ma[15:10] == 6'b001010));   // 1800 / 2800
wire eg_cmir =  g_egg & (ma[15:10] == 6'b000111);                                         // 1C00
wire eg_io   = (g_egg & (ma[15:3] == 13'h0400)) | (b_dom & (ma[15:3] == 13'h0800));       // 2000-2007 / 4000-4007
wire eg_rom  = (g_egg & (((ma >= 16'h3000) && (ma < 16'h8000)) || (ma >= 16'hF000))) | (b_dom & (ma >= 16'hA000));
// eggs: 2000 DSW1 / video control, 2001 DSW2 / IRQ ack; dommy: 4000 DSW1 / IRQ ack, 4001 DSW2 / video
// control; both: 2/4002 P1, 2/4003 P2, 2/4004-5 IRQ ack (read) / AY1 address, data, 2/4006-7 AY2
wire eg_ack  = eg_io & ((m_rd & (ma[2:1] == 2'd2)) | (m_wr & (ma[2:0] == (b_dom ? 3'd0 : 3'd1))));
wire eg_vctl = m_wr & eg_io & (ma[2:0] == (b_dom ? 3'd1 : 3'd0));
wire eg_ay   = m_wr & eg_io & ma[2];                 // 4-7: AY1 address, data, AY2 address, data

// --- common ---
// main RAM 16 KB: 0000-3FFF of each map; the extra RAMs go where their map has no RAM:
// lnc B000-B1FF at 3C00-3DFF, cookrace D000-D3FF at 0400-07FF, the mmonkey decryption table
// (+F00-FFF) at 3E00-3EFF
wire m_ram  = bt_ram | ln_ram | ck_ram | zr_ram | ds_ram | bj_ram | eg_ram | ln_xram | ck_xram | bj_xram |
             (ln_prot & (ma[11:8] == 4'hF));
wire [13:0] m_ramaddr = ln_xram ? {5'b11110, ma[8:0]} :
                        ck_xram ? {4'b0001, ma[9:0]} :
                        bj_xram ? {5'b00100, ma[8:0]} :
                        ln_prot ? {6'b111110, ma[7:0]} : ma[13:0];
wire m_vram = bt_vram | bt_vmir | ln_vram | ln_vmir | ck_vram | ck_vmir | ds_vram | bj_vram | bj_vmir | eg_vram | eg_vmir;
wire m_vram_w = m_vram | zr_vram | zr_vmir;                               // video RAM, write
wire m_cram = bt_cram | bt_cmir | ck_cram | ck_cmir | ds_cram | bj_cram | bj_cmir | eg_cram | eg_cmir;
wire m_swap = bt_vmir | bt_cmir | ln_vmir | ck_vmir | ck_cmir | zr_vmir | zr_cmir | bj_vmir | bj_cmir | eg_vmir | eg_cmir;
wire m_rom  = bt_rom | ln_rom | ck_rom | zr_rom | ds_rom | bj_rom | eg_rom;
wire m_pal  = bt_pal | bj_pal;

wire [9:0]  m_vaddr = m_swap ? {ma[4:0], ma[9:5]} : ma[9:0];
// main ROM: A000-FFFF at offset address - A000; cookrace 0000-3FFF at 0000, vectors at 5FE0
wire [15:0] m_romaddr = (b_tis && ma < 16'hA000) ? (ma - 16'h9000) :      // tisland: 9000 = A000
                        (g_egg && ma >= 16'hF000) ? {4'h4, ma[11:0]} :   // eggs: F000 = 7000
                        g_egg ? (ma - 16'h3000) :                         // eggs: 3000-7FFF at 0
                        !b_ckr        ? (ma - 16'hA000) :
                        (ma < 16'h4000) ? {2'b00, ma[13:0]} : {11'h2FF, ma[4:0]};
// colour RAM writes: direct, and on the Lock'n'Chase map with every character (the char bank)
wire        m_cram_we = m_wr & (m_cram | ln_cram | ln_vram | ln_vmir | zr_cram | zr_cmir);
wire  [7:0] m_cram_d  = (ln_vram | ln_vmir) ? charbank : mdo;

// =========================================================================
// Sound CPU
// =========================================================================
wire [15:0] sa;
wire        srw;
wire  [7:0] sdo;
reg   [7:0] sdi;
wire [SSW_S-1:0] cpus_ss_in, cpus_ss_out;
wire             cpus_ss_ld;

auto_save_adaptor #(.N_BITS(SSW_S), .SS_IDX(SS_IDX_CPUS)) u_ss_cpus (
	.clk(clk), .ssbus(ss_cpus),
	.bits_in(cpus_ss_out), .bits_out(cpus_ss_in), .bits_wr(cpus_ss_ld)
);

// NMI enable of the sound CPU: the C000 write (btime, cookrace) or, on the Lock'n'Chase family,
// bit 0 of port A of AY1 (1 = off), as MAME's port callback gives it: register 14 when register 7
// bit 6 puts port A in output, FF otherwise (ioa_out / ioa_oe of the chip)
wire snd_nmi_on = (g_lnc | b_zor | g_dsc) ? (ay1_ioa_oe & ~ay1_ioa[0]) : snd_nmi_en;

// sound CPU: plain, or the C10707 rule (B) on sdtennis (DECO_C10707 audiocpu)
rm6502 #(.OPC_RT(1'b1)) u_sndcpu (
	.clk     (clk),
	.cen     (ce_snd),
	.rst     (reset),
	.addr    (sa),
	.rw      (srw),
	.sync    (),
	.data_out(sdo),
	.data_in (sdi),
	.irq_n   (~snd_pending),
	.nmi_n   (~(snd_nmi_on & v3_beam)),
	.so_n    (1'b1),
	.rdy     (1'b1),
	.ss_load (cpus_ss_ld),
	.ss_din  (cpus_ss_in),
	.ss_dout (cpus_ss_out),
	.addr_hi (), .vma(), .hsm(),
	.irq1_n  (1'b1), .tiq_n(1'b1),
	.vda(), .vpa(), .vpb(), .mlb(), .emu(), .mx(),
	.abort_n (1'b1),
	.ind(), .map_n(),
	.opc_xf_i(b_sdt), .opc_perm_i({3'd7, 3'd5, 3'd6, 3'd4, 3'd3, 3'd2, 3'd1, 3'd0}), .opc_cond_i(1'b0), .opc_amask_i(16'd0)
);

wire s_wr    = ce_snd & ~srw;
// wtennis and cookrace: the sound ROM also at 0200-0FFF (E200-EFFF; init_wtennis, init_cookrace)
wire s_romlo = (b_wtn | b_ckr) & (sa[15:12] == 4'd0) & (sa[11:9] != 3'd0);
// audio_map (btime and the others) / disco_audio_map (disco, protenn: RAM 0000-03FF, AY1 data 4000,
// address 5000, AY2 data 6000, address 7000, latch 8000 (write = acknowledge), ROM F000)
wire s_ram   = g_dsc ? (sa[15:10] == 6'd0) : ((sa[15:13] == 3'd0) & ~s_romlo);
wire s_ay1d  = g_dsc ? (sa[15:12] == 4'h4) : (sa[15:13] == 3'd1);
wire s_ay1a  = g_dsc ? (sa[15:12] == 4'h5) : (sa[15:13] == 3'd2);
wire s_ay2d  = g_dsc ? (sa[15:12] == 4'h6) : (sa[15:13] == 3'd3);
wire s_ay2a  = g_dsc ? (sa[15:12] == 4'h7) : (sa[15:13] == 3'd4);
wire s_latch = g_dsc ? (sa[15:12] == 4'h8) : (sa[15:13] == 3'd5);
wire s_nmien = !g_dsc & (sa[15:13] == 3'd6);       // C000-DFFF write: NMI enable
wire s_rom   = g_dsc ? (sa[15:12] == 4'hF) : (sa[15:13] == 3'd7);

// =========================================================================
// Board registers: writes
// =========================================================================
// AY writes: from the sound CPU, or from the main CPU on the scregg boards (address_data_w)
wire ay1_wa = g_scr ? (eg_ay & (ma[1:0] == 2'd0)) : (s_wr & s_ay1a);
wire ay1_wd = g_scr ? (eg_ay & (ma[1:0] == 2'd1)) : (s_wr & s_ay1d);
wire ay2_wa = g_scr ? (eg_ay & (ma[1:0] == 2'd2)) : (s_wr & s_ay2a);
wire ay2_wd = g_scr ? (eg_ay & (ma[1:0] == 2'd3)) : (s_wr & s_ay2d);
wire [7:0] ay_dat = g_scr ? mdo : sdo;
wire ay1_wr = ay1_wd & ay1_act;
wire ay2_wr = ay2_wd & ay2_act;

// main CPU writes of each map
wire wr_flip_bt = m_wr & bt_io & (ma[2:0] == 3'd2);                         // 4002
reg  [8:0] vcnt_p;
always @(posedge clk) vcnt_p <= vcnt;
wire line8 = (vcnt != vcnt_p) && (vcnt[2:0] == 3'd0);                         // every 8 lines
wire wr_flip_ck = m_wr & ((ln_io8 & (ma[1:0] == 2'd1)) | (ck_io & (ma[2:0] == 3'd0)) | (bj_io & (ma[2:0] == 3'd1))) &
                  dsw_port[6];
                                                                            // 8001 / E000, cocktail
wire wr_bgctl   = m_wr & bt_io & (ma[2:0] == 3'd4);                         // 4004
wire wr_cbank   = m_wr & ln_io8 & (ma[1:0] == 2'd3);                        // 8003
wire wr_bgscr   = m_wr & ((b_tis & bt_io & (ma[2:0] == 3'd5)) | (zr_io & (ma[2:0] == 3'd4)) | bj_scr1);  // 4005 / 9804 / 5800
wire wr_zbgc    = m_wr & ((zr_io & (ma[2:0] == 3'd5)) | bj_scr0);           // 9805 / 5400: bnj_scroll[0]
wire wr_zscr    = m_wr & zr_io & !ma[2];                                    // 9800-9803
wire wr_zvctl   = m_wr & zr_vctl;                                           // 9000
wire wr_dvctl   = m_wr & ds_vbl;                                            // 9C00 (disco)
wire wr_latch   = m_wr & ((bt_io & (ma[2:0] == 3'd3)) | (ln_io9 & (ma[1:0] == 2'd2)) | (zr_io & (ma[2:0] == 3'd6)) | (g_dsc & (ma == 16'h9A00)) | (bj_io & (ma[2:0] == 3'd2)) |
                          (ck_io & (ma[2:0] == 3'd1)));                     // 4003 / 9002 / E001

// mmonkey protection: a write of 0 at +000 runs the command with the main CPU held:
//   0 = BCD sum of the two numbers of +D00-D05 into +D00-D02 (6 digits, one per clock; a digit of
//       10-15 counts with its value, as in MAME's sum), 1 = index of the first entry of the
//       table (+F00-FFF, main RAM 3E00-3EFF) equal to +E00 (one entry per clock).
wire        wr_prot = m_wr & ln_prot;
reg   [1:0] prot_st = 2'd0;    // 0 idle, 1 search, 2 sum
reg   [8:0] pidx;              // search: next table entry to read
reg         pq_v, pfound;
reg   [7:0] pq_i;              // search: entry whose byte the RAM gives now
reg   [2:0] pdig;              // sum: digit 0..5
reg   [1:0] pcarry;
wire  [3:0] pa_n = prot_src[{1'b0, pdig[2:1], pdig[0], 2'b00} +: 4];          // digit of the first number
wire  [3:0] pb_n = prot_src[24 + {pdig[2:1], pdig[0], 2'b00} +: 4];     // digit of the second
wire  [5:0] psum = {2'b00, pa_n} + {2'b00, pb_n} + {4'b0000, pcarry};  // 0..33
wire  [1:0] pc_nx = (psum >= 6'd30) ? 2'd3 : (psum >= 6'd20) ? 2'd2 : (psum >= 6'd10) ? 2'd1 : 2'd0;
wire  [5:0] pd_nx = psum - {1'b0, pc_nx, 3'b000} - {3'b000, pc_nx, 1'b0};             // psum - 10 * carry

always @(posedge clk) begin
	if (reset) begin
		palette     <= {16{8'hFF}};      // inverted: black, like the pens before the first write
		soundlatch  <= 8'd0;
		snd_pending <= 1'b0;
		snd_nmi_en  <= 1'b0;
		flip        <= 1'b0;
		bgctl       <= 8'd0;
		main_irq    <= 1'b0;
		coin_prev   <= 2'b00;
		ay1_reg     <= 4'd0;  ay1_act <= 1'b1;
		ay2_reg     <= 4'd0;  ay2_act <= 1'b1;
		charbank    <= 8'd0;
		wtn_fc30    <= 1'b0;
		prot_cmd    <= 8'd0;
		prot_val    <= 8'd0;
		prot_ret    <= 8'd0;
		prot_src    <= 48'd0;
		bgscroll    <= 8'd0;
		zscr        <= 32'd0;
		zpal        <= 2'd0;
		dpal        <= 2'd0;
		sprram      <= 256'd0;
		prot_st     <= 2'd0;
		prot_busy   <= 1'b0;
	end else if (regs_ld) begin
		{palette, soundlatch, snd_pending, snd_nmi_en, flip, bgctl, main_irq, coin_prev,
		 ay1_reg, ay1_act, ay2_reg, ay2_act,
		 charbank, wtn_fc30, prot_cmd, prot_val, prot_ret, prot_src, bgscroll, zscr, zpal, dpal, sprram} <= regs_ss;
		prot_st   <= 2'd0;
		prot_busy <= 1'b0;
	end else begin
		// main CPU
		if (m_wr && m_pal) palette[ma[3:0]*8 +: 8] <= mdo;
		if (wr_flip_bt || wr_flip_ck) flip <= mdo[0];
		if (wr_bgctl) bgctl    <= mdo;
		if (wr_cbank) charbank <= mdo;
		if (wr_bgscr) bgscroll <= mdo;
		if (wr_zbgc)  bgctl    <= mdo;
		if (wr_zscr)  zscr[ma[1:0]*8 +: 8] <= mdo;
		if (wr_zvctl) begin zpal <= mdo[5:4]; if (dsw_port[6]) flip <= mdo[7]; end
		if (wr_dvctl) begin dpal <= mdo[3:2]; if (!dsw_port[6]) flip <= mdo[0]; end
		if (m_wr && ds_spr) sprram[ma[4:0]*8 +: 8] <= mdo;
		if (wr_latch) begin
			soundlatch  <= mdo;
			snd_pending <= 1'b1;
		end else if (ce_snd && s_latch && (g_dsc ? !srw : srw))   // disco: separate acknowledge
			snd_pending <= 1'b0;
		if (m_rd && b_wtn && (ma == 16'hC15F)) wtn_fc30 <= 1'b1;

		// coin (btime only): IRQ on the rising edge, released when the CPU reads the vector
		coin_prev <= coin;
		if ((g_btm | b_zor | g_dsc) && |(coin & ~coin_prev)) main_irq <= 1'b1;
		else if (ce_main && mrw && (ma == 16'hFFFE) && !g_scr) main_irq <= 1'b0;
		// scregg boards: IRQ line = scanline bit 3, set every 8 lines (scregg_interrupt), cleared by the ack
		if (g_scr && line8 && !paused_safe) main_irq <= vcnt[3];   // frozen with the game while paused
		else if (g_scr && eg_ack) main_irq <= 1'b0;
		if (eg_vctl) flip <= mdo[0];

		// mmonkey protection
		if (wr_prot) begin
			case (ma[11:8])
				4'h0: if (ma[7:0] == 8'h00 && mdo == 8'h00) begin
					if (prot_cmd == 8'd0) begin
						prot_st <= 2'd2;  prot_busy <= 1'b1;  pdig <= 3'd0;  pcarry <= 2'd0;
					end else if (prot_cmd == 8'd1) begin
						prot_st <= 2'd1;  prot_busy <= 1'b1;  pidx <= 9'd0;  pq_v <= 1'b0;  pfound <= 1'b0;
					end
				end
				4'hC: if (ma[7:0] == 8'h00) prot_cmd <= mdo;
				4'hE: if (ma[7:0] == 8'h00) prot_val <= mdo;
				4'hD: if (ma[7:0] < 8'h06)  prot_src[ma[2:0]*8 +: 8] <= mdo;
				default: ;
			endcase
		end
		if (prot_st == 2'd1) begin                     // search
			pq_v <= !pidx[8];
			pq_i <= pidx[7:0];
			if (!pidx[8]) pidx <= pidx + 9'd1;
			if (pq_v && !pfound && (mram_q == prot_val)) begin
				prot_ret <= pq_i;
				pfound   <= 1'b1;
			end
			if (pidx[8] && pq_v) begin prot_st <= 2'd0; prot_busy <= 1'b0; end
		end else if (prot_st == 2'd2) begin            // sum
			prot_src[{1'b0, pdig[2:1], pdig[0], 2'b00} +: 4] <= pd_nx[3:0];
			pcarry <= pc_nx;
			pdig   <= pdig + 3'd1;
			if (pdig == 3'd5) begin prot_st <= 2'd0; prot_busy <= 1'b0; end
		end

		// sound CPU
		if (s_wr && s_nmien && !g_lnc && !b_zor && !g_dsc) snd_nmi_en <= sdo[0];
		if (ay1_wa) begin ay1_reg <= ay_dat[3:0]; ay1_act <= (ay_dat[7:4] == 4'd0); end
		if (ay2_wa) begin ay2_reg <= ay_dat[3:0]; ay2_act <= (ay_dat[7:4] == 4'd0); end
	end
end

// =========================================================================
// Memories
// =========================================================================
wire [7:0] mrom_raw;
btime_dpram #(.DW(8), .AW(15), .NW(24576)) u_rom_main (
	.clk(clk),
	.cen_a(1'b1), .addr_a(m_romaddr[14:0]), .d_a(8'd0), .we_a(1'b0), .q_a(mrom_raw),
	.cen_b(1'b1), .addr_b(dl_addr[14:0]), .d_b(dl_data), .we_b(dl_main), .q_b()
);
// wtennis: FC30 reads 0 once C15F has been read (MAME's wtennis_reset_hack_r, as a flag)
reg wtn_zero;
always @(posedge clk) wtn_zero <= b_wtn & wtn_fc30 & (ma == 16'hFC30);
// tisland: A2B6, B4B7, B586 and B787 read 0x24 (BIT zp), done here, never in the ROM file.
// All four follow the same sequence "STA $EF / NOP / xx zp / BPL-BVC": in the ROM they hold 33, 23, 73
// and E3 (illegal NMOS opcodes), while the same sequence elsewhere holds 24 (B366 BIT $C7 / BMI, BA2B
// BIT $5B / BVS) and the same zero-page bytes are tested with BIT elsewhere ($1D at A2C5, $5B at BA2B).
// MAME's init_tisland patches only A2B6 (BIT there in the cassette version); the other three were found
// by tracing the program (docs/btime_driver_boards.md section 5). They are the only illegal opcodes in
// the executed code.
reg tis_a2b6;
always @(posedge clk) tis_a2b6 <= b_tis & ((ma == 16'hA2B6) | (ma == 16'hB4B7) | (ma == 16'hB586) | (ma == 16'hB787));
// zoar: D50A-D511 read 0xEA (NOP; MAME's init_zoar)
reg zor_nop;
always @(posedge clk) zor_nop <= b_zor & (ma >= 16'hD50A) & (ma <= 16'hD511);
assign mrom_q = wtn_zero ? 8'h00 : tis_a2b6 ? 8'h24 : zor_nop ? 8'hEA : mrom_raw;

btime_dpram #(.DW(8), .AW(12)) u_rom_snd (
	.clk(clk),
	.cen_a(1'b1), .addr_a(sa[11:0]), .d_a(8'd0), .we_a(1'b0), .q_a(srom_q),
	.cen_b(1'b1), .addr_b(dl_addr[11:0]), .d_b(dl_data), .we_b(dl_snd), .q_b()
);

// --- main RAM 16 KB (port B unused). During a protection search (main CPU held) port A reads
// the mmonkey table at 3E00-3EFF. ---
wire        mram_we_g;
wire [13:0] mram_a_g;
wire  [7:0] mram_d_g;
wire [13:0] mram_a_in = (prot_st == 2'd1) ? {6'b111110, pidx[7:0]} : m_ramaddr;
ss_ram_adaptor #(.WIDTH(8), .WIDTHAD(14), .SS_IDX(SS_IDX_MRAM)) u_ss_mram (
	.clk(clk),
	.wren_in(m_wr & m_ram), .addr_in(mram_a_in), .wdata_in(mdo),
	.wren_out(mram_we_g), .addr_out(mram_a_g), .wdata_out(mram_d_g),
	.q_in(mram_q), .ssbus(ss_mram)
);
btime_dpram #(.DW(8), .AW(14)) u_mram (
	.clk(clk),
	.cen_a(1'b1), .addr_a(mram_a_g), .d_a(mram_d_g), .we_a(mram_we_g), .q_a(mram_q),
	.cen_b(1'b0), .addr_b(14'd0), .d_b(8'd0), .we_b(1'b0), .q_b()
);

// --- video RAM and colour RAM 1 KB each (port A: CPU and savestate, port B: copy into the snapshot) ---
wire  [9:0] v_addr;
wire  [7:0] v_vram_q, v_cram_q;

wire        vram_we_g, cram_we_g;
wire  [9:0] vram_a_g, cram_a_g;
wire  [7:0] vram_d_g, cram_d_g;
ss_ram_adaptor #(.WIDTH(8), .WIDTHAD(10), .SS_IDX(SS_IDX_VRAM)) u_ss_vram (
	.clk(clk),
	.wren_in(m_wr & m_vram_w), .addr_in(m_vaddr), .wdata_in(mdo),
	.wren_out(vram_we_g), .addr_out(vram_a_g), .wdata_out(vram_d_g),
	.q_in(vram_q), .ssbus(ss_vram)
);
ss_ram_adaptor #(.WIDTH(8), .WIDTHAD(10), .SS_IDX(SS_IDX_CRAM)) u_ss_cram (
	.clk(clk),
	.wren_in(m_cram_we), .addr_in(m_vaddr), .wdata_in(m_cram_d),
	.wren_out(cram_we_g), .addr_out(cram_a_g), .wdata_out(cram_d_g),
	.q_in(cram_q), .ssbus(ss_cram)
);
// Port B of the video and colour RAM: only the copy into the snapshot below.
wire [7:0] snap_vram_d, snap_cram_d;
// (declared here, before the RAM instances that use them; see the snapshot block below)
reg  [8:0]  hcnt_d;
reg  [10:0] snap_cnt  = 11'd0;
reg         snap_busy = 1'b0;
reg         snap_we   = 1'b0;
reg  [9:0]  snap_wa;
reg [127:0] palette_v = {16{8'hFF}};   // black until the first copy, as the palette at reset
reg         flip_v    = 1'b0;
reg   [7:0] bgctl_v   = 8'd0;
reg   [7:0] bgscroll_v = 8'd0;
reg  [31:0] zscr_v = 32'd0;
reg   [1:0] zpal_v = 2'd0;
reg   [1:0] dpal_v = 2'd0;
reg [255:0] sprram_v = 256'd0;
btime_dpram #(.DW(8), .AW(10)) u_vram (
	.clk(clk),
	.cen_a(1'b1), .addr_a(vram_a_g), .d_a(vram_d_g), .we_a(vram_we_g), .q_a(vram_q),
	.cen_b(1'b1), .addr_b(snap_cnt[9:0]), .d_b(8'd0), .we_b(1'b0), .q_b(snap_vram_d)
);
btime_dpram #(.DW(8), .AW(10)) u_cram (
	.clk(clk),
	.cen_a(1'b1), .addr_a(cram_a_g), .d_a(cram_d_g), .we_a(cram_we_g), .q_a(cram_q),
	.cen_b(1'b1), .addr_b(snap_cnt[9:0]), .d_b(8'd0), .we_b(1'b0), .q_b(snap_cram_d)
);
// --- background RAM 1 KB (cookrace D400-D7FF): same grid as the video RAM (32 x 32 of 8 x 8),
// same snapshot, read by the video at the same address as the characters ---
wire        bgr_we_g;
wire  [9:0] bgr_a_g;
wire  [7:0] bgr_d_g, snap_bgr_d, v_bgr_q;
ss_ram_adaptor #(.WIDTH(8), .WIDTHAD(10), .SS_IDX(SS_IDX_BRAM)) u_ss_bram (
	.clk(clk),
	.wren_in(m_wr & (ck_bgr | bj_bgr)), .addr_in(bj_bgr ? {1'b0, ma[8:0]} : ma[9:0]), .wdata_in(mdo),
	.wren_out(bgr_we_g), .addr_out(bgr_a_g), .wdata_out(bgr_d_g),
	.q_in(bgr_q), .ssbus(ss_bram)
);
btime_dpram #(.DW(8), .AW(10)) u_bgr (
	.clk(clk),
	.cen_a(1'b1), .addr_a(bgr_a_g), .d_a(bgr_d_g), .we_a(bgr_we_g), .q_a(bgr_q),
	.cen_b(1'b1), .addr_b(snap_cnt[9:0]), .d_b(8'd0), .we_b(1'b0), .q_b(snap_bgr_d)
);

// --- Snapshot of the video state, taken where MAME draws ---
// MAME draws the whole frame once, at the start of the vertical blanking (screen_update at
// line 248), from the RAM as it is at that instant. The game redraws the screen (and the sprite
// table, in row 0 of the video RAM) during the visible lines when it changes screen in the
// attract mode, and it starts writing the video RAM as soon as it sees VBLANK. Both renderers
// draw the next frame from a copy of the video RAM, the colour RAM, the palette and the video
// registers that equals the live state at the first clock of line 248, as MAME does.
//
// The copy must be INSTANT at that clock, not a copy that starts there: copying 1,024 bytes
// takes 1,024 clocks, 32 cycles of the CPU, and the writes the game makes right after VBLANK
// would land in the copy only for the addresses not copied yet (a sprite table half old and
// half new). So the copy runs during line 247 and, for the whole of line 247, every CPU write
// goes into the live RAM and into the copy (write-through, port B of the copy); a byte copied
// in the same clock as a CPU write to it, or read in the clock of a CPU write to it, is not
// overwritten by the copy. At the first clock of line 248 the copy equals the live RAM; from
// then on it stands still until the next line 247. Lines prepared during line 247 are not
// visible, so the port B writes of line 247 do not touch the picture.
// The CPU keeps working on the live RAM; the copy is not part of the savestate (it is taken
// again at every line 247, the video runs also while paused).
wire copy_start = (hcnt == 9'd0) && (hcnt_d != 9'd0) && (vcnt == 9'd247);
wire snap_start = (hcnt == 9'd0) && (hcnt_d != 9'd0) && (vcnt == 9'd248);
wire snap_win   = (vcnt == 9'd247);
wire vram_wt    = snap_win & vram_we_g;          // CPU (or savestate) write mirrored into the copy
wire cram_wt    = snap_win & cram_we_g;
wire bgr_wt     = snap_win & bgr_we_g;
reg        vram_wt_d, cram_wt_d, bgr_wt_d;
reg  [9:0] vram_a_d,  cram_a_d,  bgr_a_d;
always @(posedge clk) begin
	hcnt_d    <= hcnt;
	snap_we   <= snap_busy;
	snap_wa   <= snap_cnt[9:0];
	vram_wt_d <= vram_wt;  vram_a_d <= vram_a_g;
	cram_wt_d <= cram_wt;  cram_a_d <= cram_a_g;
	bgr_wt_d  <= bgr_wt;   bgr_a_d  <= bgr_a_g;
	if (copy_start) begin
		snap_busy <= 1'b1;
		snap_cnt  <= 11'd0;
	end else if (snap_busy) begin
		snap_cnt <= snap_cnt + 11'd1;
		if (snap_cnt[9:0] == 10'd1023) snap_busy <= 1'b0;
	end
	if (snap_start) begin
		palette_v <= palette;
		flip_v    <= flip;
		bgctl_v   <= bgctl;
		bgscroll_v <= bgscroll;
		zscr_v    <= zscr;
		zpal_v    <= zpal;
		dpal_v    <= dpal;
		sprram_v  <= sprram;
	end
end
// the copy writes byte snap_wa read one clock earlier: skip it if the CPU wrote that byte in the
// clock of the read (the read gave the old value) or writes it now (its value is newer)
wire vsnap_we = snap_we & ~(vram_wt_d && (vram_a_d == snap_wa)) & ~(vram_wt && (vram_a_g == snap_wa));
wire csnap_we = snap_we & ~(cram_wt_d && (cram_a_d == snap_wa)) & ~(cram_wt && (cram_a_g == snap_wa));
btime_dpram #(.DW(8), .AW(10)) u_vram_snap (
	.clk(clk),
	.cen_a(1'b1), .addr_a(snap_wa), .d_a(snap_vram_d), .we_a(vsnap_we), .q_a(),
	.cen_b(1'b1), .addr_b(vram_wt ? vram_a_g : v_addr), .d_b(vram_d_g), .we_b(vram_wt), .q_b(v_vram_q)
);
btime_dpram #(.DW(8), .AW(10)) u_cram_snap (
	.clk(clk),
	.cen_a(1'b1), .addr_a(snap_wa), .d_a(snap_cram_d), .we_a(csnap_we), .q_a(),
	.cen_b(1'b1), .addr_b(cram_wt ? cram_a_g : v_addr), .d_b(cram_d_g), .we_b(cram_wt), .q_b(v_cram_q)
);
wire bsnap_we = snap_we & ~(bgr_wt_d && (bgr_a_d == snap_wa)) & ~(bgr_wt && (bgr_a_g == snap_wa));
btime_dpram #(.DW(8), .AW(10)) u_bgr_snap (
	.clk(clk),
	.cen_a(1'b1), .addr_a(snap_wa), .d_a(snap_bgr_d), .we_a(bsnap_we), .q_a(),
	.cen_b(1'b1), .addr_b(bgr_wt ? bgr_a_g : v_bgr_addr), .d_b(bgr_d_g), .we_b(bgr_wt), .q_b(v_bgr_q)
);

// --- sound RAM 1 KB ---
wire        sram_we_g;
wire  [9:0] sram_a_g;
wire  [7:0] sram_d_g;
ss_ram_adaptor #(.WIDTH(8), .WIDTHAD(10), .SS_IDX(SS_IDX_SRAM)) u_ss_sram (
	.clk(clk),
	.wren_in(s_wr & s_ram), .addr_in(sa[9:0]), .wdata_in(sdo),
	.wren_out(sram_we_g), .addr_out(sram_a_g), .wdata_out(sram_d_g),
	.q_in(sram_q), .ssbus(ss_sram)
);
btime_dpram #(.DW(8), .AW(10)) u_sram (
	.clk(clk),
	.cen_a(1'b1), .addr_a(sram_a_g), .d_a(sram_d_g), .we_a(sram_we_g), .q_a(sram_q),
	.cen_b(1'b1), .addr_b(10'd0), .d_b(8'd0), .we_b(1'b0), .q_b()
);

// --- graphics ROMs: one BRAM per plane ---
wire [12:0] gfx1_addr;
wire [11:0] gfx2_addr;
wire  [9:0] v_bgr_addr;          // background RAM address of the video (cookrace: = v_addr)
wire [11:0] bgmap_addr;
wire  [7:0] gfx1_q [0:2];
wire  [7:0] gfx2_q [0:2];
wire  [7:0] gfx3_q [0:2];
wire  [7:0] chr_q  [0:2];        // port B of gfx1: graphics RAM of disco/protenn (CPU read)
wire  [7:0] bgmap_q;

// gfx1: ROM loaded by the download, or (disco, protenn) graphics RAM written by the main CPU at
// 2000-7FFF; port B is the download / CPU port and the savestate port (one slave per plane)
wire        g1_we_in [0:2];
wire        g1_we_g  [0:2];
wire [12:0] g1_a_g   [0:2];
wire  [7:0] g1_d_g   [0:2];
wire [12:0] g1_a_in  = ioctl_download ? gfx1_rel[12:0] : chr_off[12:0];
// rockduck: gfx1 0x2000-0x5FFF stored bitswapped (init_rockduck: bitswap<8>(x, 2,0,3,6,1,4,7,5)), done here
wire        rdk_sw   = b_rdk && (gfx1_rel[14:13] != 2'd0);
wire  [7:0] dl_g1    = rdk_sw ? {dl_data[2], dl_data[0], dl_data[3], dl_data[6], dl_data[1], dl_data[4], dl_data[7], dl_data[5]}
                              : dl_data;
wire  [7:0] g1_d_in  = ioctl_download ? dl_g1 : mdo;
assign g1_we_in[0] = (dl_gfx1 && (gfx1_rel[14:13] == 2'd0)) || (m_wr && ds_chr && (chr_off[14:13] == 2'd0));
assign g1_we_in[1] = (dl_gfx1 && (gfx1_rel[14:13] == 2'd1)) || (m_wr && ds_chr && (chr_off[14:13] == 2'd1));
assign g1_we_in[2] = (dl_gfx1 && (gfx1_rel[14:13] == 2'd2)) || (m_wr && ds_chr && (chr_off[14:13] == 2'd2));
ss_ram_adaptor #(.WIDTH(8), .WIDTHAD(13), .SS_IDX(SS_IDX_CHR0)) u_ss_chr0 (
	.clk(clk), .wren_in(g1_we_in[0]), .addr_in(g1_a_in), .wdata_in(g1_d_in),
	.wren_out(g1_we_g[0]), .addr_out(g1_a_g[0]), .wdata_out(g1_d_g[0]), .q_in(chr_q[0]), .ssbus(ss_chr0)
);
ss_ram_adaptor #(.WIDTH(8), .WIDTHAD(13), .SS_IDX(SS_IDX_CHR1)) u_ss_chr1 (
	.clk(clk), .wren_in(g1_we_in[1]), .addr_in(g1_a_in), .wdata_in(g1_d_in),
	.wren_out(g1_we_g[1]), .addr_out(g1_a_g[1]), .wdata_out(g1_d_g[1]), .q_in(chr_q[1]), .ssbus(ss_chr1)
);
ss_ram_adaptor #(.WIDTH(8), .WIDTHAD(13), .SS_IDX(SS_IDX_CHR2)) u_ss_chr2 (
	.clk(clk), .wren_in(g1_we_in[2]), .addr_in(g1_a_in), .wdata_in(g1_d_in),
	.wren_out(g1_we_g[2]), .addr_out(g1_a_g[2]), .wdata_out(g1_d_g[2]), .q_in(chr_q[2]), .ssbus(ss_chr2)
);

genvar gi;
generate
	for (gi = 0; gi < 3; gi = gi + 1) begin : g_gfx
		btime_dpram #(.DW(8), .AW(13)) u_gfx1 (
			.clk(clk),
			.cen_a(1'b1), .addr_a(gfx1_addr), .d_a(8'd0), .we_a(1'b0), .q_a(gfx1_q[gi]),
			.cen_b(1'b1), .addr_b(g1_a_g[gi]), .d_b(g1_d_g[gi]), .we_b(g1_we_g[gi]), .q_b(chr_q[gi])
		);
		btime_dpram #(.DW(8), .AW(12)) u_gfx2 (
			.clk(clk),
			.cen_a(1'b1), .addr_a(gfx2_addr), .d_a(8'd0), .we_a(1'b0), .q_a(gfx2_q[gi]),
			// planes of 0x800 (btime, cookrace, tisland, zoar) or halves of 0x1000 (bnj_tile16layout)
			.cen_b(1'b1), .addr_b(g_bnj ? gfx2_rel[11:0] : {1'b0, gfx2_rel[10:0]}), .d_b(dl_data),
			.we_b(dl_gfx2 && (g_bnj ? (gfx2_rel[12] == gi) : (gfx2_rel[12:11] == gi))), .q_b()
		);
		// gfx3: sprites of tisland and zoar (gfx_zoar), read at the sprite address of gfx1
		btime_dpram #(.DW(8), .AW(13)) u_gfx3 (
			.clk(clk),
			.cen_a(1'b1), .addr_a(gfx1_addr), .d_a(8'd0), .we_a(1'b0), .q_a(gfx3_q[gi]),
			.cen_b(1'b1), .addr_b(gfx3_rel[12:0]), .d_b(dl_data),
			.we_b(dl_gfx3 && (gfx3_rel[14:13] == gi)), .q_b()
		);
	end
endgenerate

btime_dpram #(.DW(8), .AW(12)) u_bgmap (
	.clk(clk),
	.cen_a(1'b1), .addr_a(bgmap_addr), .d_a(8'd0), .we_a(1'b0), .q_a(bgmap_q),
	.cen_b(1'b1), .addr_b(dl_addr[11:0]), .d_b(dl_data), .we_b(dl_bgmap), .q_b()
);

// =========================================================================
// CPU data in (memory data is stable long before the cen that closes the cycle)
// =========================================================================
wire [7:0] dsw1_v = {vblank_beam, dsw_port[6:0]};      // DSW1 bit 7 is VBLANK on every board
reg  [7:0] prot_q;
always @(*) begin
	case (ma[11:8])
		4'hE:    prot_q = (ma[7:0] == 8'h00) ? prot_ret : 8'h00;
		4'hD:    prot_q = (ma[7:0] < 8'h03)  ? prot_src[ma[1:0]*8 +: 8] : 8'h00;
		default: prot_q = 8'h00;                     // +000: status, always 0 (as in MAME)
	endcase
end

always @(*) begin
	if      (m_rom)                         mdi = mrom_q;
	else if (ln_prot)                       mdi = prot_q;    // table +F00-FFF write only: reads 0
	else if (m_ram)                         mdi = mram_q;
	else if (m_pal)                         mdi = palette[ma[3:0]*8 +: 8];
	else if (m_vram)                        mdi = vram_q;
	else if (m_cram)                        mdi = cram_q;
	else if (ck_bgr | bj_bgr)               mdi = bgr_q;
	// Bump 'n' Jump 1000-1004
	else if (bj_io && ma[2:0] == 3'd0)      mdi = dsw1_v;
	else if (bj_io && ma[2:0] == 3'd1)      mdi = dsw_port[15:8];
	else if (bj_io && ma[2:0] == 3'd2)      mdi = p1_port;
	else if (bj_io && ma[2:0] == 3'd3)      mdi = p2_port;
	else if (bj_io && ma[2:0] == 3'd4)      mdi = sys_port;
	// Scrambled Egg / Dommy
	else if (eg_io && ma[2:0] == 3'd0)      mdi = dsw1_v;
	else if (eg_io && ma[2:0] == 3'd1)      mdi = dsw_port[15:8];
	else if (eg_io && ma[2:0] == 3'd2)      mdi = p1_port;
	else if (eg_io && ma[2:0] == 3'd3)      mdi = p2_port;
	else if (ds_chr)                        mdi = chr_q[chr_off[14:13]];
	else if (ds_spr)                        mdi = sprram[ma[4:0]*8 +: 8];
	// Disco / Pro Tennis 9000-9C00 (DSW1 is a full byte, VBLANK on its own port)
	else if (ds_sys)                        mdi = sys_port;
	else if (ds_p1)                         mdi = p1_port;
	else if (ds_p2)                         mdi = p2_port;
	else if (ds_dsw1)                       mdi = dsw_port[7:0];
	else if (ds_dsw2)                       mdi = dsw_port[15:8];
	else if (ds_vbl)                        mdi = {vblank_beam, 7'h7F};
	// btime 4000-4004
	else if (bt_io && ma[2:0] == 3'd0)      mdi = p1_port;
	else if (bt_io && ma[2:0] == 3'd1)      mdi = p2_port;
	else if (bt_io && ma[2:0] == 3'd2)      mdi = sys_port;
	else if (bt_io && ma[2:0] == 3'd3)      mdi = dsw1_v;
	else if (bt_io && ma[2:0] == 3'd4)      mdi = dsw_port[15:8];
	// Lock'n'Chase 8000-8001, 9000-9002
	else if (ln_io8 && ma[1:0] == 2'd0)     mdi = dsw1_v;
	else if (ln_io8 && ma[1:0] == 2'd1)     mdi = dsw_port[15:8];
	else if (ln_io9 && ma[1:0] == 2'd0)     mdi = p1_port;
	else if (ln_io9 && ma[1:0] == 2'd1)     mdi = p2_port;
	else if (ln_io9 && ma[1:0] == 2'd2)     mdi = sys_port;
	// Cook Race E000 (and E300), E001-E004
	else if (ck_dsw1)                       mdi = dsw1_v;
	else if (ck_io && ma[2:0] == 3'd1)      mdi = dsw_port[15:8];
	else if (ck_io && ma[2:0] == 3'd2)      mdi = p1_port;
	else if (ck_io && ma[2:0] == 3'd3)      mdi = p2_port;
	else if (ck_io && ma[2:0] == 3'd4)      mdi = sys_port;
	// Zoar 9800-9804 (DSW1 bit 7 = NOT VBLANK, zoar_dsw1_read)
	else if (zr_io && ma[2:0] == 3'd0)      mdi = {~vblank_beam, dsw_port[6:0]};
	else if (zr_io && ma[2:0] == 3'd1)      mdi = dsw_port[15:8];
	else if (zr_io && ma[2:0] == 3'd2)      mdi = p1_port;
	else if (zr_io && ma[2:0] == 3'd3)      mdi = p2_port;
	else if (zr_io && ma[2:0] == 3'd4)      mdi = sys_port;
	else                                    mdi = 8'h00;
end

always @(*) begin
	if      (s_rom | s_romlo)      sdi = srom_q;
	else if (s_ram)                sdi = sram_q;
	else if (s_latch)              sdi = soundlatch;
	else                           sdi = 8'h00;
end

// =========================================================================
// Sound
// =========================================================================
// two AY-3-8910: rmAY38910 (rm_Chip/Audio/rmYamahaSSG_PSG). Register latch and write pulse from the
// bus decode above; outputs: the level of each channel (0..15; btime_audio turns it into the amplitude
// measured on MAME's output), one sample pulse every 8 clock enables. Savestate: 16 words per chip through ss_chip_slave, with the chip stopped (paused divider).
wire [3:0] la1, lb1, lc1, la2, lb2, lc2;
wire       ay_sample;
wire  [3:0] ay1_ssa,  ay2_ssa;
wire [31:0] ay1_ssw,  ay2_ssw, ay1_ssr, ay2_ssr;
wire        ay1_sswe, ay2_sswe;

rmAY38910 u_ay1 (
	.clk(clk), .rst_n(~reset), .clk_en(ce_ay),
	.addr(ay1_reg), .wr(ay1_wr), .din(ay_dat), .dout(),
	.sound(), .a(), .b(), .c(), .lvl_a(la1), .lvl_b(lb1), .lvl_c(lc1), .sample(ay_sample),
	.ioa_in(8'hFF), .ioa_out(ay1_ioa), .ioa_oe(ay1_ioa_oe), .iob_in(8'hFF), .iob_out(), .iob_oe(),
	.ss_addr(ay1_ssa), .ss_wdata(ay1_ssw), .ss_we(ay1_sswe), .ss_rdata(ay1_ssr)
);

rmAY38910 u_ay2 (
	.clk(clk), .rst_n(~reset), .clk_en(ce_ay),
	.addr(ay2_reg), .wr(ay2_wr), .din(ay_dat), .dout(),
	.sound(), .a(), .b(), .c(), .lvl_a(la2), .lvl_b(lb2), .lvl_c(lc2), .sample(),
	.ioa_in(8'hFF), .ioa_out(), .ioa_oe(), .iob_in(8'hFF), .iob_out(), .iob_oe(),
	.ss_addr(ay2_ssa), .ss_wdata(ay2_ssw), .ss_we(ay2_sswe), .ss_rdata(ay2_ssr)
);

ss_chip_slave #(.SS_IDX(SS_IDX_AY1), .AW(4)) u_ss_ay1 (
	.clk(clk), .rst(reset), .ss_addr(ay1_ssa), .ss_wdata(ay1_ssw), .ss_we(ay1_sswe), .ss_rdata(ay1_ssr), .ssbus(ss_ay1)
);
ss_chip_slave #(.SS_IDX(SS_IDX_AY2), .AW(4)) u_ss_ay2 (
	.clk(clk), .rst(reset), .ss_addr(ay2_ssa), .ss_wdata(ay2_ssw), .ss_we(ay2_sswe), .ss_rdata(ay2_ssr), .ssbus(ss_ay2)
);

// OSD volume: 0 = default (100 %), 1 = mute, 2.. = percentage
function [11:0] osd_gain;
	input [3:0] sel;
	case (sel)
		4'd0:  osd_gain = 12'd256;
		4'd1:  osd_gain = 12'd0;
		4'd2:  osd_gain = 12'd64;    // 25%
		4'd3:  osd_gain = 12'd128;   // 50%
		4'd4:  osd_gain = 12'd192;   // 75%
		4'd5:  osd_gain = 12'd256;   // 100%
		4'd6:  osd_gain = 12'd320;   // 125%
		4'd7:  osd_gain = 12'd384;   // 150%
		4'd8:  osd_gain = 12'd512;   // 200%
		4'd9:  osd_gain = 12'd640;   // 250%
		4'd10: osd_gain = 12'd768;   // 300%
		4'd11: osd_gain = 12'd1024;  // 400%
		4'd12: osd_gain = 12'd1280;  // 500%
		4'd13: osd_gain = 12'd1792;  // 700%
		4'd14: osd_gain = 12'd2560;  // 1000%
		default: osd_gain = 12'd256;
	endcase
endfunction

reg [11:0] gain1_r, gain2_r;
always @(posedge clk) begin
	gain1_r <= osd_gain(osd_sel_ay1);
	gain2_r <= osd_gain(osd_sel_ay2);
end

wire signed [15:0] snd;
btime_audio u_audio (
	.clk(clk), .reset(reset), .sample(ay_sample),
	.la1(la1), .lb1(lb1), .lc1(lc1), .la2(la2), .lb2(lb2), .lc2(lc2),
	.gain1(gain1_r), .gain2(gain2_r), .plain(b_zor | g_scr), .ay3m(b_zor),
	.audio(snd)
);
assign audio_l = snd;
assign audio_r = snd;

// =========================================================================
// Video
// =========================================================================
// video of each board (docs/btime_driver_boards.md §3):
//   palette 0 = RAM, inverted BGR 233 (btime); 1 = PROM, R in bits 0-2 (cookrace, btime_palette);
//   2 = PROM, R in bits 7-5 (Lock'n'Chase family, lnc_palette);
//   sprites: top line = 240 - Y - yadj, with flip Y + fadj - yadj (draw_sprites): btime and
//   cookrace yadj 1 fadj 0, lnc 1 and 2, wtennis and mmonkey (screen_update_eggs) 0 and 0;
//   bg8: cookrace background, 8 x 8 tiles of gfx2 from the background RAM, pens 8-15
wire   [1:0] pal_mode = (b_ckr | b_zor | g_dsc | g_scr) ? 2'd1 : g_lnc ? 2'd2 : 2'd0;
// zoar: 16 of the 64 entries, the window of the palette bank (chars and sprites (P+1)*8, background
// P*8, P = 2 x zpal): entries 0-7 = background (pen bit 3 = 0), 8-15 = foreground
wire   [5:0] pw = b_zor ? {zpal_v, 4'd0} : g_dsc ? {1'b0, dpal_v, 3'd0} : 6'd0;
wire [127:0] prom_v   = {prom[pw+15], prom[pw+14], prom[pw+13], prom[pw+12], prom[pw+11], prom[pw+10], prom[pw+9], prom[pw+8],
                         prom[pw+7],  prom[pw+6],  prom[pw+5],  prom[pw+4],  prom[pw+3],  prom[pw+2],  prom[pw+1], prom[pw+0]};
wire [127:0] pal_vec  = (pal_mode == 2'd0) ? palette_v : prom_v;
wire         spr_yadj = ~(b_wtn | b_mmk | g_dsc | g_bnj | g_scr);
wire         spr_fadj = b_lnc | b_zor;         // 1 = 2 lines

btime_video u_video (
	.clk(clk), .reset(reset),
	.hcnt(hcnt), .vcnt(vcnt), .hblank(hblank), .vblank(vblank),
	.rot_en(rot_en), .rot_ccw(rot_ccw), .rot_px(rot_px),
	.rot_hblank(rot_hblank), .rot_vblank(rot_vblank), .core_flip(core_flip),
	.pal_mode(pal_mode), .spr_yadj(spr_yadj), .spr_fadj(spr_fadj), .bg8(b_ckr), .bgr_q(v_bgr_q),
	.bnj(g_bnj), .bgr_addr(v_bgr_addr),
	.spr_g3(b_tis | b_zor), .bg16(b_tis), .bg_pen8(~(b_tis | b_zor)), .bgscroll(bgscroll_v),
	.fg_pen8(b_zor), .zoar(b_zor), .zscr(zscr_v), .sprm(g_dsc), .sprram(sprram_v),
	.flip(flip_v), .bgctl(bgctl_v), .palette(pal_vec),
	.layer_chr_en(layer_chr_en), .layer_bg_en(layer_bg_en), .layer_spr_en(layer_spr_en),
	.vram_addr(v_addr), .vram_q(v_vram_q), .cram_q(v_cram_q),
	.gfx1_addr(gfx1_addr), .gfx1_q0(gfx1_q[0]), .gfx1_q1(gfx1_q[1]), .gfx1_q2(gfx1_q[2]),
	.gfx3_q0(gfx3_q[0]), .gfx3_q1(gfx3_q[1]), .gfx3_q2(gfx3_q[2]),
	.gfx2_addr(gfx2_addr), .gfx2_q0(gfx2_q[0]), .gfx2_q1(gfx2_q[1]), .gfx2_q2(gfx2_q[2]),
	.bgmap_addr(bgmap_addr), .bgmap_q(bgmap_q),
	.rgb(rgb_out)
);

endmodule
