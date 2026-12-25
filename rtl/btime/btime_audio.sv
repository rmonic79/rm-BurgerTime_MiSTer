// SPDX-License-Identifier: GPL-3.0-or-later
/*  BurgerTime_MiSTer — mix of the two AY-3-8910, the filter of channel 2A, the output high-pass.
    Author: Umberto Parisi (rmonic79)

    Board reference: reference/btime.cpp, btime_sound_discrete (values of the schematics):
      - channels 1A, 1B, 1C, 2B, 2C summed directly;
      - channel 2A through a multiple-feedback band-pass: R51 = 5k (input), R50 = 10k (to ground),
        R49 = 47k (feedback), C = 68 nF + 68 nF. f0 = 187 Hz, Q = 1.8775;
      - op-amp mixer, then the coupling to the speaker (a first-order high-pass).

    The band-pass is a state-variable filter, updated once per AY sample (sample of rmAY38910,
    one every 8 clock enables: 187.5 kHz), in 5 clock steps:
      low  += F * band
      high  = in - low - Qi * band
      band += F * high
    with F = 2 sin(pi f0 / fs) = 0.0062662 (411 / 65536), Qi = 1 / Q = 0.53262 (34906 / 65536).

    Weights of the three groups and the output high-pass: from the OUTPUT of MAME, not from its
    source (MiSTer_Utility/Audio_Compare, config btime, 2026-12-05): all 19 sounds of the game
    (5 tunes, 14 effects) replayed on this module, final output against MAME's final output.
      - high-pass: MAME's output has the bass of a first-order high-pass; on the effects the corner
        measures anywhere in 470..600 Hz with the same residual (0.8 dB): 530 Hz here;
      - weights, in units of one AY level (0..255), so that each group has MAME's level:
        AY1 A, B, C 164; AY2 B, C 185; filtered 2A 1002 (measured again on 2026-12-25 with rmAY38910
        and the level curve of MAME below).
    Level of each channel: rmAY38910 gives the exact level (0..15) of each channel; the amplitude of
    each level comes from the OUTPUT of MAME too (Audio_Compare, mame/sweep_vol_btime.py, track 103,
    2026-12-25): a tone on channel A of AY1, volume 15 down to 0, amplitude of each step relative to
    volume 15 (x100): 0, 2.38, 3.09, 4.02, 5.45, 7.49, 9.94, 15.75, 19.13, 29.74, 39.22, 49.31, 61.44,
    72.62, 87.17, 100. Here on 10 bits (volume 15 = 1023), in units of 1/4 of the old 8-bit level so
    that the weights keep their scale.
*/

module btime_audio (
	input                    clk,
	input                    reset,
	input                    sample,     // sample pulse of rmAY38910 (AY1)

	input              [3:0] la1, lb1, lc1, // channel levels of rmAY38910 (lvl_a/b/c, 0..15)
	input              [3:0] la2, lb2, lc2,
	input             [11:0] gain1,      // 256 = 100 %
	input             [11:0] gain2,
	input                    plain,      // zoar, scregg boards: the six channels summed, no 2A filter, DC removal only
	input                    ay3m,       // AY at 3 MHz (zoar): its samples at 375 kHz, else 187.5 kHz

	output reg signed [15:0] audio
);

// amplitude of each level, from MAME's output (see above)
function [9:0] amp(input [3:0] l);
	case (l)
		4'd0 : amp = 10'd0;
		4'd1 : amp = 10'd24;
		4'd2 : amp = 10'd32;
		4'd3 : amp = 10'd41;
		4'd4 : amp = 10'd56;
		4'd5 : amp = 10'd77;
		4'd6 : amp = 10'd102;
		4'd7 : amp = 10'd161;
		4'd8 : amp = 10'd196;
		4'd9 : amp = 10'd304;
		4'd10: amp = 10'd401;
		4'd11: amp = 10'd504;
		4'd12: amp = 10'd628;
		4'd13: amp = 10'd743;
		4'd14: amp = 10'd892;
		4'd15: amp = 10'd1023;
	endcase
endfunction
wire [9:0] a1 = amp(la1), b1 = amp(lb1), c1 = amp(lc1);
wire [9:0] a2 = amp(la2), b2 = amp(lb2), c2 = amp(lc2);

localparam signed [17:0] F_Q16  = 18'sd411;
localparam signed [17:0] QI_Q16 = 18'sd34906;

// 27 bits: the input is at most 255 x 2^16 (2^24), band at most ~1.9 x that, high below 2^26;
// 27 x 18 bits is one DSP block (a 32 x 18 product did not meet 96 MHz).
reg signed [26:0] low, band, high;
reg signed [44:0] prod;
reg        [2:0]  step;
reg               sample_d;

wire signed [26:0] x_in = {3'd0, a2, 14'd0};             // a2 / 4 in units of the old 8-bit level

always @(posedge clk) begin
	sample_d <= sample;
	if (reset) begin
		low  <= 27'sd0;
		band <= 27'sd0;
		high <= 27'sd0;
		step <= 3'd0;
	end else begin
		case (step)
			3'd0: if (sample & ~sample_d) begin prod <= band * F_Q16;  step <= 3'd1; end
			3'd1: begin low  <= low + 27'(prod >>> 16); prod <= band * QI_Q16; step <= 3'd2; end
			3'd2: begin high <= x_in - low - 27'(prod >>> 16);               step <= 3'd3; end
			3'd3: begin prod <= high * F_Q16;                               step <= 3'd4; end
			3'd4: begin band <= band + 27'(prod >>> 16);                    step <= 3'd0; end
			default: step <= 3'd0;
		endcase
	end
end

// mix: weights of the groups (wires, so that the audio bench reads them)
wire signed [11:0] w_d1 = 12'sd164;     // AY1 A, B, C        (2026-12-25, with the level curve of MAME)
wire signed [11:0] w_d2 = 12'sd185;     // AY2 B, C
wire signed [11:0] w_f  = 12'sd1002;    // filtered 2A (integer part of band)

// sums of 10-bit voltages: 4 x the old 8-bit units; the filtered term is scaled by 4 too and the
// mix is divided by 4 more below (>>> 12 instead of >>> 10)
wire       [11:0] d1 = {2'd0, a1} + {2'd0, b1} + {2'd0, c1};
wire       [11:0] d2 = {2'd0, b2} + {2'd0, c2} + (plain ? {2'd0, a2} : 12'd0);
wire signed [15:0] bp = {{5{band[26]}}, band[26:16]};        // integer part, about +-500

reg  signed [23:0] m1, m2;
reg  signed [36:0] mix;
always @(posedge clk) begin
	m1  <= w_d1 * $signed({12'd0, d1});
	m2  <= plain ? (w_d1 * $signed({12'd0, d2})) : (w_d2 * $signed({12'd0, d2}) + ((w_f * bp) <<< 2));
	mix <= m1 * $signed({1'b0, gain1}) + m2 * $signed({1'b0, gain2});
end

// output high-pass, first order, at the AY sample rate (187.5 kHz), on the wide mix (before the
// 16-bit saturation: the AY levels are unipolar, the direct sum carries a large DC):
//   y = a (y + x - x_prev),  a = exp(-2 pi 530 / 187500) = 0.98240 = 64382 / 65536
// It also takes the DC out (no separate DC filter).
// plain: only the DC out, 10 Hz at the AY sample rate: 375 kHz (zoar, 3 MHz) 65525 / 65536,
// 187.5 kHz (scregg boards, 1.5 MHz) 65514 / 65536
wire signed [17:0] HP_A = plain ? (ay3m ? 18'sd65525 : 18'sd65514) : 18'sd64382;

wire signed [36:0] mix_s = mix >>> 12;          // x gain / 256, / 4, / 4 (10-bit inputs)
wire signed [23:0] hp_x  = (mix_s >  37'sd8388607) ? 24'sd8388607 :
                           (mix_s < -37'sd8388608) ? -24'sd8388608 : mix_s[23:0];
reg  signed [23:0] hp_xp;                       // x of the previous sample
reg  signed [40:0] hp_d;                        // y + x - x_prev, 16 fraction bits
reg  signed [40:0] hp_y;                        // y, 16 fraction bits
reg  signed [58:0] hp_p;
reg         [1:0]  hp_st;
always @(posedge clk) begin
	if (reset) begin
		hp_xp <= 24'sd0;
		hp_y  <= 41'sd0;
		hp_st <= 2'd0;
	end else begin
		case (hp_st)
			2'd0: if (sample & ~sample_d) begin
				hp_d  <= hp_y + ((41'(hp_x) - 41'(hp_xp)) <<< 16);
				hp_xp <= hp_x;
				hp_st <= 2'd1;
			end
			2'd1: begin hp_p <= hp_d * HP_A;          hp_st <= 2'd2; end
			2'd2: begin hp_y <= 41'(hp_p >>> 16);     hp_st <= 2'd0; end
			default: hp_st <= 2'd0;
		endcase
	end
end

wire signed [24:0] hp_o  = 25'(hp_y >>> 16);
wire signed [15:0] out16 = (hp_o >  25'sd32767) ? 16'sd32767 :
                           (hp_o < -25'sd32768) ? -16'sd32768 : hp_o[15:0];

always @(posedge clk) audio <= out16;

endmodule
