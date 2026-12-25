derive_pll_clocks
derive_clock_uncertainty

# core specific constraints — Burger Time (generic part, shared with the other rm cores)

# ============================================================
# HDMI OSD (framework sys/osd.v): gp_outr (HPS strobe, h2f domain) -> osd|bcnt (blanking
# counter of the OSD, video domain). An HPS -> OSD crossing of CONFIG (not timing-critical).
set_false_path -from [get_registers {*gp_outr*}] -to [get_registers {*_osd|bcnt*}]

# CONFIG/STATUS HPS -> core (asynchronous, static during the game). They change only when
# the user touches the OSD: an asynchronous crossing, NOT a runtime path.
set_false_path -from [get_registers {*hps_io|status*}]
set_false_path -from [get_registers {*gp_outr*}] -to [get_registers {*cfg_custom*}]

# FALSE_PATH from the global reset: reset_hold_cnt drives ONLY `wire reset`, quasi-static
# (it counts down at boot, then stays 0). No single-cycle setup requirement.
set_false_path -from [get_registers {*reset_hold_cnt[*]}]

# ============================================================
# SAVESTATE: multicycle paths CONFINED, never blanket.
#
# A `-from` without `-to` covers EVERY path leaving those registers, including the ones
# that end in the game logic. On those an `-hold 7` is FALSE and allows the fitter to skew
# them: green timing analysis and a core that does not start.
#
# So the multicycle paths are closed inside the savestate subsystem: source AND
# destination must be there. The save/load stream advances only during save/restore, with
# the game stopped, so inside that fence the multicycle is true.
set_multicycle_path -setup \
	-from [get_registers {*u_save_state|* *memory_stream|* *u_ss_ddr_gate|* *u_ss_mgr|*}] \
	-to   [get_registers {*u_save_state|* *memory_stream|* *u_ss_ddr_gate|* *u_ss_mgr|*}] 8
set_multicycle_path -hold \
	-from [get_registers {*u_save_state|* *memory_stream|* *u_ss_ddr_gate|* *u_ss_mgr|*}] \
	-to   [get_registers {*u_save_state|* *memory_stream|* *u_ss_ddr_gate|* *u_ss_mgr|*}] 7

# No other multicycle paths. Blanket `-from X -to X` constraints on whole CPU or sound
# instances include paths where launch and latch are NOT both clock-enable gated: on those an
# `-hold 7` is FALSE and leads to an unstable boot. If timing ever needs closing, multicycle
# paths go only on registers verified to be clock-enable gated, never blanket, never `-hold` on
# paths with a full-clock endpoint.
