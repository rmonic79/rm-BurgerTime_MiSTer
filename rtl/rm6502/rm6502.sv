// This file is part of rm6502, a MOS 6502 family core in SystemVerilog.
// Copyright (c) 2026 Umberto Parisi (rmonic79)
//
// rm6502 is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
// License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any
// later version. It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the
// implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for
// more details: LICENSE in the root of the repository, or <https://www.gnu.org/licenses/>.
//
// A commercial license, for use without the obligations of the GPL (for example in closed-source products), is
// available from the author, who can also be contacted for other licensing needs.

// rm6502 -- 6502 core: NMOS (docs/01-nmos.md, docs/06-integration.md), 65C02 (docs/02-cmos.md,
// parameter CMOS), HuC6280 CPU (docs/03-huc6280.md, parameter HUC; timer, interrupts and ports are
// in rm6280) and 65816 (docs/04-65816.md, parameter C816: block g_816 with its own datapath, at the
// end).
//
// One cen pulse = one bus cycle. The microstate `st` tells which kind of cycle is in progress; at
// the close of the cycle the address and the type of the next one are written. The ALU works in the
// cycle AFTER the last one of the instruction (the T0 of the next), on registers rb and m, with the
// q commands prepared in the cycle before: no path goes through both the decode and the sum. The
// same adder does the index sums.
// addr + 1, addr - 1, addr + offset have their own adder (ladd, hadd), which serves PC, S, pointers
// and vectors.

module rm6502 #(
  parameter bit         DECIMAL   = 1'b1,    // docs/06-integration.md §2
  parameter bit         HAS_ROR   = 1'b1,
  parameter logic [7:0] ANE_MAGIC = 8'hEE,
  parameter logic [7:0] LXA_MAGIC = 8'hEE,
  parameter bit         CMOS        = 1'b0,  // 1 = 65C02 (docs/02-cmos.md); ANE_MAGIC, LXA_MAGIC n/a
  parameter bit         HAS_BITS    = 1'b0,  // RMB, SMB, BBR, BBS, only with CMOS
  parameter bit         HAS_WAI_STP = 1'b0,  // WAI, STP, only with CMOS
  parameter bit         HUC         = 1'b0,  // 1 = HuC6280 (docs/03-huc6280.md, docs/06-integration.md §4); requires CMOS = 1
  parameter bit         VDC_WAIT    = 1'b1,  // HuC6280: an internal cycle after every 1FE000-1FE7FF access
  parameter bit         C816        = 1'b0,  // 1 = 65816 (docs/04-65816.md, docs/06-integration.md §5); requires HUC = 0
  parameter bit         CE02        = 1'b0,  // 1 = 65CE02 (docs/05-65ce02-4510.md, docs/06-integration.md §7); requires CMOS = HAS_BITS = 1
  parameter bit         MAP         = 1'b0,  // 1 = 4510, CPU side: 5C = MAP and mapper (docs/06-integration.md §8); requires CE02 = 1
  // opcode transform at fetch (docs/06-integration.md §9): NMOS and
  // CMOS core only
  parameter bit          OPC_XF    = 1'b0,   // 1 = the fetched opcode goes via OPC_PERM if the condition holds
  parameter logic [23:0] OPC_PERM  = {3'd7, 3'd6, 3'd5, 3'd4, 3'd3, 3'd2, 3'd1, 3'd0},  // [3k+2:3k] = input of bit k
  parameter bit          OPC_COND  = 1'b0,   // 0 = any fetch; 1 = only if F = 1 and (addr & OPC_AMASK) == OPC_AMASK
  parameter logic [15:0] OPC_AMASK = 16'h0000,
  // 1 = the same transform, set at run time by the opc_*_i ports instead of the four parameters above
  // (docs/06-integration.md §9); NMOS and CMOS core only, not together with OPC_XF = 1
  parameter bit          OPC_RT    = 1'b0,
  parameter logic [3:0] PORT      = 4'd0     // only 0: the 6510 port is in rm6510, rm6508
) (
  input  logic        clk,
  input  logic        cen,
  input  logic        rst,
  output logic [15:0] addr,
  output logic        rw,
  output logic        sync,
  output logic [7:0]  data_out,
  input  logic [7:0]  data_in,
  input  logic        irq_n,
  input  logic        nmi_n,
  input  logic        so_n,
  input  logic        rdy,
  input  logic        ss_load,
  input  logic [rm6502_pkg::rm6502_ss_width_z(PORT, HUC, C816, CE02, OPC_XF | OPC_RT, MAP)-1:0] ss_din,
  output logic [rm6502_pkg::rm6502_ss_width_z(PORT, HUC, C816, CE02, OPC_XF | OPC_RT, MAP)-1:0] ss_dout,
  // HuC6280 (docs/06-integration.md §4); with HUC = 0 they are 0, 1, 1 and the inputs do not matter
  output logic [7:0]  addr_hi,
  output logic        vma,
  output logic        hsm,
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic        irq1_n,
  input  logic        tiq_n,
  /* verilator lint_on UNUSEDSIGNAL */
  // 65816 (docs/06-integration.md §5); with C816 = 0: vda = vma, vpa = sync, vpb = mlb = emu = 1,
  // mx = 11
  output logic        vda,
  output logic        vpa,
  output logic        vpb,
  output logic        mlb,
  output logic        emu,
  output logic [1:0]  mx,
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic        abort_n,
  /* verilator lint_on UNUSEDSIGNAL */
  // docs/06-integration.md §6: 1 in the data cycle of LDA (zp),Y (B1) and STA (zp),Y (91), for
  // every variant
  output logic        ind,
  // docs/06-integration.md §8: MAP/, 0 on accesses to a mapped block (4510); with MAP = 0 it is 1
  output logic        map_n,
  // opcode transform set at run time (OPC_RT = 1, docs/06-integration.md §9): as OPC_XF, OPC_PERM,
  // OPC_COND, OPC_AMASK. Static configuration: changed only with rst = 1, and rst stays 1 for at least
  // 2 clk ticks after the change. With OPC_RT = 0 they are not used (tie them to 0).
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic        opc_xf_i,
  input  logic [23:0] opc_perm_i,
  input  logic        opc_cond_i,
  input  logic [15:0] opc_amask_i
  /* verilator lint_on UNUSEDSIGNAL */
);

  import rm6502_pkg::*;

  // Open divergence in docs/01-nmos.md: taken branch with page crossing, line low only in
  // T0. 1 = as in docs/01-nmos.md §6 ([V65]: T2, and also T0); 0 = T2 only.
  localparam bit BR_POLL_T0 = 1'b1;

  // The published width must be the width of the state: if it is not (or if PORT asks for
  // the port that does not exist) the replication is zero bits wide and elaboration stops.
  /* verilator lint_off UNUSEDPARAM */
  localparam logic SS_CHECK =
    {((rm6502_ss_width_h(PORT, HUC) == $bits(rm6502_ss_t) + (HUC ? $bits(rm6502_ssh_t) : 0)) &&
      (PORT == 4'd0) && (!HUC || CMOS) && (!C816 || !HUC) &&
      (!CE02 || (CMOS && HAS_BITS && !HAS_WAI_STP && !HUC && !C816)) &&
      (!OPC_XF || (!HUC && !C816 && !CE02)) && (!MAP || CE02) &&
      (!OPC_RT || (!HUC && !C816 && !CE02 && !OPC_XF)) ? 1 : 0){1'b1}};
  localparam int unsigned SSW = rm6502_ss_width_z(PORT, HUC, C816, CE02, OPC_XF | OPC_RT, MAP);
  // core with its own datapath (65816 or 65CE02): addr, rw, sync, data, ind and chain come from
  // there
  localparam bit KX = C816 | CE02;
  /* verilator lint_on UNUSEDPARAM */

  // ---------------------------------------------------------------------------
  // State
  // ---------------------------------------------------------------------------
  logic [7:0]   a, x, y, s;
  logic [15:0]  pc;
  logic         p_n, p_v, p_d, p_i, p_z, p_c;
  logic [7:0]   ir, m, rb;
  (* syn_encoding = "user" *) logic [4:0] st;
  logic         cy, intr, res, nmi_l, nmi_p, irq_s, so_l;
  rm6502_exec_t q;

  rm6502_ss_t   si, so;
  assign si = rm6502_ss_t'(ss_din[$bits(rm6502_ss_t)-1:0]);

  always_comb begin
    so.a     = a;
    so.x     = x;
    so.y     = y;
    so.s     = s;
    so.pc    = pc;
    so.p     = {p_n, p_v, p_d, p_i, p_z, p_c};
    so.ir    = ir;
    so.m     = m;
    so.rb    = rb;
    so.addr  = addr;
    so.st    = st;
    so.rw    = rw;
    so.sync  = sync;
    so.cy    = cy;
    so.intr  = intr;
    so.res   = res;
    so.nmi_l = nmi_l;
    so.nmi_p = nmi_p;
    so.irq_s = irq_s;
    so.so_l  = so_l;
    so.q     = q;
  end
  assign ss_dout[$bits(rm6502_ss_t)-1:0] = KX ? ss_k[$bits(rm6502_ss_t)-1:0] : so;

  // rst wins over everything, ss_load wins over cen; rdy stops only reads (65C02: writes too)
  logic ld, adv, smp;
  assign ld  = ss_load & ~rst;
  assign adv = HUC ? adv_h : (CMOS ? (cen & ~rst & ~ss_load & rdy) : (cen & ~rst & ~ss_load & (rdy | ~rw)));
  assign smp = cen & ~ss_load;

  // ---------------------------------------------------------------------------
  // Decode (valid from T1 up to and including the next T0). The row is registered: the incoming
  // opcode is decoded at the close of T0, at the same instant IR is loaded. So row = decode(ir)
  // always holds, and the decode is not on the cycle paths. On savestate load the row is
  // recomputed from the IR of the chain: it adds no bits to the chain.
  // The register holds row ^ decode(00): at power-on IR and register are 0, and the row is
  // decode(00), like IR. The second decode has a constant input: it costs no logic.
  // ---------------------------------------------------------------------------
  /* verilator lint_off UNUSEDSIGNAL */
  rm6502_row_t row, row_d, row0;   // the group is not needed by the NMOS core
  /* verilator lint_on UNUSEDSIGNAL */
  logic [$bits(rm6502_row_t)-1:0] row_q;
  logic [7:0]  dec_op, xf_d;
  assign dec_op = ld ? si.ir : (xf_d & {8{~intr}});
  rm6502_decode #(.HAS_ROR(HAS_ROR), .CMOS(CMOS), .HAS_BITS(HAS_BITS), .HAS_WAI_STP(HAS_WAI_STP), .HUC(HUC))
    u_dec (.opcode(dec_op), .row(row_d));
  rm6502_decode #(.HAS_ROR(HAS_ROR), .CMOS(CMOS), .HAS_BITS(HAS_BITS), .HAS_WAI_STP(HAS_WAI_STP), .HUC(HUC))
    u_dec0 (.opcode(8'h00), .row(row0));
  assign row = rm6502_row_t'(row_q ^ row0);

  logic       cl_read, cl_write, cl_rmw, cl_jmp, cl_jsr, cl_rti, cl_rts, cl_brk, cl_br, cl_jam, cl_stk;
  logic [3:0] mode;
  logic [1:0] fam, idx;
  logic       is_sh, is_mag, indexed;

  assign cl_read  = (row.cls == RM_CL_READ);
  assign cl_write = (row.cls == RM_CL_WRITE);
  assign cl_rmw   = (row.cls == RM_CL_RMW);
  assign cl_jmp   = (row.cls == RM_CL_JMP);
  assign cl_jsr   = (row.cls == RM_CL_JSR);
  assign cl_rts   = (row.cls == RM_CL_RTS);
  assign cl_rti   = (row.cls == RM_CL_RTI);
  assign cl_brk   = (row.cls == RM_CL_BRK);
  assign cl_br    = (row.cls == RM_CL_BRANCH);
  assign cl_jam   = (row.cls == RM_CL_JAM);
  assign cl_stk   = cl_jsr | cl_rts | cl_rti | cl_brk |
                    (row.cls == RM_CL_PUSH) | (row.cls == RM_CL_PULL);
  assign mode     = row.mode;
  assign fam      = mode[3:2];
  assign idx      = mode[1:0];
  assign indexed  = CMOS ? indexed_c : ((fam != 2'd0) & (idx != 2'd0));
  assign is_sh    = (row.alu == RM_ALU_SH);
  assign is_mag   = (row.alu == RM_ALU_MAG);

  // 65C02 (docs/02-cmos.md): these signals are computed by the g_cmos block, at the end. With
  // CMOS = 0 they have neither drivers nor readers (every use is a choice on the parameter) and
  // must NOT be tied to zero: the tie, although useless, changes the node order and hence the NMOS
  // fit (measured: + 0.8 ALM, - 0.45 ns). Quartus flags them with warning 10858 in the NMOS
  // configuration only.
  /* verilator lint_off UNUSEDSIGNAL */
  /* verilator lint_off UNDRIVEN */
  logic       tb;
  logic       ov, a_hold, z_c, cy_c, to_pc_c, to_dsum_c;
  logic       indexed_c, br_taken_c, poll_c, br2_hold_c, ad_m1_c, hcin_c, rd_on_c, rb_clr_c;
  logic       f_d_c, xq_c, t1_zp_c, pc_jmp_c, pc_en_c, m_en_c, rw_c;
  logic [8:0] lad_c, ha9_c;
  logic [4:0] ov_st;
  logic [7:0] rb_c, stv_c, m_c, rsl_c, rsl_h;
  logic       z_h;
  // HuC6280: computed by the g_huc block, with the same rules
  logic       adv_h, adv_se, use_idx_h, rd_on_h, wq_h, xq_h, tm_q, vkeep_h, nmi_clr_h, nmi_set_h;
  logic       a_en_h, x_en_h, y_en_h, s_en_h, pc_en_h, ir_en_h, m_en_h, rb_en_h, addr_en_h;
  logic       rw_h, sync_h, intr_h, poll_se;
  logic [7:0] a_h, x_h, y_h, s_h, m_h, rb_h, dout_h;
  logic [15:0] pc_h, addr_h;
  // 65816: computed by the g_816 block, with the same rules (next values of the core registers)
  logic [15:0] addr_k;
  logic        rw_k, sync_k, vda_k, vpa_k, vpb_k, mlb_k, emu_k;
  logic [7:0]  dout_k, bank_k;
  logic [1:0]  mx_k;
  logic [SSW-1:0] ss_k;
  logic        ind_h, ind_k;     // ind of HuC6280 (g_huc) and of 65816 or 65CE02 (g_816, g_ce02)
  logic [3:0]  ahi_e;            // 4510: A19-A16 after the mapper
  logic        mapn_e;           // 4510: MAP/
  logic [8:0] lad_h, ha9_h;
  logic [7:0] addr_hi_h;
  logic       vma_h, hsm_h;
  logic [4:0] st_h;
  logic       cy_h;
  /* verilator lint_on UNDRIVEN */
  /* verilator lint_on UNUSEDSIGNAL */

  // ---------------------------------------------------------------------------
  // Microstate
  // ---------------------------------------------------------------------------
  logic s_t0, s_t1, s_abh, s_rtsx, s_ptl, s_pth, s_fix, s_ea, s_wo, s_wn, s_psh, s_pw;
  logic s_pchw, s_pclw, s_sd, s_pl, s_pll, s_plh, s_vl, s_vh, s_jsrh, s_r0, s_br2, s_br3, s_zpi, s_wr;

  assign s_t0   = (st == RM_ST_T0);
  assign s_t1   = (st == RM_ST_T1);
  assign s_abh  = (st == RM_ST_ABH);
  assign s_rtsx = (st == RM_ST_RTSX);
  assign s_zpi  = (st == RM_ST_ZPI);
  assign s_ptl  = (st == RM_ST_PTL);
  assign s_pth  = (st == RM_ST_PTH);
  assign s_fix  = (st == RM_ST_FIX);
  assign s_ea   = (st == RM_ST_EA);
  assign s_wo   = (st == RM_ST_WO);
  assign s_wn   = (st == RM_ST_WN);
  assign s_wr   = (st == RM_ST_WR);
  assign s_psh  = (st == RM_ST_PSH);
  assign s_pw   = (st == RM_ST_PW);
  assign s_pchw = (st == RM_ST_PCHW);
  assign s_pclw = (st == RM_ST_PCLW);
  assign s_sd   = (st == RM_ST_SD);
  assign s_pl   = (st == RM_ST_PL);
  assign s_pll  = (st == RM_ST_PLL);
  assign s_plh  = (st == RM_ST_PLH);
  assign s_vl   = (st == RM_ST_VL);
  assign s_vh   = (st == RM_ST_VH);
  assign s_jsrh = (st == RM_ST_JSRH);
  assign s_r0   = (st == RM_ST_R0);
  assign s_br2  = (st == RM_ST_BR2);
  assign s_br3  = (st == RM_ST_BR3);

  // Branches (docs/01-nmos.md §2): the flag from bits 7..6, the value from bit 5
  logic br_flag, br_taken, br_cross;
  always_comb begin
    case (row.br)
      RM_BR_BPL, RM_BR_BMI: br_flag = p_n;
      RM_BR_BVC, RM_BR_BVS: br_flag = p_v;
      RM_BR_BCC, RM_BR_BCS: br_flag = p_c;
      default:              br_flag = p_z;
    endcase
  end
  assign br_taken = CMOS ? br_taken_c : (br_flag == ir[5]);   // HuC6280: as on the 65C02

  logic [4:0] nxt, ea_st;
  logic       nxt_t0;
  assign ea_st = cl_write ? RM_ST_WR : RM_ST_EA;

  always_comb begin
    case (st)
      RM_ST_T0:   nxt = RM_ST_T1;
      RM_ST_T1:
        case (row.cls)
          RM_CL_IMP:    nxt = RM_ST_T0;
          RM_CL_BRANCH: nxt = br_taken ? RM_ST_BR2 : RM_ST_T0;
          RM_CL_JAM:    nxt = RM_ST_J2;
          RM_CL_PUSH:   nxt = row.rd[4] ? RM_ST_PW : RM_ST_PSH;
          RM_CL_BRK:    nxt = RM_ST_PCHW;
          RM_CL_PULL, RM_CL_RTS, RM_CL_RTI, RM_CL_JSR: nxt = RM_ST_SD;
          default:
            case (fam)
              2'd0:    nxt = RM_ST_T0;
              2'd1:    nxt = (idx != 2'd0) ? RM_ST_ZPI : ea_st;
              2'd2:    nxt = RM_ST_ABH;
              default: nxt = idx[0] ? RM_ST_ZPI : (idx[1] ? RM_ST_PTL : RM_ST_ABH);
            endcase
        endcase
      RM_ST_ABH:  nxt = cl_jmp ? (fam[0] ? RM_ST_PTL : RM_ST_T0)
                               : ((idx != 2'd0) ? RM_ST_FIX : ea_st);
      RM_ST_ZPI:  nxt = fam[1] ? RM_ST_PTL : ea_st;
      RM_ST_PTL:  nxt = RM_ST_PTH;
      RM_ST_PTH:  nxt = cl_jmp ? RM_ST_T0 : (idx[1] ? RM_ST_FIX : ea_st);
      RM_ST_FIX:  nxt = cl_write ? RM_ST_WR : ((cl_read & ~cy) ? RM_ST_T0 : RM_ST_EA);
      RM_ST_EA:   nxt = cl_rmw ? RM_ST_WO : RM_ST_T0;
      RM_ST_WO:   nxt = RM_ST_WN;
      RM_ST_PW:   nxt = cl_brk ? RM_ST_VL : RM_ST_T0;
      RM_ST_PCHW: nxt = RM_ST_PCLW;
      RM_ST_PCLW: nxt = cl_jsr ? RM_ST_JSRH : RM_ST_PW;
      RM_ST_SD:   nxt = cl_jsr ? RM_ST_PCHW : (cl_rts ? RM_ST_PLL : RM_ST_PL);
      RM_ST_PL:   nxt = cl_rti ? RM_ST_PLL : RM_ST_T0;
      RM_ST_PLL:  nxt = RM_ST_PLH;
      RM_ST_PLH:  nxt = cl_rts ? RM_ST_RTSX : RM_ST_T0;
      RM_ST_VL:   nxt = RM_ST_VH;
      RM_ST_BR2:  nxt = br_cross ? RM_ST_BR3 : RM_ST_T0;
      RM_ST_J2:   nxt = RM_ST_J3;
      RM_ST_J3:   nxt = RM_ST_J4;
      RM_ST_J4:   nxt = RM_ST_J5;
      RM_ST_J5:   nxt = RM_ST_J5;
      default:    nxt = RM_ST_T0;  // R0, WN, WR, PSH, RTSX, JSRH, VH, BR3
    endcase
    if (CMOS) begin
      if (ov) nxt = ov_st;
    end
  end
  assign nxt_t0 = (nxt == RM_ST_T0);

  // ---------------------------------------------------------------------------
  // Interrupts (docs/01-nmos.md). irq_s and nmi_p carry the samples up to the previous cen,
  // i.e. up to phase 2 of the second-to-last cycle when the last one closes.
  // ---------------------------------------------------------------------------
  logic poll, intr_n, nmi_edge, so_edge;
  assign poll     = CMOS ? poll_c : (nmi_p | (irq_s & ~p_i));
  assign nmi_edge = smp & nmi_l & ~nmi_n;
  assign so_edge  = smp & ~rst & so_l & ~so_n;

  always_comb begin
    intr_n = intr;
    if (s_t1) begin
      if (nxt_t0 | cl_br) intr_n = poll;  // branch: the T0 sample (docs/01-nmos.md §6)
    end
    else if (s_vh)                intr_n = 1'b0;  // the first instruction of the handler executes
    else if (s_br3)               intr_n = poll | (BR_POLL_T0 & intr);
    else if (CMOS ? br2_hold_c : (s_br2 | s_r0)) intr_n = intr;
    else if (nxt_t0)              intr_n = poll;
  end

  // ---------------------------------------------------------------------------
  // Address adder
  // ---------------------------------------------------------------------------
  logic       pc_inc1, ad_p1, ad_m1, hcin, lco;
  logic [7:0] ad_op, ladd, hadd;

  assign pc_inc1 = (row.bytes != 2'd1) | (cl_brk & ~intr);
  assign ad_p1   = (s_t0 & ~intr) | (s_t1 & pc_inc1) | s_abh | s_rtsx | s_ptl |
                   (s_sd & ~cl_jsr) | s_pl | s_pll | s_vl | (st == RM_ST_J4);  // J4 = BBO
  assign ad_m1   = CMOS ? ad_m1_c : (s_pchw | s_pclw | s_pw | s_psh | (st == RM_ST_J2));

  always_comb begin
    ad_op = s_br2 ? m : {{7{ad_m1}}, ad_m1 | ad_p1};
    {lco, ladd} = HUC ? lad_h : (CMOS ? lad_c : ({1'b0, addr[7:0]} + {1'b0, ad_op}));
  end
  assign br_cross = lco ^ m[7];

  // High byte: carry into PC, page correction of indexes and branches, H + 1 of SHA...
  assign hcin = CMOS ? hcin_c : (((st[4:2] == 3'b000) & lco) | (s_br3 & ~m[7]) | (s_fix & (cy | is_sh)));
  // the extra bit at the bottom is the carry-in: this way the sum stays a single chain
  /* verilator lint_off UNUSEDSIGNAL */
  logic [8:0] ha9;
  /* verilator lint_on UNUSEDSIGNAL */
  assign ha9  = HUC ? ha9_h : CMOS ? ha9_c : ({addr[15:8], 1'b1} + {{8{s_br3 & m[7]}}, hcin});
  assign hadd = ha9[8:1];

  // ---------------------------------------------------------------------------
  // Register select (R) and operand rb
  // ---------------------------------------------------------------------------
  logic       use_idx, rd_on, sel_a, sel_x, sel_y, sel_s, rb_clr;
  logic [7:0] sel_am, r;

  assign use_idx = HUC ? use_idx_h : ((s_t1 | s_ptl) & indexed);
  assign rd_on   = HUC ? rd_on_h : (CMOS ? rd_on_c : (~use_idx & ~(s_ea & cl_rmw)));
  assign sel_a   = rd_on & row.rd[0];
  assign sel_x   = (rd_on & row.rd[1]) | (use_idx & idx[0]);
  assign sel_y   = (rd_on & row.rd[2]) | (use_idx & idx[1]);
  assign sel_s   = rd_on & row.rd[3];

  // ANE and LXA: A | constant = the constant's bits at 1 do not look at A (docs/01-nmos.md §7)
  assign sel_am = {8{sel_a}} & ~({8{is_mag}} & (row.rd[1] ? ANE_MAGIC : LXA_MAGIC));
  assign r = (a | ~sel_am) & (x | {8{~sel_x}}) & (y | {8{~sel_y}}) & (s | {8{~sel_s}});

  // rb = 0 where the sum must give m (addresses without index), and for INC in memory
  assign rb_clr = CMOS ? rb_clr_c :
                  ((s_t1 & fam[1] & (idx == 2'd0)) | (s_ptl & ~idx[1]) | s_pclw | s_vl | s_pll |
                  (s_ea & cl_rmw & (row.rmw == RM_RMW_INC)));

  // Data to write: R, with H + 1 for SHA, SHS, SHX, SHY (docs/01-nmos.md §7)
  logic [7:0] stv;
  assign stv = CMOS ? stv_c : (r & (hadd | {8{~is_sh}}));

  // ---------------------------------------------------------------------------
  // ALU: two-digit sum (docs/01-nmos.md §2), logic, shifts, decimal correction
  // ---------------------------------------------------------------------------
  logic [7:0] b, sum, lg, v, rsl;
  logic       cin, lc, hc, hco, dd, dadd, lge, hge, cshift;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [5:0] lo6, hi6;
  /* verilator lint_on UNUSEDSIGNAL */
  logic       q_sum, q_right, lo5, hi5, l6, la, h6, ha, c_add;

  assign q_sum   = (q.d == 2'd3);
  assign q_right = (q.d == 2'd2);

  assign b    = (m & {8{q.l[1]}}) ^ {8{q.l[0]}};
  assign cin  = q.k | (q.fl[4] & p_c);          // ADC and SBC are the sums that affect V
  assign dd   = q.fl[4] & p_d & DECIMAL;
  assign dadd = dd & ~q.l[0];

  always_comb begin
    lo6 = {1'b0, rb[3:0], 1'b1} + {1'b0, b[3:0], cin};
    lc  = lo6[5];
    lge = lc | (lo6[4] & (lo6[3] | lo6[2]));
    hc  = HUC ? (dadd ? lge : ((dd & q_sum & q.l[0]) ? (lc & ~(lo6[4] & (lo6[3] | lo6[2]))) : lc))
              : (dadd ? lge : lc);
    hi6 = {1'b0, rb[7:4], 1'b1} + {1'b0, b[7:4], hc};
    hco = hi6[5];
    hge = hco | (hi6[4] & (hi6[3] | hi6[2]));
    sum = {hi6[4:1], lo6[4:1]};
  end
  assign c_add = HUC ? (dadd ? hge : ((dd & q_sum & q.l[0]) ? (hco & ~(hi6[4] & (hi6[3] | hi6[2]))) : hco))
                     : (dadd ? hge : hco);

  always_comb begin
    case (q.l)
      2'b10:   lg = rb & m;
      2'b01:   lg = rb | m;
      2'b11:   lg = rb ^ m;
      default: lg = rb;
    endcase
  end

  assign cshift = q.k & p_c;
  always_comb begin
    case (q.d)
      2'd0:    v = lg;
      2'd1:    v = {lg[6:0], cshift};
      2'd2:    v = {cshift, lg[7:1]};
      default: v = sum;
    endcase
  end

  // Per-digit correction: + 6 (ADC, ARR) or + 10 (SBC), modulo 16
  assign lo5 = lg[3] | (lg[2] & (lg[1] | lg[0]));
  assign hi5 = lg[7] | (lg[6] & (lg[5] | lg[4]));
  assign l6  = dd & (q_right ? lo5 : (q_sum & ~q.l[0] & lge));
  assign h6  = dd & (q_right ? hi5 : (q_sum & ~q.l[0] & hge));
  assign la  = dd & q_sum & q.l[0] & ~lc;
  assign ha  = dd & q_sum & q.l[0] & ~hco;

  function automatic logic [3:0] adj(input logic [3:0] n, input logic p6, input logic pa);
    adj[0] = n[0];
    adj[1] = n[1] ^ (p6 | pa);
    adj[2] = p6 ? (n[2] ^ ~n[1]) : (pa ? (n[2] ^ n[1]) : n[2]);
    adj[3] = p6 ? (n[3] ^ (n[2] | n[1])) : (pa ? (n[3] ^ ~(n[2] & n[1])) : n[3]);
  endfunction

  assign rsl = HUC ? rsl_h : CMOS ? rsl_c : {adj(v[7:4], h6, ha), adj(v[3:0], l6, la)};

  // Flags: N and Z from the value before correction (docs/01-nmos.md §2, §7)
  logic f_n, f_v, f_d, f_i, f_z, f_c, c_res;
  assign c_res = q_sum ? c_add : (q_right ? (q.fl[4] ? (dd ? hi5 : lg[7]) : lg[0]) : lg[7]);
  assign f_n   = q.src[0] ? m[7] : (CMOS ? rsl[7] : v[7]);   // 65C02: N and Z from the result
  assign f_v   = q.src[0] ? m[6] :
                 (q.src[1] ? q.set :
                 (q_sum ? (~(rb[7] ^ b[7]) & (rb[7] ^ sum[7])) : (lg[7] ^ lg[6])));
  assign f_d   = CMOS ? f_d_c : (q.src[0] ? m[3] : q.set);
  assign f_i   = q.src[0] ? m[2] : q.set;
  assign f_z   = (q.src == 2'b11) ? m[1] : (HUC ? z_h : (CMOS ? z_c : (v == 8'h00)));
  assign f_c   = q.src[1] ? (q.src[0] ? m[0] : q.set) : c_res;

  // ---------------------------------------------------------------------------
  // ALU commands for the next cycle
  // ---------------------------------------------------------------------------
  logic         xq, wq, sh_op;
  rm6502_exec_t q_n;

  // execution: after the last cycle; RTI takes P right after reading it, not at the end
  assign xq    = HUC ? xq_h : (CMOS ? xq_c : ((nxt_t0 & ~s_plh & ~s_r0) | s_pl));
  assign wq    = HUC ? wq_h : (s_ea & cl_rmw);
  assign sh_op = (row.rmw == RM_RMW_ASL) | (row.rmw == RM_RMW_ROL) |
                 (row.rmw == RM_RMW_LSR) | (row.rmw == RM_RMW_ROR);

  always_comb begin
    q_n   = '0;
    q_n.l = 2'b10;   // idle: rb + m, for the indexes
    if (CMOS) q_n.d = 2'd3;
    if (wq) begin
      // modify of the data in memory: rb = FF, or 00 for INC
      case (row.rmw)
        RM_RMW_ASL:  q_n.d = 2'd1;
        RM_RMW_ROL:  begin q_n.d = 2'd1; q_n.k = 1'b1; end
        RM_RMW_LSR:  q_n.d = 2'd2;
        RM_RMW_ROR:  begin q_n.d = 2'd2; q_n.k = 1'b1; end
        RM_RMW_INC:  begin q_n.d = 2'd3; q_n.k = 1'b1; end
        RM_RMW_DEC:  q_n.d = 2'd3;
        default:     q_n.d = 2'd0;  // PLACEHOLDER: no ROR, [TO VERIFY] (docs/06-integration.md §2)
      endcase
      q_n.fl[0] = sh_op;
      if (CMOS) begin
       if (tb) begin
        q_n.l     = (row.alu == RM_ALU_OR) ? 2'b01 : 2'b10;
        q_n.fl[1] = row.fl[1];
        q_n.src   = 2'b01;
        q_n.set   = 1'b1;
       end
      end
      if (HUC) begin
        if (tb) begin q_n.fl[5] = row.fl[5]; q_n.fl[4] = row.fl[4]; end   // TSB, TRB: N = M7, V = M6
      end
    end
    else if (xq) begin
      if (CMOS) q_n.d = 2'd0;
      case (row.alu)
        RM_ALU_OR:           q_n.l = 2'b01;
        RM_ALU_EOR:          q_n.l = 2'b11;
        RM_ALU_ADC:          q_n.d = 2'd3;
        RM_ALU_SBC:          begin q_n.l = 2'b11; q_n.d = 2'd3; end
        RM_ALU_CMP:          begin q_n.l = 2'b11; q_n.d = 2'd3; q_n.k = 1'b1; end
        RM_ALU_R, RM_ALU_SH: q_n.l = 2'b00;
        default:             q_n.l = 2'b10;
      endcase
      if (!cl_rmw) begin
        case (row.rmw)
          RM_RMW_ASL:  q_n.d = 2'd1;
          RM_RMW_ROL:  begin q_n.d = 2'd1; q_n.k = 1'b1; end
          RM_RMW_LSR:  q_n.d = 2'd2;
          RM_RMW_ROR:  begin q_n.d = 2'd2; q_n.k = 1'b1; end
          RM_RMW_INC:  begin q_n.l = 2'b00; q_n.d = 2'd3; q_n.k = 1'b1; end
          RM_RMW_DEC:  begin q_n.l = 2'b01; q_n.d = 2'd3; end
          default:     ;
        endcase
      end
      q_n.wr    = row.wr[3:0];
      q_n.fl    = row.fl;
      // RMW with logic ALU: C was already written by the shift
      if (cl_rmw && (row.alu != RM_ALU_ADC) && (row.alu != RM_ALU_SBC) && (row.alu != RM_ALU_CMP))
        q_n.fl[0] = 1'b0;
      if (CMOS) begin
        if (tb) q_n.fl = 6'd0;   // Z was already written by the modify
      end
      q_n.set   = (row.fk == RM_FK_SET);
      if (row.wr[4])                                              q_n.src = 2'b11;
      else if ((row.fk == RM_FK_CLR) || (row.fk == RM_FK_SET))    q_n.src = 2'b10;
      else if (row.fk == RM_FK_BIT)                               q_n.src = 2'b01;
      if (HUC) begin
        if (row.fk == RM_FK_TST) q_n.src = 2'b01;   // TST: flags as for BIT
        if (tm_q) q_n.wr = 4'd0;                    // T = 1: the result goes to M(X), A unchanged
        if (row.alu == RM_ALU_TMA) q_n.l = 2'b00;    // TMA: the MPR value, already in rb
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Address of the next cycle
  // ---------------------------------------------------------------------------
  logic        to_pc, to_dsum, t1_zp, t1_st, to_vec, sh_hold, sh_cross;
  logic [2:0]  vec;
  logic [7:0]  al_k, ah_k, al_n, ah_n;

  assign to_pc    = CMOS ? to_pc_c :
                    (s_r0 | s_wn | s_wr | s_psh | (s_ea & ~cl_rmw) | (s_fix & cl_read & ~cy) |
                    (s_pw & ~cl_brk) | (s_pl & ~cl_rti) | (s_pclw & cl_jsr));
  assign to_dsum  = CMOS ? to_dsum_c : (s_abh | s_pth | s_plh | s_vh | s_jsrh);
  assign t1_st    = s_t1 & cl_stk;
  assign t1_zp    = CMOS ? t1_zp_c : (s_t1 & ~cl_stk & ~cl_jam & ((fam == 2'd1) | ((fam == 2'd3) & (idx != 2'd0))));
  assign to_vec   = (s_t1 & cl_jam) | (s_pw & cl_brk);
  assign sh_cross = s_fix & is_sh & cy;
  assign sh_hold  = s_fix & is_sh & ~cy;

  // RES, then NMI, then IRQ and BRK; the block reads FFFF
  // 65C02: NMI does not hijack BRK (docs/02-cmos.md §2)
  assign vec = CMOS ? {res | ~(nmi_p & intr), ~res, 1'b0} : (s_t1 ? 3'b111 : {res | ~nmi_p, ~res, 1'b0});

  assign al_k = t1_zp ? data_in : (t1_st ? s : {5'b11111, vec});
  assign ah_k = (stv & {8{sh_cross}}) | {{7{to_vec}}, to_vec | t1_st};

  always_comb begin
    if (to_pc)                        al_n = pc[7:0];
    else if (to_dsum | s_zpi)         al_n = sum;
    else if (t1_zp | t1_st | to_vec)  al_n = al_k;
    else                              al_n = ladd;
    if (CMOS) begin
      if (s_fix)                      al_n = m;
    end

    if (to_pc)                                             ah_n = pc[15:8];
    else if (to_dsum)                                      ah_n = data_in;
    else if (t1_zp | t1_st | to_vec | s_zpi | sh_cross)    ah_n = ah_k;
    else                                                   ah_n = hadd;
  end

  // ---------------------------------------------------------------------------
  // Data out, enables
  // ---------------------------------------------------------------------------
  always_comb begin
    case (st)
      RM_ST_PCHW: data_out = pc[15:8];
      RM_ST_PCLW: data_out = pc[7:0];
      RM_ST_PW:   data_out = {p_n, p_v, 1'b1, ~intr, p_d, p_i, p_z, p_c};
      default:    data_out = m;
    endcase
    if (HUC) data_out = dout_h;
    if (KX) data_out = dout_k;
  end

  logic pc_jmp, pc_en, s_stk, m_en, m_st;
  assign pc_jmp = CMOS ? pc_jmp_c : ((s_abh & cl_jmp & ~fam[0]) | (s_pth & cl_jmp) | s_vh | s_plh | s_jsrh);
  assign pc_en  = CMOS ? pc_en_c : ((st[4:2] == 3'b000) | s_br2 | s_br3 | pc_jmp);
  assign s_stk  = s_pchw | s_pclw | s_pw | s_psh | (s_sd & ~cl_jsr) | (s_pl & cl_rti) | s_pll;
  assign m_en   = CMOS ? m_en_c : ~(s_br2 | s_sd | s_pchw | s_pclw | s_wn);
  assign m_st   = (nxt == RM_ST_WR) | (nxt == RM_ST_PSH);

  // ---------------------------------------------------------------------------
  // Registers
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (ld)                    a <= si.a;
    else if (HUC ? a_en_h : (adv & q.wr[0])) a <= HUC ? a_h : rsl;

    if (ld)                    x <= si.x;
    else if (HUC ? x_en_h : (adv & q.wr[1])) x <= HUC ? x_h : rsl;

    if (ld)                    y <= si.y;
    else if (HUC ? y_en_h : (adv & q.wr[2])) y <= HUC ? y_h : rsl;

    if (ld)                               s <= si.s;
    else if (HUC ? s_en_h : (adv & (q.wr[3] | s_stk))) s <= HUC ? s_h : (q.wr[3] ? rsl : ladd);

    if (ld)                    pc <= si.pc;
    else if (HUC ? pc_en_h : (adv & pc_en)) pc <= HUC ? pc_h : (pc_jmp ? {data_in, sum} : {hadd, ladd});

    if (ld)                    ir <= si.ir;
    else if (HUC ? ir_en_h : (adv & s_t0)) ir <= xf_d & {8{~intr}};    // interrupt: BRK in place of the opcode

    if (ld | (HUC ? ir_en_h : (adv & s_t0))) row_q <= row_d ^ row0;

    if (ld)                    m <= si.m;
    else if (HUC ? m_en_h : (adv & m_en)) m <= HUC ? m_h : (s_wo ? v : (m_st ? stv : (CMOS ? m_c : xf_d)));

    if (ld)                    rb <= si.rb;
    else if (HUC ? rb_en_h : adv) rb <= HUC ? rb_h : (CMOS ? rb_c : (rb_clr ? 8'h00 : r));

    if (ld)                    addr[7:0] <= si.addr[7:0];
    else if (HUC ? addr_en_h : (CMOS ? (adv & ~a_hold) : adv)) addr[7:0] <= HUC ? addr_h[7:0] : al_n;

    if (ld)                    addr[15:8] <= si.addr[15:8];
    else if (HUC ? addr_en_h : (CMOS ? (adv & ~a_hold) : (adv & ~sh_hold))) addr[15:8] <= HUC ? addr_h[15:8] : ah_n;

    if (ld)                    cy <= si.cy;
    else if (adv)              cy <= HUC ? cy_h : (CMOS ? cy_c : hco);

    if (KX) addr <= addr_k;                         // 65816, 65CE02: the block computes the next value
  end

  always_ff @(posedge clk) begin
    if (ld)                    p_n <= si.p[5];
    else if (adv & q.fl[5])    p_n <= f_n;

    if (ld)                    p_v <= si.p[4];
    else if (so_edge)          p_v <= 1'b1;
    else if (HUC ? (adv & q.fl[4] & ~vkeep_h) : (adv & q.fl[4])) p_v <= f_v;   // HuC6280: V held in decimal

    if (ld)                    p_d <= si.p[3];
    else if (adv & q.fl[3])    p_d <= f_d;

    if (ld)                    p_i <= si.p[2];
    else if (adv & q.fl[2])    p_i <= f_i;

    if (ld)                    p_z <= si.p[1];
    else if (adv & q.fl[1])    p_z <= f_z;

    if (ld)                    p_c <= si.p[0];
    else if (adv & q.fl[0])    p_c <= f_c;
  end

  always_ff @(posedge clk) begin
    if (rst) begin
      st    <= RM_ST_R0;
      rw    <= 1'b1;
      sync  <= 1'b0;
      intr  <= 1'b1;
      res   <= 1'b1;
      nmi_p <= 1'b0;
      q     <= '0;
    end
    else if (ss_load) begin
      st    <= si.st;
      rw    <= si.rw;
      sync  <= si.sync;
      intr  <= si.intr;
      res   <= si.res;
      nmi_p <= si.nmi_p;
      q     <= si.q;
    end
    else begin
      if (adv) begin
        st   <= HUC ? st_h : nxt;
        rw   <= HUC ? rw_h : CMOS ? rw_c : (res | ~((nxt[4:3] == 2'b01) & (nxt[2:0] != 3'd0)));
        sync <= HUC ? sync_h : nxt_t0;
        intr <= HUC ? intr_h : intr_n;
        if (s_vh) res <= 1'b0;
        q    <= q_n;
        // NMI is consumed when the vector is chosen (docs/01-nmos.md §6)
        if (HUC ? nmi_clr_h : CMOS ? (s_pw & cl_brk & ~res & intr) : (s_pw & cl_brk & ~res)) nmi_p <= 1'b0;
        // docs/01-nmos.md §6: line back high before the handler, the late NMI is lost. [BB]
        if (HUC ? 1'b0 : CMOS ? (s_vh & nmi_n & intr) : (s_vh & nmi_n)) nmi_p <= 1'b0;
      end
      else if (HUC ? adv_se : 1'b0) begin
        // HuC6280: close of an internal cycle; the last one restores the outputs of the cycle that
        // was waiting
        rw   <= rw_h;
        sync <= sync_h;
        if (poll_se) intr <= intr_h;
        if (nmi_clr_h) nmi_p <= 1'b0;
      end
      if (nmi_edge) nmi_p <= 1'b1;
    end

    if (ld) begin
      nmi_l <= si.nmi_l;
      irq_s <= si.irq_s;
      so_l  <= si.so_l;
    end
    else if (smp) begin
      nmi_l <= nmi_n;
      irq_s <= ~irq_n;
      so_l  <= so_n;
    end

    if (KX) begin rw <= rw_k; sync <= sync_k; end     // 65816, 65CE02: next values from the block
  end

  assign addr_hi = C816 ? bank_k : (HUC ? addr_hi_h : ((CE02 & MAP) ? {4'h0, ahi_e} : 8'h00));
  assign map_n   = (CE02 & MAP) ? mapn_e : 1'b1;
  assign vma     = C816 ? (vda_k | vpa_k) : (HUC ? vma_h : 1'b1);
  assign hsm     = C816 ? 1'b1 : (HUC ? hsm_h : 1'b1);
  assign vda     = C816 ? vda_k : vma;
  assign vpa     = C816 ? vpa_k : sync;
  assign vpb     = C816 ? vpb_k : 1'b1;
  assign mlb     = C816 ? mlb_k : 1'b1;
  assign emu     = C816 ? emu_k : 1'b1;
  assign mx      = C816 ? mx_k : 2'b11;
  // ind: data cycle of B1 and 91. NMOS: LDA reads in FIX if the index does not cross a page
  // (cy = 0), otherwise in EA; STA writes in WR. 65C02: FIX is always the extra cycle, the data
  // is in EA or WR.
  logic ind_n, ind_c;
  assign ind_n = ((ir == 8'hB1) & ((s_fix & ~cy) | s_ea)) | ((ir == 8'h91) & s_wr);
  assign ind_c = ((ir == 8'hB1) & s_ea) | ((ir == 8'h91) & s_wr);
  assign ind   = KX ? ind_k : (HUC ? ind_h : (CMOS ? ind_c : ind_n));

  // ---------------------------------------------------------------------------
  // Opcode transformation at fetch (docs/06-integration.md §9). F: every
  // completed write sets it to 1, every completed fetch (SYNC) clears it, including the one that
  // opens an interrupt; the condition uses F at the start of the cycle and the fetch address. The
  // transformed byte (only in the SYNC cycle) goes to decode, IR, the 65C02 1-cycle NOP and the read
  // data: the state stays that of the plain code. Bus, data, operands, stack and vectors stay plain.
  // ---------------------------------------------------------------------------
  generate
    if (OPC_RT) begin : g_xrt
      // The same transformation with the configuration from the ports: the permutation is a
      // multiplexer per bit, the condition compares with the mask of the port. F counts and is in
      // the chain whatever opc_xf_i is; with opc_xf_i = 0 the opcode stays plain.
      logic       xf_f, xf_on;
      logic [7:0] xf_p;
      always_comb
        for (int k = 0; k < 8; k++) xf_p[k] = data_in[opc_perm_i[3*k +: 3]];
      assign xf_on = opc_xf_i & (~opc_cond_i | (xf_f & ((addr & opc_amask_i) == opc_amask_i)));
      assign xf_d  = (sync & xf_on) ? xf_p : data_in;     // only in the opcode fetch
      always_ff @(posedge clk) begin
        if (rst)      xf_f <= 1'b0;
        else if (ld)  xf_f <= ss_din[$bits(rm6502_ss_t)];
        else if (adv) begin
          if (~rw)       xf_f <= 1'b1;        // write that completes (NMOS: also with RDY low)
          else if (sync) xf_f <= 1'b0;        // opcode fetch that completes
        end
      end
      assign ss_dout[$bits(rm6502_ss_t)] = xf_f;
    end
    else if (OPC_XF) begin : g_xf
      logic       xf_f, xf_on;
      logic [7:0] xf_p;
      always_comb
        for (int k = 0; k < 8; k++) xf_p[k] = data_in[OPC_PERM[3*k +: 3]];
      assign xf_on = ~OPC_COND | (xf_f & ((addr & OPC_AMASK) == OPC_AMASK));
      assign xf_d  = (sync & xf_on) ? xf_p : data_in;     // only in the opcode fetch
      always_ff @(posedge clk) begin
        if (rst)      xf_f <= 1'b0;
        else if (ld)  xf_f <= ss_din[$bits(rm6502_ss_t)];
        else if (adv) begin
          if (~rw)       xf_f <= 1'b1;        // write that completes (NMOS: also with RDY low)
          else if (sync) xf_f <= 1'b0;        // opcode fetch that completes
        end
      end
      assign ss_dout[$bits(rm6502_ss_t)] = xf_f;
    end
    else begin : g_nxf
      assign xf_d = data_in;
    end
  endgenerate

  // ---------------------------------------------------------------------------
  // 65C02 (docs/02-cmos.md)
  // ---------------------------------------------------------------------------
  generate
    if (CMOS) begin : g_cmos
      logic        cl_bb, cl_wai, cl_nopx, jabx, is_zpi, nop1, dec_x, ph, s_ptx, s_dx, s_bbo;
      logic [7:0]  bitk;
      logic [15:0] base;
      logic [3:0] vh;

      assign cl_bb   = (row.cls == RM_CL_BB);
      assign cl_wai  = (row.cls == RM_CL_WAI);
      assign cl_nopx = (row.cls == RM_CL_NOPX);
      assign jabx    = cl_jmp & idx[0];                           // JMP (abs,X)
      assign is_zpi  = (mode == RM_M_ZPI);
      assign indexed_c = (fam != 2'd0) & (idx[1] ^ idx[0]);       // (zp) and zp,rel have no index
      assign br_taken_c = (br_flag == ir[5]) | ~ir[4];            // BRA = 80
      assign tb      = cl_rmw & (row.rmw == RM_RMW_NONE);         // TSB, TRB, RMB, SMB
      assign dec_x   = DECIMAL & p_d & cl_read & ((row.alu == RM_ALU_ADC) | (row.alu == RM_ALU_SBC));
      assign nop1    = ~intr & rm6502_nop1(xf_d, HAS_BITS, HAS_WAI_STP);   // the transformed opcode
      assign s_ptx   = (st == RM_ST_PTX);
      assign s_dx    = (st == RM_ST_DX);
      assign s_bbo   = (st == RM_ST_BBO);

      // microstate: where ov = 1, ov_st applies instead of the NMOS row
      always_comb begin
        ov    = 1'b1;
        ov_st = RM_ST_T0;
        case (st)
          RM_ST_T0:  ov = nop1;
          RM_ST_T1: begin
            if (cl_bb)                         ov_st = RM_ST_EA;
            else if (cl_wai)                   ov_st = RM_ST_WAI;
            else if (is_zpi)                   ov_st = RM_ST_PTL;
            else if (dec_x & (fam == 2'd0))    ov_st = RM_ST_DX;
            else                               ov = 1'b0;
          end
          RM_ST_ABH: begin
            if (cl_nopx)                       ov_st = (row.alu == RM_ALU_M) ? RM_ST_DX : RM_ST_LN1;
            else if (cl_jmp)                   ov_st = fam[0] ? RM_ST_PTL : (idx[0] ? RM_ST_FIX : RM_ST_T0);
            else if (idx != 2'd0)              ov_st = ph ? RM_ST_FIX : RM_ST_EA;
            else                               ov = 1'b0;
          end
          RM_ST_PTL: ov_st = (cl_jmp & ~idx[0]) ? RM_ST_PTX : RM_ST_PTH;
          RM_ST_PTH: ov_st = cl_jmp ? RM_ST_T0 : (ph ? RM_ST_FIX : ea_st);
          RM_ST_FIX: ov_st = cl_jmp ? RM_ST_PTL : ea_st;
          RM_ST_EA: begin
            if (cl_bb)                         ov_st = RM_ST_WO;
            else if (dec_x)                    ov_st = RM_ST_DX;
            else                               ov = 1'b0;
          end
          RM_ST_WO:  ov_st = cl_bb ? RM_ST_BBO : (cl_nopx ? RM_ST_PTX : RM_ST_WN);
          RM_ST_PTX: ov_st = cl_jmp ? RM_ST_PTH : RM_ST_DX;
          RM_ST_DX:  ov_st = RM_ST_T0;
          RM_ST_BBO: ov_st = cy ? RM_ST_BR2 : RM_ST_T0;
          RM_ST_WAI: ov_st = (~ir[4] & (nmi_p | irq_s)) ? RM_ST_T0 : RM_ST_WAI;  // STP = DB: until RES
          RM_ST_LN1: ov_st = RM_ST_LN2;
          RM_ST_LN2: ov_st = RM_ST_WO;
          default:   ov = 1'b0;
        endcase
      end
      // RDY also stops writes (adv); the first cycle of the modify re-reads
      assign rw_c = res | ~((nxt[4:3] == 2'b01) & (nxt[2:1] != 2'd0));

      // a 1-cycle NOP closes the instruction in the T0 in which the ALU is still writing I
      assign poll_c     = nmi_p | (irq_s & ~(q.fl[2] ? (q.src[0] ? m[2] : q.set) : p_i));
      assign br2_hold_c = (s_br2 & ~(cl_bb & nxt_t0)) | s_r0;
      assign f_d_c      = q.src[0] ? m[3] : (q.set & ~q.fl[2]);   // BRK and interrupts: D = 0
      assign xq_c       = (nxt_t0 & ~s_plh & ~s_r0 & ~s_t0) | s_pl;

      // Dummy cycle of indexed addresses (docs/02-cmos.md §2): on page crossing, and always
      // on writes and on INC and DEC abs,X. It re-reads the last operand byte: from ABH the
      // address stays where it is, from PTH it goes to PC - 1. The real address waits in {rb, m}.
      assign ph = indexed & ((s_abh & ~cl_jmp) | (s_pth & idx[1])) &
                  (hco | cl_write | (cl_rmw & ((row.rmw == RM_RMW_INC) | (row.rmw == RM_RMW_DEC))));
      // 5C, DC, FC: after the operand its last byte is re-read (docs/02-cmos.md §4; for 5C it is a
      // choice, the five cycles are free: docs/02-cmos.md §5). BBR, BBS with page crossing re-read
      // PC+3.
      assign a_hold = (s_abh & (ph | cl_nopx)) | (s_br2 & cl_bb & br_cross);

      assign base   = {s_fix ? rb : ((s_pth | s_br3) ? pc[15:8] : addr[15:8]),
                       (s_pth | s_br3) ? pc[7:0] : addr[7:0]};
      assign ad_m1_c = s_pchw | s_pclw | s_pw | s_psh | s_pth | (s_abh & jabx);
      assign lad_c   = {1'b0, base[7:0]} + {1'b0, ad_op};
      assign hcin_c  = (((st[4:2] == 3'b000) | s_pth | s_bbo | (s_ptl & jabx)) & lco) | (s_br3 & ~m[7]) |
                       (((s_ptx & cl_jmp) | s_fix) & cy);
      assign ha9_c   = {base[15:8], 1'b1} + {{8{(s_br3 & m[7]) | s_pth | (s_abh & jabx)}}, hcin};
      assign t1_zp_c = s_t1 & ~cl_stk & ((fam == 2'd1) | ((fam == 2'd3) & (idx != 2'd0)) | cl_bb);
      assign pc_jmp_c = (s_abh & cl_jmp & ~fam[0] & ~jabx) | (s_pth & cl_jmp) | s_vh | s_plh | s_jsrh;
      assign pc_en_c  = (st[4:2] == 3'b000) | s_br2 | s_br3 | pc_jmp | s_bbo;
      assign m_en_c   = ~(s_br2 | s_sd | s_pchw | s_pclw | s_wn | s_dx | s_ptx);

      assign to_pc_c   = s_r0 | s_wn | s_wr | s_psh | (s_ea & ~cl_rmw & ~cl_bb & ~dec_x) |
                         (s_pw & ~cl_brk) | (s_pl & ~cl_rti) | (s_pclw & cl_jsr) | s_dx | (s_wo & cl_bb);
      assign to_dsum_c = (s_abh & ~cl_nopx & ~jabx) | (s_pth & ~ph) | s_plh | s_vh | s_jsrh;

      // operands: K of TSB, TRB, SMB, RMB; the pending high byte; the zero of STZ
      assign rd_on_c  = ~use_idx & ~(s_ea & cl_rmw & ~tb);
      assign rb_clr_c = (s_t1 & fam[1] & (idx == 2'd0)) | (s_ptl & (idx != 2'b10)) | s_ptx | s_pclw | s_vl | s_pll |
                        (s_ea & cl_rmw & (row.rmw == RM_RMW_INC));
      assign bitk  = 8'h01 << ir[6:4];
      assign rb_c  = (s_ea & tb) ? ((row.rd[0] ? r : bitk) ^ {8{row.alu == RM_ALU_AND}}) :
                     ((s_abh | s_pth) ? data_in : (rb_clr ? 8'h00 : r));
      assign stv_c = r & ~{8{row.alu == RM_ALU_M}};
      assign m_c   = (s_abh | s_pth) ? v : xf_d;

      // carry of the JMP (ind) pointer, outcome of the BBR and BBS test, index carry
      assign cy_c  = s_ptl ? lco : ((s_wo & cl_bb) ? (m[ir[6:4]] == ir[7]) : hco);

      // decimal SBC: the minus 6 of the low digit is on the whole byte; N and Z from the result
      assign vh    = v[7:4] - {3'b000, la & ~(v[3] | (v[2] & v[1]))};
      assign rsl_c = {adj(vh, h6, ha), adj(v[3:0], l6, la)};
      assign z_c   = (q.src[0] & q.set) ? ((a & m) == 8'h00)      // TSB, TRB
                                        : (rsl_c == 8'h00);
    end
  endgenerate

  // ---------------------------------------------------------------------------
  // HuC6280 (docs/03-huc6280.md, huc6280_bus.tsv)
  //
  // The internal cycles of the table (vma = 0) are of two kinds: real states (ZPI, FIX, WO, SD,
  // BR2, BR3, DX, RTSX, PTX, TMI, XI, XI2, the T1 of some instructions) or wait cycles counted
  // by hw, in which nothing changes: kh cycles where the table asks for them, plus one after
  // every access to 1FE000-1FE7FF (VDC_WAIT). The addr register holds the low 16 bits of the
  // PHYSICAL address; the logical address is {lah, addr[12:0]}. Zero page 2000-20FF, stack
  // 2100-21FF (MPR1).
  // ---------------------------------------------------------------------------
  generate
    if (HUC) begin : g_huc
      rm6502_ssh_t sih, soh;
      logic [63:0] mpr;
      logic        sx, hp, t, tx, hsm_r, vma_r, alt;
      logic [2:0]  hw, pend, lah;
      logic [4:0]  ph;
      logic [1:0]  vsel;
      logic [15:0] src, dst, blen, blen_n;
      logic        blnz;

      assign sih = rm6502_ssh_t'(ss_din[SSW-1:$bits(rm6502_ss_t)]);
      always_comb begin
        soh.mpr  = mpr;
        soh.sx   = sx;
        soh.hw   = hw;
        soh.hp   = hp;
        soh.pend = pend;
        soh.vma  = vma_r;
        soh.lah  = lah;
        soh.ph   = ph;
        soh.t    = t;
        soh.tx   = tx;
        soh.hsm  = hsm_r;
        soh.vsel = vsel;
        soh.src  = src;
        soh.dst  = dst;
        soh.blen  = blen;
        soh.alt  = alt;
      end
      assign ss_dout[SSW-1:$bits(rm6502_ss_t)] = soh;

      assign addr_hi_h = {3'b000, ph};
      assign vma_h     = vma_r;
      assign ind_h     = vma_r & ~sx & (((ir == 8'hB1) & (st == RM_ST_EA)) | ((ir == 8'h91) & (st == RM_ST_WR)));
      assign hsm_h     = hsm_r;

      // --- advance: the wait cycles stop everything else
      assign adv_h  = cen & ~rst & ~ss_load & rdy & (hw == 3'd0);
      assign adv_se = cen & ~rst & ~ss_load & rdy & (hw != 3'd0);

      // --- states (with sx = 0 the RM_ST_* codes, with sx = 1 the RM_HX_* ones)
      logic h_t0, h_t1, h_abh, h_rtsx, h_zpi, h_ptl, h_pth, h_fix, h_ea, h_wo, h_wn, h_wr, h_psh, h_pw;
      logic h_pchw, h_pclw, h_sd, h_pl, h_pll, h_plh, h_vl, h_vh, h_r0, h_br2, h_br3, h_ptx, h_dx, h_bbo;
      logic x_tb, x_tmi, x_tmr, x_tmw, x_tp1, x_tp2, x_tp3, x_tr, x_tr6, x_xr, x_xi, x_xw, x_xi2, x_rs1, x_rs2, x_rs3;
      assign h_t0   = ~sx & (st == RM_ST_T0);
      assign h_t1   = ~sx & (st == RM_ST_T1);
      assign h_abh  = ~sx & (st == RM_ST_ABH);
      assign h_rtsx = ~sx & (st == RM_ST_RTSX);
      assign h_zpi  = ~sx & (st == RM_ST_ZPI);
      assign h_ptl  = ~sx & (st == RM_ST_PTL);
      assign h_pth  = ~sx & (st == RM_ST_PTH);
      assign h_fix  = ~sx & (st == RM_ST_FIX);
      assign h_ea   = ~sx & (st == RM_ST_EA);
      assign h_wo   = ~sx & (st == RM_ST_WO);
      assign h_wn   = ~sx & (st == RM_ST_WN);
      assign h_wr   = ~sx & (st == RM_ST_WR);
      assign h_psh  = ~sx & (st == RM_ST_PSH);
      assign h_pw   = ~sx & (st == RM_ST_PW);
      assign h_pchw = ~sx & (st == RM_ST_PCHW);
      assign h_pclw = ~sx & (st == RM_ST_PCLW);
      assign h_sd   = ~sx & (st == RM_ST_SD);
      assign h_pl   = ~sx & (st == RM_ST_PL);
      assign h_pll  = ~sx & (st == RM_ST_PLL);
      assign h_plh  = ~sx & (st == RM_ST_PLH);
      assign h_vl   = ~sx & (st == RM_ST_VL);
      assign h_vh   = ~sx & (st == RM_ST_VH);
      assign h_r0   = ~sx & (st == RM_ST_R0);
      assign h_br2  = ~sx & (st == RM_ST_BR2);
      assign h_br3  = ~sx & (st == RM_ST_BR3);
      assign h_ptx  = ~sx & (st == RM_ST_PTX);
      assign h_dx   = ~sx & (st == RM_ST_DX);
      assign h_bbo  = ~sx & (st == RM_ST_BBO);
      assign x_tb   = sx & (st == RM_HX_TB);
      assign x_tmi  = sx & (st == RM_HX_TMI);
      assign x_tmr  = sx & (st == RM_HX_TMR);
      assign x_tmw  = sx & (st == RM_HX_TMW);
      assign x_tp1  = sx & (st == RM_HX_TP1);
      assign x_tp2  = sx & (st == RM_HX_TP2);
      assign x_tp3  = sx & (st == RM_HX_TP3);
      assign x_tr   = sx & (st >= RM_HX_TR1) & (st <= RM_HX_TR6);
      assign x_tr6  = sx & (st == RM_HX_TR6);
      assign x_xr   = sx & (st == RM_HX_XR);
      assign x_xi   = sx & (st == RM_HX_XI);
      assign x_xw   = sx & (st == RM_HX_XW);
      assign x_xi2  = sx & (st == RM_HX_XI2);
      assign x_rs1  = sx & (st == RM_HX_RS1);
      assign x_rs2  = sx & (st == 5'd18);
      assign x_rs3  = sx & (st == RM_HX_RS3);

      // --- instructions (docs/03-huc6280.md §3)
      logic c_nopx, c_undef, c_clr, c_blk, c_tam, c_tma, c_st, c_swp, c_cs, c_set, c_bsr, c_jsr, c_tst;
      logic c_bb, c_push, c_pull, c_imp, c_bits, c_dec, c_top, c_rpc, bb_tk, c_izy, c_tdd, c_tin, c_tia, c_tai;
      // They depend only on the opcode: rm6502_hfl computes them from the incoming row and opcode,
      // and they are registered with the row (hfl_q holds hfl ^ hfl(00), like row_q): they always
      // equal hfl(row, ir) and are not on the cycle paths. c_dec and c_top: here the opcode part.
      logic [25:0] hfl_d, hfl0, hfl_q;
      logic        c_deco, c_topo;
      rm6502_hfl u_hfl  (.r(row_d), .op(dec_op), .f(hfl_d));
      rm6502_hfl u_hfl0 (.r(row0),  .op(8'h00),  .f(hfl0));
      always_ff @(posedge clk) if (ld | ir_en_h) hfl_q <= hfl_d ^ hfl0;
      assign {c_nopx, c_undef, c_clr, c_blk, c_tam, c_tma, c_st, c_swp, c_cs, c_set, c_bsr, c_jsr, c_tst,
              c_bb, c_push, c_pull, c_imp, c_bits, c_deco, c_topo, c_rpc, c_izy, c_tdd, c_tin, c_tia, c_tai} = hfl_q ^ hfl0;
      assign c_dec   = DECIMAL & p_d & c_deco;
      // T = 1 with ADC, AND, EOR, ORA (docs/03-huc6280.md §1): the operation goes to M(X)
      assign c_top   = tx & c_topo;
      assign bb_tk   = (m[ir[6:4]] == ir[7]);

      // --- read at the close of T0, from the incoming opcode (huc6280_bus.tsv)
      logic blk0, t1i0;
      assign blk0 = ~intr & rm6502_huc_blk(data_in);
      assign t1i0 = res | (~intr & rm6502_huc_t1i(data_in));

      // --- next state (nh) and wait cycles before entering it (kh)
      logic [5:0] nh;
      logic [2:0] kh;
      logic       nh_t0;
      localparam logic [5:0] N_T0 = {1'b0, RM_ST_T0};
      always_comb begin
        nh = N_T0;
        kh = 3'd0;
        if (!sx) begin
          case (st)
            RM_ST_T0:   nh = blk0 ? {1'b1, RM_HX_TP1} : {1'b0, RM_ST_T1};
            RM_ST_T1: begin
              if (c_nopx) begin
                if (c_swp | c_cs)  kh = 3'd1;
                if (c_tam)         kh = 3'd3;
                if (c_tma)         kh = 3'd2;
                if (c_st) begin nh = {1'b0, RM_ST_WR}; kh = 3'd1; end
              end
              else if (cl_br)                  nh = br_taken ? {1'b0, RM_ST_BR2} : N_T0;
              else if (c_push)                 nh = {1'b0, row.rd[4] ? RM_ST_PW : RM_ST_PSH};
              else if (c_pull | cl_rts | cl_rti) nh = {1'b0, RM_ST_SD};
              else if (c_bsr)                  nh = {1'b0, RM_ST_PCHW};
              else if (cl_jsr | cl_jmp)        nh = {1'b0, RM_ST_ABH};
              else if (cl_brk) begin           nh = {1'b0, RM_ST_PCHW}; kh = res ? 3'd0 : 3'd1; end
              else if (c_bb) begin             nh = {1'b0, RM_ST_EA}; kh = 3'd2; end
              else if (c_tst)                  nh = {1'b1, RM_HX_TB};
              else if (c_imp)                  nh = N_T0;
              else
                case (fam)
                  2'd0:    nh = c_top ? {1'b1, RM_HX_TMI} : (c_dec ? {1'b0, RM_ST_DX} : N_T0);
                  2'd2:    nh = {1'b0, RM_ST_ABH};
                  default: nh = {1'b0, RM_ST_ZPI};
                endcase
            end
            RM_ST_ZPI: begin
              if (fam == 2'd3)                 nh = {1'b0, RM_ST_PTL};
              else if (c_tst) begin            nh = {1'b0, RM_ST_EA}; kh = 3'd2; end
              else                             nh = {1'b0, ea_st};
            end
            RM_ST_PTL:  nh = {1'b0, cl_jmp ? RM_ST_PTX : RM_ST_PTH};
            RM_ST_PTX:  nh = {1'b0, RM_ST_PTH};
            RM_ST_PTH:  nh = cl_jmp ? N_T0 : {1'b0, RM_ST_FIX};
            RM_ST_ABH: begin
              if (cl_jmp) begin
                if (fam[0] | idx[0])           nh = {1'b0, RM_ST_FIX};
                else begin                     nh = N_T0; kh = 3'd1; end
              end
              else if (c_jsr) begin            nh = {1'b0, RM_ST_PCHW}; kh = 3'd1; end
              else                             nh = {1'b0, RM_ST_FIX};
            end
            RM_ST_FIX: begin
              if (cl_jmp)                      nh = {1'b0, RM_ST_PTL};
              else if (c_tst) begin            nh = {1'b0, RM_ST_EA}; kh = 3'd2; end
              else                             nh = {1'b0, ea_st};
            end
            RM_ST_EA: begin
              if (cl_rmw)                      nh = {1'b0, RM_ST_WO};
              else if (c_bb)                   nh = {1'b0, RM_ST_BBO};
              else if (c_top)                  nh = {1'b1, RM_HX_TMI};
              else if (c_dec)                  nh = {1'b0, RM_ST_DX};
            end
            RM_ST_WO: begin                    nh = {1'b0, RM_ST_WN}; kh = c_bits ? 3'd1 : 3'd0; end
            RM_ST_PW:   nh = cl_brk ? {1'b0, RM_ST_VL} : N_T0;
            RM_ST_PCHW: nh = {1'b0, RM_ST_PCLW};
            RM_ST_PCLW: begin
              if (c_bsr)                       nh = {1'b0, RM_ST_BBO};
              else if (cl_jsr) begin           nh = N_T0; kh = 3'd1; end
              else                             nh = {1'b0, RM_ST_PW};
            end
            RM_ST_SD: begin
              if (cl_rts) begin                nh = {1'b0, RM_ST_PLL}; kh = 3'd1; end
              else begin                       nh = {1'b0, RM_ST_PL}; kh = cl_rti ? 3'd1 : 3'd0; end
            end
            RM_ST_PL:   nh = cl_rti ? {1'b0, RM_ST_PLL} : N_T0;
            RM_ST_PLL:  nh = {1'b0, RM_ST_PLH};
            RM_ST_PLH:  nh = cl_rts ? {1'b0, RM_ST_RTSX} : N_T0;
            RM_ST_VL:   nh = {1'b0, RM_ST_VH};
            RM_ST_BBO:  nh = (c_bsr | bb_tk) ? {1'b0, RM_ST_BR2} : N_T0;
            RM_ST_BR2:  nh = {1'b0, RM_ST_BR3};
            RM_ST_BR3: begin                   nh = N_T0; kh = c_bsr ? 3'd1 : 3'd0; end
            default:    ;   // WN, WR, PSH, RTSX, VH, R0, DX: at T0
          endcase
        end
        else begin
          case (st)
            RM_HX_TB:   nh = {1'b0, (fam == 2'd2) ? RM_ST_ABH : RM_ST_ZPI};
            RM_HX_TMI:  nh = {1'b1, RM_HX_TMR};
            RM_HX_TMR:  nh = {1'b1, RM_HX_TMW};
            RM_HX_TMW:  nh = c_dec ? {1'b0, RM_ST_DX} : N_T0;   // T = 1, D = 1: the extra cycle after the write
            RM_HX_TR6: begin                   nh = {1'b1, RM_HX_XR}; kh = 3'd4; end
            RM_HX_XI2: begin                   nh = {1'b1, ~blnz ? RM_HX_RS1 : RM_HX_XR}; kh = 3'd2; end
            RM_HX_RS3:  nh = N_T0;
            default:    nh = {1'b1, st + 5'd1};   // TP1-TP3, TR1-TR5, XR, XI, XW, RS1, RS2
          endcase
        end
      end
      assign nh_t0 = (nh == N_T0);

      // --- type of the next cycle: access (vma), read or write
      logic vma_n, rw_n;
      always_comb begin
        vma_n = 1'b1;
        rw_n  = 1'b1;
        if (!nh[5]) begin
          case (nh[4:0])
            RM_ST_T1:   vma_n = ~t1i0;
            RM_ST_ZPI, RM_ST_WO, RM_ST_SD, RM_ST_BR3, RM_ST_RTSX, RM_ST_PTX: vma_n = 1'b0;
            // huc6280_bus.tsv: 11 reads the PC in FIX, 61 in the decimal cycle
            RM_ST_FIX:  vma_n = c_rpc & ~tx & (mode == RM_M_IZY);
            RM_ST_DX:   vma_n = c_rpc & ~tx & (mode != RM_M_IZY);
            RM_ST_BR2:  vma_n = c_rpc;
            RM_ST_WN, RM_ST_WR, RM_ST_PSH: rw_n = 1'b0;
            RM_ST_PW, RM_ST_PCHW, RM_ST_PCLW: rw_n = res;
            default:    ;
          endcase
        end
        else begin
          case (nh[4:0])
            RM_HX_TMI, RM_HX_XI, RM_HX_XI2: vma_n = 1'b0;
            RM_HX_TMW, RM_HX_TP1, RM_HX_TP2, RM_HX_TP3, RM_HX_XW: rw_n = 1'b0;
            default:    ;
          endcase
        end
      end

      // --- VDC wait after an access to 1FE000-1FE7FF (docs/03-huc6280.md §7)
      logic       vdc;
      logic [2:0] hw_n;
      assign vdc  = VDC_WAIT & vma_r & (ph == 5'h1F) & (addr[15:11] == 5'b11100);
      assign hw_n = kh + {2'b00, vdc};

      // --- interrupts (docs/03-huc6280.md §4): IRQ in the last cycle, NMI with the edge by the
      // second-to-last; the vector is chosen when the interrupt is decided
      logic       poll_h;
      logic [1:0] vsel_n;
      assign poll_h = nmi_p | (~p_i & (~tiq_n | ~irq1_n | ~irq_n));
      assign vsel_n = nmi_p ? 2'd0 : (~tiq_n ? 2'd1 : (~irq1_n ? 2'd2 : 2'd3));
      // end of BRK and of the sequences: I goes to 1, NMI only
      assign intr_h  = adv_h ? (h_vh ? nmi_p : ((nh_t0 & (hw_n == 3'd0) & ~h_r0) ? poll_h : intr)) : poll_h;
      assign poll_se = hp & (hw == 3'd1);
      assign nmi_clr_h = nmi_p & (adv_h ? (h_vh | (nh_t0 & (hw_n == 3'd0) & ~h_r0 & poll_h)) : poll_se);
      assign nmi_set_h = 1'b0;

      // --- registered outputs: no access in the wait cycles
      assign rw_h   = adv_h ? ((hw_n != 3'd0) ? 1'b1 : rw_n) : ((hw == 3'd1) ? pend[2] : 1'b1);
      assign sync_h = adv_h ? ((hw_n != 3'd0) ? 1'b0 : nh_t0) : ((hw == 3'd1) ? pend[1] : 1'b0);
      assign st_h   = nh[4:0];

      // --- operands
      assign use_idx_h = ((h_t1 | x_tb) & indexed & ~((fam == 2'd3) & idx[1])) | (h_ptl & c_izy);
      assign rd_on_h   = ~use_idx_h & ~(h_ea & cl_rmw & ~tb);
      logic rbclr_h;
      assign rbclr_h = ((h_t1 | x_tb) & ~use_idx_h & (fam != 2'd0)) | (h_ptl & ~c_izy) | h_ptx | h_pclw | h_vl | h_pll |
                       (h_ea & cl_rmw & (row.rmw == RM_RMW_INC)) | (h_t1 & c_clr);
      // TMA: the MPR of the lowest bit; no bit: 00 (choice)
      logic [7:0] tma_v;
      always_comb begin
        tma_v = 8'h00;
        for (int i = 7; i >= 0; i--) if (data_in[i]) tma_v = mpr[i*8 +: 8];
      end
      logic [7:0] bitk;
      assign bitk  = 8'h01 << ir[6:4];
      assign rb_en_h = adv_h & ~h_pchw & ~h_pclw;
      assign rb_h  = x_tmr ? data_in :
                     ((h_t1 & c_tma) ? tma_v :
                     ((h_ea & c_tst) ? blen[7:0] :
                     ((h_ea & tb) ? ((row.rd[0] ? r : bitk) ^ {8{row.alu == RM_ALU_AND}}) :
                     ((h_abh | h_pth) ? data_in : (rbclr_h ? 8'h00 : r)))));

      // --- read data and data to write
      logic m_hold, m_store;
      assign m_hold  = h_br2 | h_br3 | h_sd | h_pchw | h_pclw | h_wn | h_dx | h_ptx | x_tmi | x_tmr | x_tmw |
                       x_xi | x_xw | x_xi2 | (h_abh & c_jsr);
      assign m_store = (nh == {1'b0, RM_ST_PSH}) | ((nh == {1'b0, RM_ST_WR}) & ~c_st);
      assign m_en_h  = adv_h & ~m_hold;
      assign m_h     = h_wo ? v : (m_store ? stv : ((h_abh | h_pth) ? v : data_in));

      // --- address adder: base, operand, carry
      logic [15:0] lgc, hbase;
      logic [7:0]  hop;
      logic        hci, hbm;
      assign lgc = {lah, addr[12:0]};
      always_comb begin
        hbase = lgc;
        hop   = 8'h00;
        hci   = 1'b0;
        hbm   = 1'b0;
        if (h_fix)               hbase = {rb, m};
        else if (x_xi)           hbase = dst;
        else if (x_xi2)          hbase = ~blnz ? {8'h21, s} : src;
        if ((h_t0 & ~intr) | (h_t1 & ((row.bytes != 2'd1) & ~c_bsr | (cl_brk & ~intr))) | x_tb |
            (h_abh & ~cl_jmp & ~c_jsr) | h_bbo | h_rtsx | x_tr | ((h_ptl | h_sd | h_pl | h_pll | h_vl | x_rs1 | x_rs2)) |
            ((x_xr | x_xw) & ~c_tdd)) begin
          hop = 8'h01;
          hci = 1'b1;
        end
        if (h_pchw | h_pclw | h_pw | h_psh | x_tp1 | x_tp2 | ((x_xr | x_xw) & c_tdd)) begin
          hop = 8'hFF;
          hci = 1'b1;
          hbm = 1'b1;
        end
        if (x_xi)                hop = {7'd0, alt & c_tia};
        if (x_xi2)               hop = ~blnz ? 8'hFE : {7'd0, alt & c_tai};
        if (x_xi | x_xi2)        hci = 1'b1;
        if (h_br2)               hop = m;
        if (h_br3) begin         hbm = cy & m[7]; end
      end
      // carry into the high byte: zero page and stack stay in their page
      logic zp_wrap;
      assign zp_wrap = (h_ptl & ~cl_jmp) | h_sd | h_pl | h_pll | x_rs1 | x_rs2 | h_pchw | h_pclw | h_pw | h_psh |
                       x_tp1 | x_tp2 | (x_xi2 & ~blnz);
      assign lad_h = {1'b0, hbase[7:0]} + {1'b0, hop};
      // high byte = hbase[15:8] + {8{hd}} + hc, with hc = (hci & lco & ...) | hcx: the two possible
      // sums are ready before the low carry lco, which selects last (ha9_h[0] is not used)
      logic       hd, hcx, hc1;
      logic [7:0] hb, hinc, hdec, hs0, hs1;
      assign hd   = hbm & ~zp_wrap & ~h_br3 | (h_br3 & cy & m[7]);
      assign hcx  = (h_br3 & cy & ~m[7]) | (h_fix & cy);
      assign hc1  = (hci & ~zp_wrap & ~h_br2) | hcx;
      assign hb   = hbase[15:8];
      assign hinc = hb + 8'd1;
      assign hdec = hb - 8'd1;
      assign hs0  = hcx ? (hd ? hb : hinc) : (hd ? hdec : hb);
      assign hs1  = hc1 ? (hd ? hb : hinc) : (hd ? hdec : hb);
      assign ha9_h = {lco ? hs1 : hs0, ~(lco ? hc1 : hcx)};

      // --- logical address of the next cycle. ls tells where its page comes from (ln[15:13]): it
      //     is assigned in the same branch as ln, and the MPR lookup is done beforehand for each
      //     source
      localparam logic [2:0] LS_ADD = 3'd0, LS_DIN = 3'd1, LS_PC = 3'd2, LS_LGC = 3'd3,
                             LS_RBM = 3'd4, LS_SRC = 3'd5, LS_P1 = 3'd6, LS_P7 = 3'd7;
      logic [15:0] ln;
      logic [2:0]  ls;
      logic        to_st;
      always_comb begin
        to_st = 1'b0;
        ln    = {hadd, ladd};
        ls    = LS_ADD;
        if (h_t0) begin
          // transfer (blk0): the stack immediately, selected last further below (bk)
        end
        else if (h_t1) begin
          if (c_st) begin                             to_st = 1'b1; ln = {14'd0, ir[4] | ir[5], ir[5]}; end
          else if (c_push | c_pull | cl_rts | cl_rti | c_bsr | cl_brk) begin ln = {8'h21, s}; ls = LS_P1; end
          else if (c_bb)                              begin ln = {8'h20, data_in}; ls = LS_P1; end
        end
        else if (h_zpi)                               begin ln = {8'h20, sum}; ls = LS_P1; end
        else if (h_pth)                               begin ln = cl_jmp ? {data_in, sum} : pc; ls = cl_jmp ? LS_DIN : LS_PC; end
        else if (h_abh) begin
          if (cl_jmp & ~fam[0] & ~idx[0])             begin ln = {data_in, sum}; ls = LS_DIN; end
          else if (c_jsr)                             begin ln = {8'h21, s}; ls = LS_P1; end
          else if (cl_jmp)                            begin ln = lgc; ls = LS_LGC; end
        end
        else if (h_fix)                               ln = {hadd, ladd};
        else if (h_ea)                                begin ln = (cl_rmw | c_top) ? lgc : pc; ls = (cl_rmw | c_top) ? LS_LGC : LS_PC; end
        else if (h_wo | h_ptx | h_dx | x_tmr | x_xr | x_xw) begin ln = lgc; ls = LS_LGC; end
        else if (h_wn | h_wr | h_psh | h_r0 | x_tp3 | x_tmw | x_rs3) begin ln = pc; ls = LS_PC; end
        else if (h_pw) begin
          ln = cl_brk ? {8'hFF, 4'b1111,
                         res ? 3'b111 : (~intr ? 3'b011 :
                         ((vsel == 2'd0) ? 3'b110 : (vsel == 2'd1) ? 3'b101 :
                          (vsel == 2'd2) ? 3'b100 : 3'b011)), 1'b0} : pc;
          ls = cl_brk ? LS_P7 : LS_PC;
        end
        else if (h_pclw) begin
          ln = c_bsr ? pc : (cl_jsr ? {rb, m} : {hadd, ladd});
          ls = c_bsr ? LS_PC : (cl_jsr ? LS_RBM : LS_ADD);
        end
        else if (h_pl)                                begin ln = cl_rti ? {hadd, ladd} : pc; ls = cl_rti ? LS_ADD : LS_PC; end
        else if (h_plh | h_vh)                        begin ln = {data_in, sum}; ls = LS_DIN; end
        else if (x_tmi)                               begin ln = {8'h20, x}; ls = LS_P1; end
        else if (x_tr6)                               begin ln = src; ls = LS_SRC; end
        if (h_wo | h_ptx | h_dx) begin ln = lgc; ls = LS_LGC; end
      end

      // --- MPR: physical address of the next cycle. Each page source has its own lookup, done
      //     beforehand; the selection by ls comes after, and for the adder the low carry lco selects
      //     last. The adder high byte is hb, hb + 1 or hb - 1 (above): the page of hb + 1 is the
      //     next one if hb[4:0] = 1F, the page of hb - 1 the previous one if hb[4:0] = 00.
      logic [7:0] mp_r;
      logic [2:0] pgb, pgp, pgm;
      logic       hb1s, hb0s;
      logic [7:0] mq0, mqp, mqm, mqhi, mqhd, mq_din, mq_pc, mq_rb, mq_src;
      logic [7:0] mqs0 /* synthesis keep */;
      logic [7:0] mqs1 /* synthesis keep */;
      assign pgb    = hb[7:5];
      assign pgp    = pgb + 3'd1;
      assign pgm    = pgb - 3'd1;
      assign hb1s   = &hb[4:0];
      assign hb0s   = ~|hb[4:0];
      assign mq0    = mpr[pgb*8 +: 8];
      assign mqp    = mpr[pgp*8 +: 8];
      assign mqm    = mpr[pgm*8 +: 8];
      assign mqhi   = hb1s ? mqp : mq0;                            // page of hb + 1
      assign mqhd   = hb0s ? mqm : mq0;                            // page of hb - 1
      assign mqs0   = hcx ? (hd ? mq0 : mqhi) : (hd ? mqhd : mq0);   // as hs0
      assign mqs1   = hc1 ? (hd ? mq0 : mqhi) : (hd ? mqhd : mq0);   // as hs1
      assign mq_din = mpr[data_in[7:5]*8 +: 8];
      assign mq_pc  = mpr[pc[15:13]*8 +: 8];
      assign mq_rb  = mpr[rb[7:5]*8 +: 8];
      assign mq_src = mpr[src[15:13]*8 +: 8];
      assign mp_r   = mpr[lah*8 +: 8];
      // page sources that depend only on control and registers (om, olp); for LS_ADD and
      // LS_DIN the value does not matter: they are selected by s_add and s_din (below)
      logic [7:0] om;
      logic [2:0] olp;
      always_comb begin
        case (ls)
          LS_PC:   begin olp = pc[15:13];  om = mq_pc;      end
          LS_LGC:  begin olp = lah;        om = mp_r;       end
          LS_RBM:  begin olp = rb[7:5];    om = mq_rb;      end
          LS_SRC:  begin olp = src[15:13]; om = mq_src;     end
          LS_P1:   begin olp = 3'd1;       om = mpr[15:8];  end
          default: begin olp = 3'd7;       om = mpr[63:56]; end   // LS_P7 (LS_ADD, LS_DIN: ignored)
        endcase
      end
      // transfer at T0: logical address {21, S}, with the S that the previous instruction (TXS)
      // writes now; page 21 = MPR1. Selected last: the incoming opcode does not go through ln and
      // the MPR.
      logic       bk;
      logic [7:0] bks;
      assign bk  = h_t0 & blk0;
      assign bks = q.wr[3] ? rsl : s;
      logic refresh;
      assign refresh = adv_se & (hw == 3'd1) & ~sx & (st == RM_ST_T0);   // after TAM: lgc, new map

      // --- page registers (addr[15:13], ph, lah): next value written in full (reset,
      //     load, wait, hold) and split on the late-arriving signals, which
      //     select in the last two levels among values already ready:
      //       u = s_add ? (lco ? A1 : A0) : O      D = s_din ? (from data_in) : (s_bk ? MPR1 : u)
      //     O depends only on control and registers; A0/A1 = page of hs0/hs1 (lco = 0/1).
      //     At T0 ls = LS_ADD: s_bk and s_din are never active together. Same values as before in
      //     every case.
      logic e_mp;
      logic s_add /* synthesis keep */;
      logic s_din /* synthesis keep */;
      logic s_bk  /* synthesis keep */;
      assign e_mp  = adv_h & ~to_st;              // the value comes from the next cycle's page
      assign s_add = e_mp & (ls == LS_ADD);
      assign s_din = e_mp & (ls == LS_DIN);
      assign s_bk  = adv_h & h_t0 & blk0;         // bk; at T0 to_st = 0
      logic [4:0] ph_o, ph_u, ph_d;
      logic [4:0] ph_x /* synthesis keep */;
      logic [2:0] lah_o, lah_u, lah_d;
      logic [2:0] lah_x /* synthesis keep */;
      logic [2:0] ahi_o, ahi_u, ahi_d;
      logic [2:0] ahi_x /* synthesis keep */;
      logic [12:0] alo_d;
      // without the next cycle's page (with adv_h, to_st holds here: page 7, ph 1F)
      assign ph_o  = rst ? 5'd0 : (ss_load ? sih.ph : (adv_h ? 5'h1F : (refresh ? mp_r[7:3] : ph)));
      assign lah_o = rst ? 3'd0 : (ss_load ? sih.lah : (adv_h ? 3'b111 : lah));
      assign ahi_o = rst ? 3'd0 : (adv_h ? 3'b111 : (refresh ? mp_r[2:0] : addr[15:13]));
      assign ph_x  = e_mp ? om[7:3] : ph_o;
      assign lah_x = e_mp ? olp : lah_o;
      assign ahi_x = e_mp ? om[2:0] : ahi_o;
      assign ph_u  = s_add ? (lco ? mqs1[7:3] : mqs0[7:3]) : ph_x;
      assign lah_u = s_add ? (lco ? hs1[7:5] : hs0[7:5]) : lah_x;
      assign ahi_u = s_add ? (lco ? mqs1[2:0] : mqs0[2:0]) : ahi_x;
      assign ph_d  = s_din ? mq_din[7:3] : (s_bk ? mpr[15:11] : ph_u);
      assign lah_d = s_din ? data_in[7:5] : (s_bk ? 3'b001 : lah_u);
      assign ahi_d = s_din ? mq_din[2:0] : (s_bk ? mpr[10:8] : ahi_u);
      // low byte and addr[12:8]: as before (refresh and no cycle: hold)
      assign alo_d = rst ? 13'd0 : (adv_h ? (bk ? {5'b00001, bks} : ln[12:0]) : addr[12:0]);
      // the savestate load (ld) is selected by the register, before addr_h
      assign addr_en_h = 1'b1;
      assign addr_h    = {ahi_d, alo_d};

      // --- PC
      logic pc_inc;
      assign pc_inc = (h_t0 & ~intr) | (h_t1 & (((row.bytes != 2'd1) & ~c_bsr) | (cl_brk & ~intr))) |
                      x_tb | (h_abh & ~cl_jmp & ~c_jsr) | h_bbo | h_rtsx | x_tr | h_br2 | h_br3;
      assign pc_en_h = rst | (adv_h & (pc_inc | (h_abh & cl_jmp & ~fam[0] & ~idx[0]) | (h_pth & cl_jmp) |
                                       h_plh | h_vh | (h_pclw & c_jsr)));
      assign pc_h    = rst ? 16'h0000 :
                       ((h_abh | h_pth | h_plh | h_vh) & ~pc_inc ? {data_in, sum} :
                       ((h_pclw & c_jsr) ? {rb, m} : {hadd, ladd}));

      // --- S
      logic s_stk_h;
      assign s_stk_h = h_pchw | h_pclw | h_pw | h_psh | h_sd | (h_pl & cl_rti) | h_pll;
      assign s_en_h  = rst | (adv_h & (q.wr[3] | s_stk_h));
      assign s_h     = rst ? 8'h00 : (q.wr[3] ? rsl : ladd);

      // --- A, X, Y: execution, swaps (SXY, SAX, SAY), restore after the transfers
      logic sw;
      assign sw     = adv_h & h_t1 & c_swp;
      assign a_en_h = (adv_h & q.wr[0]) | (sw & row.rd[0]) | (adv_h & x_rs2);
      assign x_en_h = (adv_h & q.wr[1]) | (sw & row.rd[1]) | (adv_h & x_rs1);
      assign y_en_h = (adv_h & q.wr[2]) | (sw & row.rd[2]) | (adv_h & x_rs3);
      assign a_h    = q.wr[0] ? rsl : (x_rs2 ? data_in : (row.rd[1] ? x : y));
      assign x_h    = q.wr[1] ? rsl : (x_rs1 ? data_in : (row.rd[0] ? a : y));
      assign y_h    = q.wr[2] ? rsl : (x_rs3 ? data_in : (row.rd[0] ? a : x));
      assign ir_en_h = adv_h & h_t0;

      assign cy_h  = h_br2 ? br_cross : hco;

      // --- execution
      assign wq_h    = h_ea & cl_rmw;
      assign tm_q    = x_tmr;
      assign xq_h    = (nh_t0 & ~h_plh & ~h_r0 & ~x_tmw & ~(h_dx & c_top)) | h_pl | x_tmr;
      assign vkeep_h = q_sum & p_d & DECIMAL;     // BCD ADC, SBC: V unchanged (docs/03-huc6280.md §1)

      // decimal SBC: every digit outside 0-9 loses 6 (modulo 16) and passes a borrow to the next
      // digit; the borrow of the low digit is already in the carry of the high one (hc). ADC as on
      // the 65C02. N and Z from the result.
      logic la_h, ha_h;
      assign la_h  = dd & q_sum & q.l[0] & (~lc | (lo6[4] & (lo6[3] | lo6[2])));
      assign ha_h  = dd & q_sum & q.l[0] & (~hco | (hi6[4] & (hi6[3] | hi6[2])));
      assign rsl_h = {adj(v[7:4], h6, ha_h), adj(v[3:0], l6, la_h)};
      assign z_h   = (rsl_h == 8'h00);   // TSB, TRB: from the value written (docs/03-huc6280.md §7)

      // --- data out
      always_comb begin
        dout_h = m;
        if (h_pchw)      dout_h = pc[15:8];
        else if (h_pclw) dout_h = pc[7:0];
        else if (h_pw)   dout_h = {p_n, p_v, t, ~intr, p_d, p_i, p_z, p_c};
        else if (x_tp1)  dout_h = y;
        else if (x_tp2)  dout_h = a;
        else if (x_tp3)  dout_h = x;
        else if (x_tmw)  dout_h = rsl;
      end

      // --- HuC6280 registers
      always_ff @(posedge clk) begin
        if (rst) begin
          mpr   <= '0;
          sx    <= 1'b0;
          hw    <= 3'd0;
          hp    <= 1'b0;
          pend  <= 3'b011;
          vma_r <= 1'b1;
          t     <= 1'b0;
          tx    <= 1'b0;
          hsm_r <= 1'b0;
          vsel  <= 2'd0;
        end
        else if (ss_load) begin
          mpr   <= sih.mpr;
          sx    <= sih.sx;
          hw    <= sih.hw;
          hp    <= sih.hp;
          pend  <= sih.pend;
          vma_r <= sih.vma;
          t     <= sih.t;
          tx    <= sih.tx;
          hsm_r <= sih.hsm;
          vsel  <= sih.vsel;
        end
        else if (adv_h) begin
          sx <= nh[5];
          if (hw_n != 3'd0) begin
            hw    <= hw_n;
            hp    <= nh_t0 & ~h_r0;
            pend  <= {rw_n, nh_t0, vma_n};
            vma_r <= 1'b0;
          end
          else vma_r <= vma_n;
          if (h_t1 & c_tam)
            for (int i = 0; i < 8; i++) if (data_in[i]) mpr[i*8 +: 8] <= a;
          if (h_t1 & c_cs)  hsm_r <= ir[7];
          if (h_t1 & c_set) t <= 1'b1;
          else if (h_vh) t <= 1'b0;   // handler entry: T = 0 (choice; not in docs/03-huc6280.md)
          else if (h_t0 & ~intr) begin
            tx <= (q.src == 2'b11) ? m[5] : t;   // PLP in the same cycle: lgc, T as read
            t  <= 1'b0;
          end
          else if ((q.src == 2'b11) & q.fl[2]) t <= m[5];   // RTI
          if (h_vh | (nh_t0 & (hw_n == 3'd0) & ~h_r0)) vsel <= h_vh ? 2'd0 : vsel_n;
        end
        else if (adv_se) begin
          hw <= hw - 3'd1;
          if (hw == 3'd1) begin
            vma_r <= pend[0];
            if (hp) vsel <= vsel_n;
          end
        end
      end

      // page registers: next value in full (above)
      always_ff @(posedge clk) begin
        ph  <= ph_d;
        lah <= lah_d;
      end

      // block transfers (docs/03-huc6280.md §3; huc6280_bus.tsv)
      // the length after the cycle; blnz = (blen != 0) is registered with it and removes the 16-bit
      // compare from the address paths
      always_comb begin
        blen_n = blen;
        if (st == 5'd11 && sx) blen_n[7:0]  = data_in;
        if (x_tr6)             blen_n[15:8] = data_in;
        if (h_t1 & c_tst)      blen_n[7:0]  = data_in;      // TST: the immediate waits here
        if (x_xw)              blen_n       = blen - 16'd1;
      end
      always_ff @(posedge clk) begin
        if (ss_load) begin
          src <= sih.src;
          dst <= sih.dst;
          blen <= sih.blen;
          blnz <= |sih.blen;
          alt <= sih.alt;
        end
        else if (adv_h) begin
          if (st == 5'd7  && sx) src[7:0]  <= data_in;
          if (st == 5'd8  && sx) src[15:8] <= data_in;
          if (st == 5'd9  && sx) dst[7:0]  <= data_in;
          if (st == 5'd10 && sx) dst[15:8] <= data_in;
          blen <= blen_n;
          blnz <= |blen_n;
          if (x_tr6) alt <= 1'b0;
          if (x_xr) begin
            if (c_tai) alt <= ~alt;
            else       src <= {hadd, ladd};
          end
          if (x_xw) begin
            if (c_tia)       alt <= ~alt;
            else if (!c_tin) dst <= {hadd, ladd};
          end
        end
      end

      /* verilator lint_off UNUSEDSIGNAL */
      logic unused_h;
      assign unused_h = &{1'b0, h_wr, h_r0, x_tp3, nmi_set_h, c_undef, c_blk, ln[15:13]};
      /* verilator lint_on UNUSEDSIGNAL */
    end
    // =======================================================================================
    // 65816 (docs/04-65816.md, docs/06-integration.md §5), C816 = 1. Own datapath; with C816 = 0
    // the block is absent. addr, rw and sync are the core registers: here their next value is
    // computed (addr_k, rw_k, sync_k), which the core takes after its own blocks. At the close of
    // every cycle (cen) the type, the address and the lines of the next cycle are written
    // (registered, valid for the whole cycle). The operation of the instruction executes at the T0
    // of the next one (on the registers and on opd), as in the rest of the core: ABORT, which must
    // not change registers, skips that step and restores S.
    // Declared choices: STP keeps internal cycles at PBR,PC+1 until reset (the chip stops the
    // clock); the cycle in which rst falls is still a reset cycle (VDA = VPA = 0), cycle 1 of the
    // sequence starts at the first cen after it (like R0 of the NMOS); A, PC, SL, XL, YL, N, V, Z,
    // C at 0 on reset.
    // =======================================================================================
    if (C816) begin : g_816
      localparam logic [4:0] K_T0  = 5'd0,  K_O1  = 5'd1,  K_O2  = 5'd2,  K_O3   = 5'd3,  K_DIO = 5'd4,
                             K_IOT = 5'd5,  K_IOT2 = 5'd6, K_IOH = 5'd7,  K_IX   = 5'd8,  K_PL  = 5'd9,
                             K_PH  = 5'd10, K_PB  = 5'd11, K_DL  = 5'd12, K_DH   = 5'd13, K_RL  = 5'd14,
                             K_RH  = 5'd15, K_MOD = 5'd16, K_WH  = 5'd17, K_WL   = 5'd18, K_SW  = 5'd19,
                             K_SR  = 5'd20, K_VL  = 5'd21, K_VH  = 5'd22, K_MR   = 5'd23, K_MW  = 5'd24,
                             K_MIO = 5'd25, K_MIO2 = 5'd26, K_WT = 5'd27, K_BIO2 = 5'd28, K_IOP = 5'd29,
                             K_RST = 5'd30;
      // byte of the stack sequences
      localparam logic [1:0] SB_B = 2'd0, SB_H = 2'd1, SB_L = 2'd2, SB_P = 2'd3;
      // sequences without opcode
      localparam logic [2:0] SQ_NO = 3'd0, SQ_IRQ = 3'd1, SQ_NMI = 3'd2, SQ_ABT = 3'd3, SQ_RES = 3'd4;

      // --- state
      logic [15:0] ka, kx, ky, ks, kd, kpc, kipc, kis, kaa, kopd;
      logic [7:0]  kdb, kpb, kp, kir, kol, koh, kob, kab, kbank, kdo;
      logic        ke, kvda, kvpa, kvpb, kmlb, knmis, knmip, kabq;
      logic [4:0]  ck;
      logic [1:0]  ksb, kwk;
      logic [2:0]  ksk, kpend;
      rm816_row_t  kr, kr_d;      // row of the current instruction; row of the incoming opcode

      rm6502_ss816_t si8, so8;
      assign si8 = rm6502_ss816_t'(ss_din);
      always_comb begin
        so8.addr = addr;   so8.rw  = rw;    so8.sync = sync;  so8.bank = kbank; so8.vda = kvda;
        so8.vpa  = kvpa;   so8.vpb = kvpb;  so8.mlb  = kmlb;  so8.dout = kdo;
        so8.a    = ka;     so8.x   = kx;    so8.y    = ky;    so8.s    = ks;    so8.d   = kd;
        so8.pc   = kpc;    so8.ipc = kipc;  so8.is_  = kis;   so8.aa   = kaa;   so8.opd = kopd;
        so8.db   = kdb;    so8.pb  = kpb;   so8.p    = kp;    so8.ir   = kir;   so8.ol  = kol;
        so8.oh   = koh;    so8.ob  = kob;   so8.ab   = kab;   so8.e    = ke;    so8.ck  = ck;
        so8.sb   = ksb;    so8.wk  = kwk;   so8.sk   = ksk;   so8.pend = kpend; so8.nmi_s = knmis;
        so8.nmi_p = knmip; so8.abq = kabq;
        so8.res  = kres;  so8.fc  = kfc;  so8.fv  = kfv;  so8.fnb  = kfnb; so8.c8 = kc8;  so8.bx = kbx;
      end
      assign ss_k = so8;
      assign ss_dout[SSW-1:$bits(rm6502_ss_t)] = ss_k[SSW-1:$bits(rm6502_ss_t)];

      // row of the incoming opcode; 00 on reset and in the sequences (BRK); from the IR of the
      // chain on savestate load
      logic [7:0] kdi;
      assign kdi = rst ? 8'h00 : (ld ? si8.ir : (((ck == K_T0) & (kpend != SQ_NO)) ? 8'h00 : data_in));
      rm6502_d816 u_d816 (.opc(kdi), .row(kr_d));

      // --- helpers
      logic        adv8, mf, xf, w16, dlnz, dpw, s16, nmi_e, abn, btk, pwr;
      logic [15:0] kidx, rgv, kstv, pcv;
      logic [7:0]  pby;
      logic [2:0]  kpoll;
      assign adv8  = cen & ~rst & ~ss_load & rdy;     // RDY also on writes (docs/06-integration.md §5)
      assign mf    = kp[5];
      assign xf    = kp[4];
      assign w16   = (kr.wd == RM8_W_16) | ((kr.wd == RM8_W_M) & ~mf) | ((kr.wd == RM8_W_X) & ~xf);
      assign dlnz  = (kd[7:0] != 8'h00);
      assign dpw   = ke & ~dlnz;          // 6502 modes in emulation with DL = 0: stay in the page
      assign pwr   = dpw & ((kr.am == RM8_IND) | (kr.am == RM8_INX) | (kr.am == RM8_INY));
      assign s16   = kr.s16 | ~ke;        // in emulation, 8-bit S in page 1, barring exceptions
      assign kidx  = kr.iy ? ky : kx;
      assign nmi_e = knmis & ~nmi_n;      // NMI edge in this cycle
      assign abn   = kabq | ~abort_n;     // ABORT arrived (also in this cycle)
      always_comb begin
        case (kr.rg)
          RM8_R_A:  rgv = ka;
          RM8_R_X:  rgv = kx;
          RM8_R_Y:  rgv = ky;
          RM8_R_S:  rgv = ks;
          RM8_R_D:  rgv = kd;
          RM8_R_DB: rgv = {8'h00, kdb};
          RM8_R_PB: rgv = {8'h00, kpb};
          default:  rgv = {8'h00, ke ? {kp[7:6], 2'b11, kp[3:0]} : kp};   // PHP: in emulation B = 1
        endcase
      end
      assign kstv  = (kr.op == RM8_O_STZ) ? 16'h0000 : rgv;
      assign pcv  = (ksk == SQ_ABT) ? kipc : kpc;          // aborted opcode (docs/04-65816.md §6)
      // P saved by BRK, COP and interrupts; in emulation bit 5 = 1 and B: 1 for BRK and COP
      // (choice for COP, docs/04-65816.md §4 names only BRK), 0 for IRQ, NMI, ABORT (note 11)
      assign pby  = ke ? {kp[7:6], 1'b1, (ksk == SQ_NO), kp[3:0]} : kp;
      // IRQ in the last cycle; NMI with the edge by the second-to-last (registered); ABORT first
      assign kpoll = abn ? SQ_ABT : (knmip ? SQ_NMI : ((~irq_n & ~kp[2]) ? SQ_IRQ : SQ_NO));
      always_comb begin
        case (kr.rg)
          3'd0:    btk = (kp[7] == kr.rd[0]);
          3'd1:    btk = (kp[6] == kr.rd[0]);
          3'd2:    btk = (kp[0] == kr.rd[0]);
          3'd3:    btk = (kp[1] == kr.rd[0]);
          default: btk = 1'b1;                    // BRA
        endcase
      end

      // --- ALU in the last cycle of the instruction. Operations on the data: r = A, X or Y (the
      //     row), m = the data as it will be in opd after this cycle. Implied modes: m = the register
      //     of the row. The result, C, V and the N of BIT are registered (kres, kfc, kfv, kfnb); at
      //     the next T0 N, Z and P are formed and written: same values as before, computed one cycle
      //     earlier.
      logic [15:0] u_r, u_m, u_mr, u_ma, u_res, u_dres, dg0, dg1;
      logic [16:0] u_s17;
      logic        u_ci, u_ca, u_n, u_v, u_c, u_dm, u_dc, u_dv, u_vb, u_cb, d_top3, u_add;
      logic [3:0]  dgg, dgp;
      /* verilator lint_off UNUSEDSIGNAL */
      logic [3:0]  dr0, dr1;                               // digits 1 and 3 are needed (8/16-bit V)
      /* verilator lint_on UNUSEDSIGNAL */
      logic [4:0]  dcy;
      logic [5:0]  ds0, ds1;
      assign u_r   = (kr.rg == RM8_R_X) ? kx : ((kr.rg == RM8_R_Y) ? ky : ka);   // ORA ... CMP, BIT, INC, DEC
      // data: in the last cycle the high byte is read (16 bits: the low one is already in opd) or
      // the low byte (8 bits)
      assign u_m   = w16 ? {data_in, kopd[7:0]} : {kopd[15:8], data_in};
      assign u_mr  = rgv;                                  // implied: A, X, Y, S, D
      assign u_ci  = kp[0];
      assign u_dm  = kp[3] & DECIMAL & ((kr.op == RM8_O_ADC) | (kr.op == RM8_O_SBC));
      // INC and DEC in the same adder: r + 0 + 1, r + FFFF + 0; MVN, MVP: A - 1 (rg = A)
      logic u_dcm;
      assign u_dcm = (kr.op == RM8_O_DEC) | (kr.op == RM8_O_MVN) | (kr.op == RM8_O_MVP);
      assign u_ma  = (kr.op == RM8_O_INC) ? 16'h0000 : (u_dcm ? 16'hFFFF :
                     (((kr.op == RM8_O_SBC) | (kr.op == RM8_O_CMP)) ? ~u_m : u_m));
      assign u_ca  = ((kr.op == RM8_O_CMP) | (kr.op == RM8_O_INC)) ? 1'b1 : (u_dcm ? 1'b0 : u_ci);
      assign u_s17 = {1'b0, u_r} + {1'b0, u_ma} + {16'd0, u_ca};
      assign u_cb  = w16 ? u_s17[16] : (u_s17[8] ^ u_r[8] ^ u_ma[8]);   // carry into bit 8
      assign u_vb  = w16 ? (~(u_r[15] ^ u_ma[15]) & (u_r[15] ^ u_s17[15]))
                         : (~(u_r[7] ^ u_ma[7]) & (u_r[7] ^ u_s17[7]));
      // per-digit decimal (docs/04-65816.md §4): ADC d = a + m + carry, if d > 9 d += 6, carry = d > 9;
      // SBC d = a - m - borrow, if d < 0 d -= 6 and borrow 1. Same adder per digit: SBC adds the 15's
      // complement of the digit, t = a + 15 - m + c = a - m - borrow + 16 (c = 1 - borrow): carry if
      // t >= 16, otherwise the digit gets +10 (i.e. -6). For each digit, the digit corrected with
      // carry-in 0 and 1 is ready beforehand; the carry goes out as generated | propagated & carry-in
      // (g: with 0, p: with 1) and selects last. V from the value before the last digit correction.
      assign u_add = (kr.op == RM8_O_ADC);
      always_comb begin
        for (int i = 0; i < 4; i++) begin
          ds0 = {2'b00, u_r[4*i +: 4]} + {2'b00, u_add ? u_m[4*i +: 4] : ~u_m[4*i +: 4]};
          ds1 = ds0 + 6'd1;
          if (u_add) begin
            dgg[i] = (ds0 > 6'd9);
            dgp[i] = (ds1 > 6'd9);
            dg0[4*i +: 4] = dgg[i] ? (ds0[3:0] + 4'd6) : ds0[3:0];
            dg1[4*i +: 4] = dgp[i] ? (ds1[3:0] + 4'd6) : ds1[3:0];
          end
          else begin
            dgg[i] = ds0[4];
            dgp[i] = ds1[4];
            dg0[4*i +: 4] = dgg[i] ? ds0[3:0] : (ds0[3:0] + 4'd10);
            dg1[4*i +: 4] = dgp[i] ? ds1[3:0] : (ds1[3:0] + 4'd10);
          end
          dr0[i] = ds0[3];
          dr1[i] = ds1[3];
        end
      end
      logic dc0, dc1, dc2, dc3, dc4;
      assign dc0 = u_ci;                                   // carry in (SBC: no borrow)
      assign dc1 = dgg[0] | (dgp[0] & dc0);
      assign dc2 = dgg[1] | (dgp[1] & dc1);
      assign dc3 = dgg[2] | (dgp[2] & dc2);
      assign dc4 = dgg[3] | (dgp[3] & dc3);
      assign dcy = {dc4, dc3, dc2, dc1, dc0};
      always_comb begin
        for (int i = 0; i < 4; i++) u_dres[4*i +: 4] = dcy[i] ? dg1[4*i +: 4] : dg0[4*i +: 4];
        if (!w16) u_dres[15:8] = u_r[15:8];
      end
      assign d_top3 = w16 ? (dcy[3] ? dr1[3] : dr0[3]) : (dcy[1] ? dr1[1] : dr0[1]);
      assign u_dc = w16 ? dcy[4] : dcy[2];
      assign u_dv = u_add
                    ? (~((w16 ? u_r[15] : u_r[7]) ^ (w16 ? u_m[15] : u_m[7])) & ((w16 ? u_r[15] : u_r[7]) ^ d_top3))
                    : (((w16 ? u_r[15] : u_r[7]) ^ (w16 ? u_m[15] : u_m[7])) & ((w16 ? u_r[15] : u_r[7]) ^ d_top3));
      always_comb begin
        case (kr.op)
          RM8_O_ORA:                         u_res = u_r | u_m;
          RM8_O_AND, RM8_O_BIT, RM8_O_BITI:  u_res = u_r & u_m;
          RM8_O_EOR:                         u_res = u_r ^ u_m;
          RM8_O_ADC, RM8_O_SBC:              u_res = u_dm ? u_dres : u_s17[15:0];
          RM8_O_CMP:                         u_res = u_s17[15:0];
          RM8_O_ASL:                         u_res = w16 ? {u_mr[14:0], 1'b0} : {8'h00, u_mr[6:0], 1'b0};
          RM8_O_LSR:                         u_res = w16 ? {1'b0, u_mr[15:1]} : {8'h00, 1'b0, u_mr[7:1]};
          RM8_O_ROL:                         u_res = w16 ? {u_mr[14:0], u_ci} : {8'h00, u_mr[6:0], u_ci};
          RM8_O_ROR:                         u_res = w16 ? {u_ci, u_mr[15:1]} : {8'h00, u_ci, u_mr[7:1]};
          RM8_O_INC, RM8_O_DEC,
          RM8_O_MVN, RM8_O_MVP:              u_res = u_s17[15:0];
          default:                           u_res = (kr.am == RM8_IMP) ? u_mr : u_m;   // transfers, LD
        endcase
        u_c = u_ci;
        u_v = kp[6];
        u_n = w16 ? u_m[15] : u_m[7];                        // used only by BIT
        case (kr.op)
          RM8_O_ADC, RM8_O_SBC: begin u_c = u_dm ? u_dc : u_cb; u_v = u_dm ? u_dv : u_vb; end
          RM8_O_CMP:            u_c = u_cb;
          RM8_O_ASL, RM8_O_ROL: u_c = w16 ? u_mr[15] : u_mr[7];
          RM8_O_LSR, RM8_O_ROR: u_c = u_mr[0];
          RM8_O_BIT:            u_v = w16 ? u_m[14] : u_m[6];
          default: ;
        endcase
      end
      logic [15:0] kres;
      logic        kfc, kfv, kfnb;
      // at T0: N and Z from the registered result (BIT: N from the data), P after the operation
      // flags
      logic        t_n, t_z;
      logic [7:0]  u_p;
      assign t_n = (kr.op == RM8_O_BIT) ? kfnb : (w16 ? kres[15] : kres[7]);
      assign t_z = w16 ? (kres == 16'h0000) : (kres[7:0] == 8'h00);
      always_comb begin
        u_p = kp;
        case (kr.op)
          RM8_O_LD:                                   if (kr.rg != RM8_R_P) begin u_p[7] = t_n; u_p[1] = t_z; end
          RM8_O_ORA, RM8_O_AND, RM8_O_EOR,
          RM8_O_INC, RM8_O_DEC:                       begin u_p[7] = t_n; u_p[1] = t_z; end
          RM8_O_ADC, RM8_O_SBC:                       begin u_p[7] = t_n; u_p[6] = kfv; u_p[1] = t_z; u_p[0] = kfc; end
          RM8_O_CMP, RM8_O_ASL, RM8_O_LSR,
          RM8_O_ROL, RM8_O_ROR:                       begin u_p[7] = t_n; u_p[1] = t_z; u_p[0] = kfc; end
          RM8_O_BIT:                                  begin u_p[7] = t_n; u_p[6] = kfv; u_p[1] = t_z; end
          RM8_O_BITI:                                 u_p[1] = t_z;
          default: ;
        endcase
      end

      // --- memory RMW: the modify in its own cycle, on opd (ASL LSR ROL ROR INC DEC TSB TRB)
      logic [15:0] w_res, w_id;
      logic        w_n, w_z, w_c;
      assign w_id = kopd + ((kr.op == RM8_O_DEC) ? 16'hFFFF : 16'h0001);   // a single +-1
      logic [7:0]  w_p;
      always_comb begin
        case (kr.op)
          RM8_O_TSB: w_res = kopd | ka;
          RM8_O_TRB: w_res = kopd & ~ka;
          RM8_O_ASL: w_res = w16 ? {kopd[14:0], 1'b0} : {8'h00, kopd[6:0], 1'b0};
          RM8_O_LSR: w_res = w16 ? {1'b0, kopd[15:1]} : {8'h00, 1'b0, kopd[7:1]};
          RM8_O_ROL: w_res = w16 ? {kopd[14:0], kp[0]} : {8'h00, kopd[6:0], kp[0]};
          RM8_O_ROR: w_res = w16 ? {kp[0], kopd[15:1]} : {8'h00, kp[0], kopd[7:1]};
          default:   w_res = w_id;                           // INC, DEC
        endcase
        w_n = w16 ? w_res[15] : w_res[7];
        w_z = w16 ? (w_res == 16'h0000) : (w_res[7:0] == 8'h00);
        w_c = ((kr.op == RM8_O_ASL) | (kr.op == RM8_O_ROL)) ? (w16 ? kopd[15] : kopd[7]) : kopd[0];
        w_p = kp;
        if ((kr.op == RM8_O_TSB) | (kr.op == RM8_O_TRB))     // TSB, TRB: Z only, from A AND M
          w_p[1] = w16 ? ((ka & kopd) == 16'h0000) : ((ka[7:0] & kopd[7:0]) == 8'h00);
        else begin
          w_p[7] = w_n;
          w_p[1] = w_z;
          if ((kr.op != RM8_O_INC) & (kr.op != RM8_O_DEC)) w_p[0] = w_c;
        end
      end

      // --- execution at T0 of the previous instruction (row kr): from the values registered in its
      //     last cycle; memory RMWs have already done it
      logic [15:0] x_a, x_x, x_y, x_s, x_d;
      logic [7:0]  x_db, x_p;
      logic        x_e;
      always_comb begin
        x_a = ka; x_x = kx; x_y = ky; x_s = ks; x_d = kd; x_db = kdb; x_p = kp; x_e = ke;
        if (kr.cl != RM8_C_RMW) begin
          case (kr.op)
            RM8_O_LD, RM8_O_ORA, RM8_O_AND, RM8_O_EOR, RM8_O_ADC, RM8_O_SBC,
            RM8_O_ASL, RM8_O_LSR, RM8_O_ROL, RM8_O_ROR, RM8_O_INC, RM8_O_DEC: begin
              x_p = u_p;
              case (kr.rg)
                RM8_R_A:  x_a  = w16 ? kres : {ka[15:8], kres[7:0]};
                RM8_R_X:  x_x  = w16 ? kres : {8'h00, kres[7:0]};
                RM8_R_Y:  x_y  = w16 ? kres : {8'h00, kres[7:0]};
                RM8_R_DB: x_db = kres[7:0];
                RM8_R_D:  x_d  = kres;
                RM8_R_P:  x_p  = kres[7:0];                  // PLP (emulation: M, X below)
                default: ;
              endcase
            end
            RM8_O_CMP, RM8_O_BIT, RM8_O_BITI: x_p = u_p;
            RM8_O_TFR: begin                                 // transfers: rg source, rd destination
              if (kr.rd != RM8_R_S) begin x_p[7] = t_n; x_p[1] = t_z; end
              case (kr.rd)
                RM8_R_A: x_a = w16 ? kres : {ka[15:8], kres[7:0]};
                RM8_R_X: x_x = w16 ? kres : {8'h00, kres[7:0]};
                RM8_R_Y: x_y = w16 ? kres : {8'h00, kres[7:0]};
                RM8_R_S: x_s = ke ? {8'h01, kres[7:0]} : kres;
                RM8_R_D: x_d = kres;
                default: ;
              endcase
            end
            RM8_O_FLG:                                       // rg = bit of P, rd[0] = value
              case (kr.rg)
                3'd0:    x_p[0] = kr.rd[0];
                3'd2:    x_p[2] = kr.rd[0];
                3'd3:    x_p[3] = kr.rd[0];
                default: x_p[6] = kr.rd[0];
              endcase
            RM8_O_REP: x_p = kp & ~kopd[7:0];
            RM8_O_SEP: x_p = kp | kopd[7:0];
            RM8_O_XCE: begin x_e = kp[0]; x_p[0] = ke; end
            RM8_O_XBA: begin x_a = {ka[7:0], ka[15:8]}; x_p[7] = ka[15]; x_p[1] = (ka[15:8] == 8'h00); end
            RM8_O_MVN, RM8_O_MVP: begin                    // X +- 1 in aa (MW), Y +- 1 in opd (MIO)
              x_x  = xf ? {8'h00, kaa[7:0]} : kaa;
              x_y  = xf ? {8'h00, kopd[7:0]} : kopd;
              x_a  = kres;                                   // A - 1 from the ALU in the last cycle
              x_db = kol;                                    // destination bank
            end
            default: ;
          endcase
        end
        // emulation: M = X = 1, S in page 1; X = 1: high bytes of X and Y at 0
        // (docs/04-65816.md §1, §4)
        if (x_e) begin x_p[5:4] = 2'b11; x_s[15:8] = 8'h01; end
        if (x_p[4]) begin x_x[15:8] = 8'h00; x_y[15:8] = 8'h00; end
      end

      // --- next cycle
      logic [4:0]  nk;
      logic        kc8, kbx;
      logic [1:0]  nsb, nwk, prl, wake;
      logic [7:0]  ndo, ndo0, pbv;
      logic [15:0] n_pc, n_aa, n_opd, n_s, n_x, n_y;
      logic [7:0]  n_ol, n_oh, n_ob, n_ab, n_pb, n_p;
      logic        dph, t0, psh, pul, pbs, ldaa, ldab, ldop, nvda, nvpa, nvpb, nmlb, nrw;
      logic [15:0] n_opd_f;
      logic [15:0] kvec;

      // next-cycle address: a single adder, bank + (base + offset + carry), with wrap within the page
      // (wr: low byte only) or carry into the bank (a24); recipe in ac
      localparam logic [2:0] BK_00 = 3'd0, BK_PB = 3'd1, BK_DB = 3'd2, BK_AB = 3'd3, BK_DI = 3'd4, BK_OB = 3'd5,
                             BK_OL = 3'd6;
      localparam logic [3:0] BS_Z = 4'd0, BS_DL = 4'd1, BS_HL = 4'd2, BS_D = 4'd3, BS_S = 4'd4, BS_AA = 4'd5,
                             BS_PC = 4'd6, BS_IP = 4'd7, BS_V = 4'd8, BS_F = 4'd9;
      localparam logic [2:0] OF_0 = 3'd0, OF_IX = 3'd1, OF_X = 3'd2, OF_Y = 3'd3, OF_OL = 3'd4, OF_DI = 3'd5,
                             OF_SX = 3'd6, OF_HL = 3'd7;
      // recipes: {bank, base, offset, carry, wrap, a24}
      localparam logic [12:0] A_00AA   = {BK_00, BS_AA, OF_0,  3'b000},   // 00,aa
                              A_ABAA   = {BK_AB, BS_AA, OF_0,  3'b000},   // ab,aa
                              A_PBAA   = {BK_PB, BS_AA, OF_0,  3'b000},   // PBR,aa
                              A_00AA1  = {BK_00, BS_AA, OF_0,  3'b100},   // 00,aa+1
                              A_DBDL   = {BK_DB, BS_DL, OF_0,  3'b000},   // DBR,data,ol
                              A_PBDL   = {BK_PB, BS_DL, OF_0,  3'b000},   // PBR,data,ol
                              A_00DL   = {BK_00, BS_DL, OF_0,  3'b000},   // 00,data,ol
                              A_DBDLIX = {BK_DB, BS_DL, OF_IX, 3'b001},   // DBR,data,ol + X/Y (24 bit)
                              A_DBDLY  = {BK_DB, BS_DL, OF_Y,  3'b001},   // DBR,data,ol + Y (24 bit)
                              A_DIHL   = {BK_DI, BS_HL, OF_0,  3'b000},   // data,oh,ol
                              A_DIHLX  = {BK_DI, BS_HL, OF_X,  3'b001},   // data,oh,ol + X
                              A_DIHLY  = {BK_DI, BS_HL, OF_Y,  3'b001},   // data,oh,ol + Y
                              A_DBHLY  = {BK_DB, BS_HL, OF_Y,  3'b001},   // DBR,oh,ol + Y
                              A_DIHL1  = {BK_DI, BS_HL, OF_0,  3'b100},   // data, oh,ol + 1 (RTL)
                              A_PBHL   = {BK_PB, BS_HL, OF_0,  3'b000},   // PBR,oh,ol
                              A_PBHL1  = {BK_PB, BS_HL, OF_0,  3'b100},   // PBR, oh,ol + 1 (RTS)
                              A_PBHLX  = {BK_PB, BS_HL, OF_X,  3'b000},   // PBR, oh,ol + X (JPX, JSX)
                              A_OBHL   = {BK_OB, BS_HL, OF_0,  3'b000},   // ob,oh,ol (JSL)
                              A_SOL    = {BK_00, BS_S,  OF_OL, 3'b000},   // 00, S + ol
                              A_PBPCHL = {BK_PB, BS_PC, OF_HL, 3'b000},   // PBR, PC + oh,ol (BRL, PER)
                              A_BTN    = {BK_00, BS_PC, OF_SX, 3'b100},   // PC + 1 + offset (branch)
                              A_DIX    = {BK_DI, BS_Z,  OF_X,  3'b000},   // data,X (MVN, MVP: source)
                              A_OLY    = {BK_OL, BS_Z,  OF_Y,  3'b000},   // ol,Y (destination)
                              A_00V    = {BK_00, BS_V,  OF_0,  3'b000},   // vector
                              A_PBIP   = {BK_PB, BS_IP, OF_0,  3'b000},   // MVN, MVP: repeat or proceed
                              A_X1     = {BK_00, BS_Z,  OF_X,  3'b100},   // X + 1 (MVN)
                              A_XM1    = {BK_00, BS_F,  OF_X,  3'b000},   // X - 1 (MVP)
                              A_Y1     = {BK_00, BS_Z,  OF_Y,  3'b100},   // Y + 1
                              A_YM1    = {BK_00, BS_F,  OF_Y,  3'b000};   // Y - 1
      // source of the next address
      localparam logic [2:0] NS_HOLD = 3'd0, NS_ADR = 3'd1, NS_ADW = 3'd2, NS_PCI = 3'd3, NS_STK = 3'd4,
                             NS_PCK = 3'd5;
      logic [12:0] ac, a_e1c, a_do, a_ix;
      logic [2:0]  a_bk, a_of, nsel;
      logic [3:0]  a_bs;
      logic        a_ci, a_wr, a_24;
      assign {a_bk, a_bs, a_of, a_ci, a_wr, a_24} = ac;
      // data + 1: direct page and stack in bank 0 at 16 bits, the rest at 24 bits
      // (docs/04-65816.md §4)
      assign a_e1c = ((kr.am == RM8_DP) | (kr.am == RM8_DPX) | (kr.am == RM8_DPY) | (kr.am == RM8_SR))
                     ? {BK_00, BS_AA, OF_0, 3'b100} : {BK_AB, BS_AA, OF_0, 3'b101};
      // cycle 2 of the direct-page modes: D + data into aa (in emulation with DL = 0 it stays in the
      // page, except [d], [d],Y and PEI); DPX, DPY, (d,X) then add the index to aa in the internal
      // cycle
      assign a_do  = {BK_00, BS_D, OF_DI, 1'b0,
                      dpw & (kr.am != RM8_INL) & (kr.am != RM8_ILY) & (kr.am != RM8_PEI), 1'b0};
      assign a_ix  = {BK_00, BS_AA, (kr.am == RM8_DPY) ? OF_Y : OF_X, 1'b0, dpw, 1'b0};

      always_comb begin
        if (ksk == SQ_RES)      kvec = 16'hFFFC;
        else if (ksk == SQ_ABT) kvec = ke ? 16'hFFF8 : 16'hFFE8;
        else if (ksk == SQ_NMI) kvec = ke ? 16'hFFFA : 16'hFFEA;
        else if (ksk == SQ_IRQ) kvec = ke ? 16'hFFFE : 16'hFFEE;
        else if (kr.op == RM8_O_COP) kvec = ke ? 16'hFFF4 : 16'hFFE4;
        else                    kvec = ke ? 16'hFFFE : 16'hFFE6;
      end
      assign wake = ~irq_n ? 2'd1 : (nmi_e ? 2'd2 : (knmip ? 2'd1 : 2'd0));   // docs/04-65816.md §5

      // after T0: internal cycle at PBR,PC (implied, accumulator, PHx, PLx, RTI, RTS, RTL, XBA, WAI,
      // STP, WDM), otherwise read of the first operand. From the incoming opcode (65816_opcode.tsv)
      logic t0iot;
      assign t0iot = (data_in == 8'h08) | (data_in == 8'h0A) | (data_in == 8'h0B) | (data_in == 8'h18) | (data_in == 8'h1A) | (data_in == 8'h1B) |
                       (data_in == 8'h28) | (data_in == 8'h2A) | (data_in == 8'h2B) | (data_in == 8'h38) | (data_in == 8'h3A) | (data_in == 8'h3B) |
                       (data_in == 8'h40) | (data_in == 8'h42) | (data_in == 8'h48) | (data_in == 8'h4A) | (data_in == 8'h4B) | (data_in == 8'h58) |
                       (data_in == 8'h5A) | (data_in == 8'h5B) | (data_in == 8'h60) | (data_in == 8'h68) | (data_in == 8'h6A) | (data_in == 8'h6B) |
                       (data_in == 8'h78) | (data_in == 8'h7A) | (data_in == 8'h7B) | (data_in == 8'h88) | (data_in == 8'h8A) | (data_in == 8'h8B) |
                       (data_in == 8'h98) | (data_in == 8'h9A) | (data_in == 8'h9B) | (data_in == 8'hA8) | (data_in == 8'hAA) | (data_in == 8'hAB) |
                       (data_in == 8'hB8) | (data_in == 8'hBA) | (data_in == 8'hBB) | (data_in == 8'hC8) | (data_in == 8'hCA) | (data_in == 8'hCB) |
                       (data_in == 8'hD8) | (data_in == 8'hDA) | (data_in == 8'hDB) | (data_in == 8'hE8) | (data_in == 8'hEA) | (data_in == 8'hEB) |
                       (data_in == 8'hF8) | (data_in == 8'hFA) | (data_in == 8'hFB);

      // relative branch, at the offset read: the target PC + 1 + offset crosses a page if the low byte
      // of PC + 1 plus the offset carries (positive offset) or does not carry (negative)
      logic       bx_n;
      // PC + 1: at T0 from the opcode address, otherwise from PC
      logic [15:0] pcinc;
      assign pcinc = ((ck == K_T0) ? addr : kpc) + 16'd1;
      assign bx_n  = data_in[7] ^ (({1'b0, pcinc[7:0]} + {1'b0, data_in}) > 9'h0FF);

      always_comb begin
        nk = ck; nsb = ksb; nwk = 2'd0; ndo0 = kdo;
        n_pc = kpc; n_opd = kopd; n_ol = kol; n_oh = koh; n_ob = kob; n_pb = kpb; n_p = kp; n_x = kx; n_y = ky;
        dph = 1'b0; t0 = 1'b0; psh = 1'b0; pbv = 8'h00; pbs = 1'b0; pul = 1'b0; prl = SB_L;
        ac = 'x; nsel = NS_HOLD; ldaa = 1'b0; ldab = 1'b0; ldop = 1'b0;     // recipe is don't-care when the adder is unused
        case (ck)
          K_RST: begin t0 = 1'b1; nsel = NS_PCK; end
          K_T0: begin
            if (kpend != SQ_NO) begin nk = K_IOH; n_pc = addr; end          // seq.: IO at PBR,PC
            else begin n_pc = pcinc; nsel = NS_PCI; nk = t0iot ? K_IOT : K_O1; end
          end
          K_O1: begin
            n_pc = pcinc;
            n_ol = data_in;
            case (kr.am)
              RM8_IMM: begin
                n_opd[7:0] = data_in;
                nsel = NS_PCI;
                if (w16) nk = K_O2; else t0 = 1'b1;
              end
              RM8_REP:  begin n_opd[7:0] = data_in; nk = K_IOH; end
              RM8_ABS, RM8_ABX, RM8_ABY, RM8_ABL, RM8_ALX, RM8_BRL, RM8_JMP, RM8_JML, RM8_JPI, RM8_JLI,
              RM8_JPX, RM8_JSR, RM8_JSL, RM8_PEA, RM8_PER, RM8_MV:
                        begin nk = K_O2; nsel = NS_PCI; end
              RM8_DP, RM8_DPX, RM8_DPY, RM8_IND, RM8_INX, RM8_INY, RM8_INL, RM8_ILY, RM8_PEI: begin
                ac = a_do; ldaa = 1'b1;
                if (dlnz) nk = K_DIO;
                else if (kr.am == RM8_DP) begin dph = 1'b1; nsel = NS_ADR; end
                else if ((kr.am == RM8_DPX) | (kr.am == RM8_DPY) | (kr.am == RM8_INX)) nk = K_IOH;
                else begin nk = K_PL; nsel = NS_ADR; end
              end
              RM8_SR, RM8_SRY: nk = K_IOH;
              RM8_BRA: begin
                ac = A_BTN;
                if (btk) begin nk = K_IOH; ldaa = 1'b1; end else begin t0 = 1'b1; nsel = NS_PCI; end
              end
              RM8_JSX:  begin psh = 1'b1; prl = SB_H; pbv = pcinc[15:8]; end
              RM8_BRK:  begin                                // BRK, COP: signature read
                psh = 1'b1;
                prl = ke ? SB_H : SB_B;
                pbv = ke ? pcinc[15:8] : kpb;
                if (~abn) n_pb = 8'h00;                      // after cycle 2 PBR = 00 (note 3)
              end
              default:  begin t0 = 1'b1; nsel = NS_PCI; end
            endcase
          end
          K_DIO: begin
            case (kr.am)
              RM8_DP:                                      begin dph = 1'b1; ac = A_00AA; nsel = NS_ADR; end
              RM8_IND, RM8_INY, RM8_INL, RM8_ILY, RM8_PEI: begin nk = K_PL; ac = A_00AA; nsel = NS_ADR; end
              default:                                     nk = K_IOH;          // DPX, DPY, INX
            endcase
          end
          K_O2: begin
            n_oh = data_in;
            if ((kr.am != RM8_JSR) & (kr.am != RM8_JSX)) n_pc = pcinc;
            case (kr.am)
              RM8_IMM: begin n_opd[15:8] = data_in; t0 = 1'b1; nsel = NS_PCI; end
              RM8_ABS: begin dph = 1'b1; ac = A_DBDL; nsel = NS_ADR; end
              RM8_ABX, RM8_ABY: begin
                ac = A_DBDLIX;                               // AAL + index, from the read of AAL
                if (kc8 | (kr.cl != RM8_C_RD) | ~xf) begin   // note 4
                  nk = K_IX; nsel = NS_ADW; ldaa = 1'b1; ldab = 1'b1;
                end
                else begin dph = 1'b1; nsel = NS_ADR; end
              end
              RM8_ABL, RM8_ALX, RM8_JML: begin nk = K_O3; nsel = NS_PCI; end
              RM8_JSL: begin psh = 1'b1; prl = SB_B; pbv = kpb; end
              RM8_JMP: begin t0 = 1'b1; ac = A_PBDL; nsel = NS_ADR; end
              RM8_JPI, RM8_JLI: begin nk = K_PL; ac = A_00DL; nsel = NS_ADR; ldaa = 1'b1; end
              RM8_PEA: begin psh = 1'b1; prl = SB_H; pbv = data_in; end
              RM8_MV:  begin nk = K_MR; ac = A_DIX; nsel = NS_ADR; end
              default: nk = K_IOH;                           // JPX, JSR, BRL, PER, JSX
            endcase
          end
          K_O3: begin
            n_ob = data_in;
            if (kr.am != RM8_JSL) n_pc = pcinc;
            case (kr.am)
              RM8_ABL: begin dph = 1'b1; ac = A_DIHL; nsel = NS_ADR; end
              RM8_ALX: begin dph = 1'b1; ac = A_DIHLX; nsel = NS_ADR; end
              RM8_JML: begin t0 = 1'b1; ac = A_DIHL; nsel = NS_ADR; end
              default: begin psh = 1'b1; prl = SB_H; pbv = kpc[15:8]; end   // JSL
            endcase
          end
          K_IX:  begin dph = 1'b1; ac = A_ABAA; nsel = NS_ADR; end
          K_IOP: begin dph = 1'b1; ac = A_DBHLY; nsel = NS_ADR; end
          K_IOH: begin
            case (kr.am)
              RM8_DPX, RM8_DPY: begin dph = 1'b1; ac = a_ix; nsel = NS_ADR; end
              RM8_INX: begin nk = K_PL; ac = a_ix; nsel = NS_ADR; ldaa = 1'b1; end
              RM8_SR:  begin dph = 1'b1; ac = A_SOL; nsel = NS_ADR; end
              RM8_SRY: begin nk = K_PL; ac = A_SOL; nsel = NS_ADR; ldaa = 1'b1; end
              RM8_JPX, RM8_JSX: begin nk = K_PL; ac = A_PBHLX; nsel = NS_ADR; ldaa = 1'b1; end
              RM8_JSR: begin psh = 1'b1; prl = SB_H; pbv = kpc[15:8]; end
              RM8_BRL: begin t0 = 1'b1; ac = A_PBPCHL; nsel = NS_ADR; end
              RM8_PER: begin ac = A_PBPCHL; ldaa = 1'b1; psh = 1'b1; prl = SB_H; pbs = 1'b1; end
              RM8_BRA: begin
                if (ke & kbx) nk = K_BIO2;                    // note 6
                else begin t0 = 1'b1; ac = A_PBAA; nsel = NS_ADR; end
              end
              RM8_JSL: begin nk = K_O3; nsel = NS_PCK; end
              RM8_RTS: begin t0 = 1'b1; ac = A_PBHL1; nsel = NS_ADR; end
              RM8_BRK: begin                                  // interrupt, ABORT, reset: cycle 2
                psh = 1'b1;
                prl = ke ? SB_H : SB_B;
                pbv = ke ? pcv[15:8] : kpb;
                if (~abn & (ksk != SQ_RES)) n_pb = 8'h00;
              end
              default: begin t0 = 1'b1; nsel = NS_PCK; end    // REP, SEP
            endcase
          end
          K_BIO2: begin t0 = 1'b1; ac = A_PBAA; nsel = NS_ADR; end
          K_IOT: begin
            case (kr.am)
              RM8_IMP: begin t0 = 1'b1; nsel = NS_PCK; end
              RM8_WDM: begin n_pc = pcinc; t0 = 1'b1; nsel = NS_PCI; end   // 2 bytes
              RM8_PSH: begin psh = 1'b1; prl = w16 ? SB_H : SB_L; pbv = w16 ? rgv[15:8] : rgv[7:0]; end
              default: nk = K_IOT2;
            endcase
          end
          K_IOT2: begin
            case (kr.am)
              RM8_XBA:          begin t0 = 1'b1; nsel = NS_PCK; end
              RM8_WAI, RM8_STP: begin nk = K_WT; if (kr.am == RM8_WAI) nwk = wake; end
              RM8_RTI:          begin pul = 1'b1; prl = SB_P; end
              default:          begin pul = 1'b1; prl = SB_L; end            // PUL, RTS, RTL
            endcase
          end
          K_PL: begin
            n_ol = data_in;
            nk   = K_PH;
            ac   = {((kr.am == RM8_JPX) | (kr.am == RM8_JSX)) ? BK_PB : BK_00, BS_AA, OF_0, 1'b1, pwr, 1'b0};
            nsel = NS_ADR; ldaa = 1'b1;
          end
          K_PH: begin
            n_oh = data_in;
            case (kr.am)
              RM8_IND, RM8_INX: begin dph = 1'b1; ac = A_DBDL; nsel = NS_ADR; end
              RM8_INY: begin
                ac = A_DBDLY;
                if (kc8 | (kr.cl != RM8_C_RD) | ~xf) begin
                  nk = K_IX; nsel = NS_ADW; ldaa = 1'b1; ldab = 1'b1;
                end
                else begin dph = 1'b1; nsel = NS_ADR; end
              end
              RM8_INL, RM8_ILY, RM8_JLI: begin nk = K_PB; ac = A_00AA1; nsel = NS_ADR; ldaa = 1'b1; end
              RM8_SRY: nk = K_IOP;
              RM8_PEI: begin psh = 1'b1; prl = SB_H; pbv = data_in; end
              default: begin t0 = 1'b1; ac = A_PBDL; nsel = NS_ADR; end        // JPI, JPX, JSX
            endcase
          end
          K_PB: begin
            n_ob = data_in;
            case (kr.am)
              RM8_INL: begin dph = 1'b1; ac = A_DIHL; nsel = NS_ADR; end
              RM8_ILY: begin dph = 1'b1; ac = A_DIHLY; nsel = NS_ADR; end
              default: begin t0 = 1'b1; ac = A_DIHL; nsel = NS_ADR; end        // JLI
            endcase
          end
          K_DL: begin
            n_opd[7:0] = data_in;
            if (w16) begin nk = K_DH; ac = a_e1c; nsel = NS_ADR; ndo0 = kstv[15:8]; end
            else begin t0 = 1'b1; nsel = NS_PCK; end
          end
          K_DH: begin n_opd[15:8] = data_in; t0 = 1'b1; nsel = NS_PCK; end
          K_RL: begin
            n_opd[7:0] = data_in;
            if (w16) begin nk = K_RH; ac = a_e1c; nsel = NS_ADR; end
            else begin nk = K_MOD; ndo0 = data_in; end      // emulation: the old value is written back
          end
          K_RH: begin n_opd[15:8] = data_in; nk = K_MOD; end
          K_MOD: begin
            n_opd = w_res;
            if (~abn) n_p = w_p;                             // note 3: P changes after this cycle
            nsel = NS_ADR;
            if (w16) begin nk = K_WH; ac = a_e1c; ndo0 = w_res[15:8]; end
            else begin nk = K_WL; ac = A_ABAA; ndo0 = w_res[7:0]; end
          end
          K_WH: begin nk = K_WL; ac = A_ABAA; nsel = NS_ADR; ndo0 = kopd[7:0]; end
          K_WL: begin t0 = 1'b1; nsel = NS_PCK; end
          K_SW: begin
            case (kr.am)
              RM8_PSH, RM8_PEA, RM8_PEI, RM8_PER: begin
                if (ksb == SB_H) begin
                  psh = 1'b1; prl = SB_L;
                  pbv = (kr.am == RM8_PSH) ? rgv[7:0] : ((kr.am == RM8_PER) ? kaa[7:0] : kol);
                end
                else begin t0 = 1'b1; nsel = NS_PCK; end
              end
              RM8_JSR, RM8_JSX: begin
                if (ksb == SB_H) begin psh = 1'b1; prl = SB_L; pbv = kpc[7:0]; end
                else if (kr.am == RM8_JSR) begin t0 = 1'b1; ac = A_PBHL; nsel = NS_ADR; end
                else begin nk = K_O2; nsel = NS_PCK; end
              end
              RM8_JSL: begin
                if (ksb == SB_B) nk = K_IOH;
                else if (ksb == SB_H) begin psh = 1'b1; prl = SB_L; pbv = kpc[7:0]; end
                else begin t0 = 1'b1; ac = A_OBHL; nsel = NS_ADR; end
              end
              default: begin                                 // BRK, COP, interrupts, reset (reads)
                case (ksb)
                  SB_B:    begin psh = 1'b1; prl = SB_H; pbv = pcv[15:8]; end
                  SB_H:    begin psh = 1'b1; prl = SB_L; pbv = pcv[7:0]; end
                  SB_L:    begin psh = 1'b1; prl = SB_P; pbv = pby; end
                  default: begin
                    nk = K_VL; ac = A_00V; nsel = NS_ADR; ldaa = 1'b1;
                    if (~kabq & (ksk != SQ_RES)) begin n_p[2] = 1'b1; n_p[3] = 1'b0; end   // I = 1, D = 0
                  end
                endcase
              end
            endcase
          end
          K_SR: begin
            case (kr.am)
              RM8_PUL: begin
                if (ksb == SB_L) begin
                  n_opd[7:0] = data_in;
                  if (w16) begin pul = 1'b1; prl = SB_H; end
                  else begin t0 = 1'b1; nsel = NS_PCK; end
                end
                else begin n_opd[15:8] = data_in; t0 = 1'b1; nsel = NS_PCK; end
              end
              RM8_RTI: begin
                case (ksb)
                  SB_P: begin                                // P at once (valid for IRQ after RTI)
                    if (~kabq) begin
                      n_p = ke ? {data_in[7:6], 2'b11, data_in[3:0]} : data_in;
                      if (n_p[4]) begin n_x[15:8] = 8'h00; n_y[15:8] = 8'h00; end
                    end
                    pul = 1'b1; prl = SB_L;
                  end
                  SB_L: begin n_ol = data_in; pul = 1'b1; prl = SB_H; end
                  SB_H: begin
                    n_oh = data_in;
                    if (ke) begin t0 = 1'b1; ac = A_PBDL; nsel = NS_ADR; end   // note 7
                    else begin pul = 1'b1; prl = SB_B; end
                  end
                  default: begin t0 = 1'b1; ac = A_DIHL; nsel = NS_ADR; end
                endcase
              end
              RM8_RTS: begin
                if (ksb == SB_L) begin n_ol = data_in; pul = 1'b1; prl = SB_H; end
                else begin n_oh = data_in; nk = K_IOH; end
              end
              default: begin                                 // RTL
                case (ksb)
                  SB_L:    begin n_ol = data_in; pul = 1'b1; prl = SB_H; end
                  SB_H:    begin n_oh = data_in; pul = 1'b1; prl = SB_B; end
                  default: begin t0 = 1'b1; ac = A_DIHL1; nsel = NS_ADR; end
                endcase
              end
            endcase
          end
          K_VL:   begin n_ol = data_in; nk = K_VH; ac = A_00AA1; nsel = NS_ADR; end
          K_VH:   begin t0 = 1'b1; ac = A_00DL; nsel = NS_ADR; end
          K_MR:   begin n_opd[7:0] = data_in; nk = K_MW; ac = A_OLY; nsel = NS_ADR; ndo0 = data_in; end
          K_MW:   begin nk = K_MIO; ac = (kr.op == RM8_O_MVN) ? A_X1 : A_XM1; ldaa = 1'b1; end   // X +- 1 in aa
          K_MIO:  begin nk = K_MIO2; ac = (kr.op == RM8_O_MVN) ? A_Y1 : A_YM1; ldop = 1'b1; end  // Y +- 1 in opd
          K_MIO2: begin t0 = 1'b1; ac = A_PBIP; nsel = NS_ADR; end   // A reaches FFFF
          K_WT: begin
            if (kr.am == RM8_WAI) begin
              if (kwk == 2'd1) begin t0 = 1'b1; nsel = NS_PCK; end
              else nwk = (kwk == 2'd2) ? 2'd1 : wake;
            end
          end
          default: begin t0 = 1'b1; nsel = NS_PCK; end
        endcase
        if (dph) begin nk = (kr.cl == RM8_C_RMW) ? K_RL : K_DL; nsel = NS_ADR; ldaa = 1'b1; ldab = 1'b1; end
        if (psh) begin nk = K_SW; nsb = prl; nsel = NS_STK; end
        if (pul) begin nk = K_SR; nsb = prl; nsel = NS_STK; end
        if (t0)  nk = K_T0;
      end

      // the address adder
      logic [15:0] a_b, a_o, a_s, s_t, s_new;
      logic [16:0] a_17;
      logic [7:0]  a_k, a_kb;
      always_comb begin
        case (a_bs)
          BS_DL:   a_b = {data_in, kol};
          BS_HL:   a_b = {koh, kol};
          BS_D:    a_b = kd;
          BS_S:    a_b = ks;
          BS_AA:   a_b = kaa;
          BS_PC:   a_b = kpc;
          BS_IP:   a_b = (ka == 16'h0000) ? kpc : kipc;
          BS_V:    a_b = kvec;
          BS_F:    a_b = 16'hFFFF;
          default: a_b = 16'h0000;
        endcase
        case (a_of)
          OF_IX:   a_o = kidx;
          OF_X:    a_o = kx;
          OF_Y:    a_o = ky;
          OF_OL:   a_o = {8'h00, kol};
          OF_DI:   a_o = {8'h00, data_in};
          OF_SX:   a_o = {{8{data_in[7]}}, data_in};
          OF_HL:   a_o = {koh, kol};
          default: a_o = 16'h0000;
        endcase
        case (a_bk)
          BK_PB:   a_k = kpb;
          BK_DB:   a_k = kdb;
          BK_AB:   a_k = kab;
          BK_DI:   a_k = data_in;
          BK_OB:   a_k = kob;
          BK_OL:   a_k = kol;
          default: a_k = 8'h00;
        endcase
      end
      assign a_17 = {1'b0, a_b} + {1'b0, a_o} + {16'd0, a_ci};
      assign a_s  = a_wr ? {a_b[15:8], a_17[7:0]} : a_17[15:0];
      assign a_kb = a_24 ? (a_k + {7'd0, a_17[16]}) : a_k;
      // S after the write (psh) or before the read (pul): 16-bit, or in page 1
      assign s_t   = ks + (pul ? 16'h0001 : 16'hFFFF);
      assign s_new = s16 ? s_t : {8'h01, s_t[7:0]};

      assign n_aa = ldaa ? a_s : kaa;
      assign n_opd_f = ldop ? a_s : n_opd;
      assign n_ab = ldab ? a_kb : kab;
      assign n_s  = (psh | pul) ? s_new : ks;
      assign ndo  = dph ? kstv[7:0] : (psh ? (pbs ? a_s[15:8] : pbv) : ndo0);
      logic [23:0] naf;
      always_comb begin
        case (nsel)
          NS_ADR:  naf = {a_kb, a_s};
          NS_ADW:  naf = {a_k, a_b[15:8], a_17[7:0]};        // index, no carry into the high byte
          NS_PCI:  naf = {(ck == K_T0) ? kbank : kpb, pcinc};
          NS_STK:  naf = {8'h00, pul ? s_new : ks};
          NS_PCK:  naf = {kpb, kpc};
          default: naf = {kbank, addr};
        endcase
      end

      // lines of the next cycle
      always_comb begin
        nvda = 1'b0; nvpa = 1'b0; nvpb = 1'b1; nmlb = 1'b1; nrw = 1'b1;
        case (nk)
          K_T0:              begin nvda = 1'b1; nvpa = 1'b1; end
          K_O1, K_O2, K_O3:  nvpa = 1'b1;
          K_PL, K_PH, K_PB:  if ((kr.am == RM8_JPX) | (kr.am == RM8_JSX)) nvpa = 1'b1; else nvda = 1'b1;
          K_DL, K_DH:        begin nvda = 1'b1; nrw = (kr.cl != RM8_C_WR); end
          K_RL, K_RH:        begin nvda = 1'b1; nmlb = 1'b0; end
          K_MOD:             begin nmlb = 1'b0; nrw = ~ke; end      // emulation: writes the old value
          K_WH, K_WL:        begin nvda = 1'b1; nmlb = 1'b0; nrw = 1'b0; end
          K_SW:              begin nvda = 1'b1; nrw = (ksk == SQ_RES); end   // reset: reads (note 10)
          K_SR, K_MR:        nvda = 1'b1;
          K_VL, K_VH:        begin nvda = 1'b1; nvpb = 1'b0; end
          K_MW:              begin nvda = 1'b1; nrw = 1'b0; end
          default: ;
        endcase
      end

      // next values of the core registers
      assign addr_k = rst ? 16'h0000 : (ss_load ? si8.addr : (adv8 ? naf[15:0] : addr));
      assign rw_k   = rst ? 1'b1 : (ss_load ? si8.rw : (adv8 ? nrw : rw));
      assign sync_k = rst ? 1'b0 : (ss_load ? si8.sync : (adv8 ? (nvda & nvpa) : sync));

      always_ff @(posedge clk) begin
        if (rst) begin
          kbank <= 8'h00; kvda <= 1'b0; kvpa <= 1'b0; kvpb <= 1'b1; kmlb <= 1'b1; kdo <= 8'h00;
          ka <= 16'h0000; kx <= 16'h0000; ky <= 16'h0000; ks <= 16'h0100; kd <= 16'h0000;
          kpc <= 16'h0000; kipc <= 16'h0000; kis <= 16'h0100; kaa <= 16'h0000; kopd <= 16'h0000;
          kdb <= 8'h00; kpb <= 8'h00; kp <= 8'h34; ke <= 1'b1;         // M = X = 1, I = 1, D = 0
          kir <= 8'h00; kr <= kr_d; kol <= 8'h00; koh <= 8'h00; kob <= 8'h00; kab <= 8'h00;
          ck <= K_RST; ksb <= SB_B; kwk <= 2'd0; ksk <= SQ_RES; kpend <= SQ_NO;
          knmis <= 1'b1; knmip <= 1'b0; kabq <= 1'b0;
          kres <= 16'h0000; kfc <= 1'b0; kfv <= 1'b0; kfnb <= 1'b0; kc8 <= 1'b0; kbx <= 1'b0;
        end
        else if (ss_load) begin
          kbank <= si8.bank; kvda <= si8.vda; kvpa <= si8.vpa; kvpb <= si8.vpb; kmlb <= si8.mlb;
          kdo <= si8.dout; ka <= si8.a; kx <= si8.x; ky <= si8.y; ks <= si8.s; kd <= si8.d;
          kpc <= si8.pc; kipc <= si8.ipc; kis <= si8.is_; kaa <= si8.aa; kopd <= si8.opd;
          kdb <= si8.db; kpb <= si8.pb; kp <= si8.p; ke <= si8.e; kir <= si8.ir; kr <= kr_d;
          kol <= si8.ol; koh <= si8.oh; kob <= si8.ob; kab <= si8.ab; ck <= si8.ck; ksb <= si8.sb;
          kwk <= si8.wk; ksk <= si8.sk; kpend <= si8.pend; knmis <= si8.nmi_s; knmip <= si8.nmi_p;
          kabq <= si8.abq;
          kres <= si8.res; kfc <= si8.fc; kfv <= si8.fv; kfnb <= si8.fnb; kc8 <= si8.c8; kbx <= si8.bx;
        end
        else if (adv8) begin
          kbank <= naf[23:16]; kvda <= nvda; kvpa <= nvpa; kvpb <= nvpb; kmlb <= nmlb; kdo <= ndo;
          ck <= nk; ksb <= nsb; kwk <= nwk;
          kpend <= (ck == K_RST) ? SQ_RES : (t0 ? kpoll : SQ_NO);
          kres <= u_res; kfc <= u_c; kfv <= u_v; kfnb <= u_n;
          kbx  <= bx_n;
          kc8  <= ({1'b0, data_in} + {1'b0, kidx[7:0]}) > 9'h0FF;
          kpc <= n_pc; kaa <= n_aa; kopd <= n_opd_f; kol <= n_ol; koh <= n_oh; kob <= n_ob; kab <= n_ab;
          knmis <= nmi_n;
          if (nmi_e) knmip <= 1'b1;
          kabq <= ((ck == K_IOH) & (ksk == SQ_ABT)) ? ~abort_n : abn;    // latch: cleared at cycle 2
          if (ck == K_T0) begin
            // execution of the previous instruction, if not aborted
            if (kpend != SQ_ABT) begin
              ka <= x_a; kx <= x_x; ky <= x_y; ks <= x_s; kd <= x_d; kdb <= x_db; kp <= x_p; ke <= x_e;
            end
            if (kpend == SQ_NO) begin
              kir <= data_in; kr <= kr_d; ksk <= SQ_NO;
              kipc <= addr; kis <= x_s; kpb <= kbank;
            end
            else begin
              kir <= 8'h00; kr <= kr_d; ksk <= kpend;
              if (kpend == SQ_ABT) ks <= kis;                 // ABORT: S of the aborted instruction
              else begin kipc <= addr; kis <= x_s; kpb <= kbank; end
              if (kpend == SQ_NMI) knmip <= nmi_e;
            end
          end
          else begin
            ks <= n_s; kpb <= n_pb; kp <= n_p; kx <= n_x; ky <= n_y;
          end
        end
      end

      assign bank_k = kbank;
      assign vda_k  = kvda;
      assign vpa_k  = kvpa;
      assign vpb_k  = kvpb;
      assign mlb_k  = kmlb;
      assign emu_k  = ke;
      assign mx_k   = {kp[5], kp[4]};
      assign dout_k = kdo;
      assign ind_k  = ((kir == 8'hB1) | (kir == 8'h91)) & ((ck == K_DL) | (ck == K_DH));
    end

    // ---------------------------------------------------------------------------
    // 65CE02 (docs/05-65ce02-4510.md, docs/06-integration.md §7), CE02 = 1. Own datapath; with
    // CE02 = 0 the block is absent. Bus of docs/05-65ce02-4510.md §5: no extra cycles, 1-cycle
    // instructions. As on the 65816, the instruction executes at the following T0: the ALU works in
    // the last cycle (bus data, or opd for BIT) and the result is registered; 1-cycle instructions
    // are computed at the following T0, from the registers. RMW and word instructions write the
    // flags in the modify cycle, RTI writes P as soon as it is read.
    // ---------------------------------------------------------------------------
    if (CE02) begin : g_ce02
      localparam logic [4:0] E_T0 = 5'd0,  E_O1 = 5'd1,  E_O2 = 5'd2,  E_O3 = 5'd3,  E_RD = 5'd4,
                             E_WR = 5'd5,  E_RM = 5'd6,  E_WM = 5'd7,  E_DM = 5'd8,  E_PL = 5'd9,
                             E_PH = 5'd10, E_SW = 5'd11, E_SR = 5'd12, E_RL = 5'd13, E_RH = 5'd14,
                             E_WL = 5'd15, E_WH = 5'd16, E_VL = 5'd17, E_VH = 5'd18, E_RST = 5'd19;
      localparam logic [1:0] EQ_NO = 2'd0, EQ_IRQ = 2'd1, EQ_NMI = 2'd2, EQ_RES = 2'd3;   // sequence
      localparam logic [1:0] EB_X = 2'd0, EB_H = 2'd1, EB_L = 2'd2, EB_P = 2'd3;           // stack bytes

      // --- state
      logic [7:0]  ea, ex, ey, ez, eb, eir, eol, eoh, edo, eres;
      logic [15:0] es, epc, eaa, eopd;
      logic [6:0]  ep;                     // N V E D I Z C
      logic [4:0]  eck;
      logic [1:0]  esb, ecn, esk, epend;
      logic        enmi_l, enmi_p, eirq_s, eso_l, efn, efv, efc;
      rmce_row_t   er, er_d;

      rm6502_ssce_t esi, eso;
      assign esi = rm6502_ssce_t'(ss_din[$bits(rm6502_ssce_t)-1:0]);
      always_comb begin
        eso.addr  = ela;    eso.rw    = rw;     eso.sync  = sync;   eso.dout = edo;
        eso.a     = ea;     eso.x     = ex;     eso.y     = ey;     eso.z    = ez;    eso.b = eb;
        eso.s     = es;     eso.p     = ep;     eso.pc    = epc;    eso.ir   = eir;
        eso.ol    = eol;    eso.oh    = eoh;    eso.aa    = eaa;    eso.opd  = eopd;
        eso.ck    = eck;    eso.sb    = esb;    eso.cn    = ecn;    eso.sk   = esk;   eso.pend = epend;
        eso.nmi_l = enmi_l; eso.nmi_p = enmi_p; eso.irq_s = eirq_s; eso.so_l = eso_l;
        eso.res   = eres;   eso.fn    = efn;    eso.fv    = efv;    eso.fc   = efc;
      end
      assign ss_k[$bits(rm6502_ssce_t)-1:0] = eso;           // with MAP = 1 the mapper is above (g_map)
      assign ss_dout[SSW-1:$bits(rm6502_ss_t)] = ss_k[SSW-1:$bits(rm6502_ss_t)];

      // row of the incoming opcode; BRK (00) for the sequences; from the chain IR on load.
      // With MAP = 1, 5C is MAP (1 byte, 4 cycles), otherwise AUG
      logic [7:0] edi;
      rmce_row_t  er_t;
      assign edi = rst ? 8'hEA : (ld ? esi.ir : (((eck == E_T0) & (epend != EQ_NO)) ? 8'h00 : data_in));
      rm6502_dce02 u_dce (.opc(edi), .row(er_t));
      assign er_d = (MAP & (edi == 8'h5C)) ? rmce_row_t'({RMC_MAP, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0}) : er_t;
      // logical address (MAP = 0: it is addr) and interrupt inhibit after MAP (MAP = 0: never)
      logic [15:0] ela;
      logic        einh;

      // --- helpers
      logic eN, eV, eE, eD, eI, eZ, eC;
      assign {eN, eV, eE, eD, eI, eZ, eC} = ep;
      // P on the stack: B = 1 for PHP and BRK, 0 for IRQ and NMI (docs/05-65ce02-4510.md §6)
      logic [7:0] pbyte;
      assign pbyte = {eN, eV, eE, (esk == EQ_NO), eD, eI, eZ, eC};
      // row register (source) and address index
      logic [7:0] rgv;
      /* verilator lint_off UNUSEDSIGNAL */
      logic [7:0] eix;                     // with MAP = 1 the adder uses eix_q (g_grec)
      /* verilator lint_on UNUSEDSIGNAL */
      /* verilator lint_off UNDRIVEN */
      /* verilator lint_off UNUSEDSIGNAL */
      logic [7:0] eix_q;                   // absent with MAP = 0
      /* verilator lint_on UNUSEDSIGNAL */
      /* verilator lint_on UNDRIVEN */
      always_comb begin
        case (er.rg)
          RMC_R_A:  rgv = ea;
          RMC_R_X:  rgv = ex;
          RMC_R_Y:  rgv = ey;
          RMC_R_Z:  rgv = ez;
          RMC_R_B:  rgv = eb;
          RMC_R_SL: rgv = es[7:0];
          RMC_R_SH: rgv = es[15:8];
          default:  rgv = pbyte;
        endcase
        case (er.ix)
          RMC_I_X: eix = ex;
          RMC_I_Y: eix = ey;
          RMC_I_Z: eix = ez;
          default: eix = 8'h00;
        endcase
      end
      // branches: BRU always (bit 4 = 0), otherwise the flag of ir[7:6] equal to ir[5]; BBR/BBS:
      // data bit
      logic btk, bbt;
      always_comb begin
        case (eir[7:6])
          2'd0:    btk = (eN == eir[5]);
          2'd1:    btk = (eV == eir[5]);
          2'd2:    btk = (eC == eir[5]);
          default: btk = (eZ == eir[5]);
        endcase
        if (~eir[4]) btk = 1'b1;
      end
      assign bbt = (eopd[{1'b0, eir[6:4]}] == eir[7]);

      // --- data ALU (last cycle of reads, immediates, pulls; BIT in the read cycle): add and decimal
      //     as on the 65C02 (docs/02-cmos.md §2, same equations as the core). Registered: the result
      //     (BIT: A AND M), C, V and the N of BIT; N and Z are made at T0 from the registered result
      logic [7:0] cu_a, cu_m, cu_b, cu_lg, cu_sum, cu_res, cu_v;
      /* verilator lint_off UNUSEDSIGNAL */
      logic [5:0] cu_lo6, cu_hi6;
      /* verilator lint_on UNUSEDSIGNAL */
      logic [3:0] cu_vh;
      logic       cu_ci, cu_lc, cu_hc, cu_hco, cu_lge, cu_hge, cu_dd, cu_ad, cu_sb, cu_cadd;
      logic       cu_l6, cu_h6, cu_la, cu_ha, cu_vf;
      assign cu_m  = data_in;
      assign cu_ad = (er.op == RMC_O_ADC);
      assign cu_sb = (er.op == RMC_O_SBC);
      // first addend: the register; second: the data, complemented for SBC and CMP
      assign cu_a  = rgv;
      assign cu_b  = (cu_sb | (er.op == RMC_O_CMP)) ? ~cu_m : cu_m;
      assign cu_ci = (er.op == RMC_O_CMP) | ((cu_ad | cu_sb) & eC);
      assign cu_dd = (cu_ad | cu_sb) & eD & DECIMAL;
      always_comb begin
        cu_lo6 = {1'b0, cu_a[3:0], 1'b1} + {1'b0, cu_b[3:0], cu_ci};
        cu_lc  = cu_lo6[5];
        cu_lge = cu_lc | (cu_lo6[4] & (cu_lo6[3] | cu_lo6[2]));
        cu_hc  = (cu_dd & cu_ad) ? cu_lge : cu_lc;
        cu_hi6 = {1'b0, cu_a[7:4], 1'b1} + {1'b0, cu_b[7:4], cu_hc};
        cu_hco = cu_hi6[5];
        cu_hge = cu_hco | (cu_hi6[4] & (cu_hi6[3] | cu_hi6[2]));
        cu_sum = {cu_hi6[4:1], cu_lo6[4:1]};
      end
      assign cu_cadd = (cu_dd & cu_ad) ? cu_hge : cu_hco;
      assign cu_l6   = cu_dd & cu_ad & cu_lge;
      assign cu_h6   = cu_dd & cu_ad & cu_hge;
      assign cu_la   = cu_dd & cu_sb & ~cu_lc;
      assign cu_ha   = cu_dd & cu_sb & ~cu_hco;
      // decimal SBC: the low-digit minus 6 applies to the whole byte; N and Z from the result
      assign cu_vh   = cu_sum[7:4] - {3'b000, cu_la & ~(cu_sum[3] | (cu_sum[2] & cu_sum[1]))};
      assign cu_v    = {adj(cu_vh, cu_h6, cu_ha), adj(cu_sum[3:0], cu_l6, cu_la)};
      always_comb begin
        case (er.op)
          RMC_O_ORA: cu_lg = ea | cu_m;
          RMC_O_EOR: cu_lg = ea ^ cu_m;
          default:   cu_lg = ea & cu_m;                      // AND, BIT
        endcase
        case (er.op)
          RMC_O_LD, RMC_O_PLP:                         cu_res = cu_m;
          RMC_O_ORA, RMC_O_AND, RMC_O_EOR, RMC_O_BIT:  cu_res = cu_lg;
          default:                                     cu_res = cu_v;    // ADC SBC CMP
        endcase
        cu_vf = (er.op == RMC_O_BIT) ? cu_m[6] : (~(cu_a[7] ^ cu_b[7]) & (cu_a[7] ^ cu_sum[7]));
      end

      // --- register ALU: 1- and 2-cycle implied, at the following T0, live (transfers, INC, DEC,
      //     shifts of A, NEG)
      logic [7:0] im_res;
      logic       im_c;
      always_comb begin
        case (er.op)
          RMC_O_INC: im_res = rgv + 8'd1;
          RMC_O_DEC: im_res = rgv - 8'd1;
          RMC_O_ASL: im_res = {rgv[6:0], 1'b0};
          RMC_O_LSR: im_res = {1'b0, rgv[7:1]};
          RMC_O_ROL: im_res = {rgv[6:0], eC};
          RMC_O_ROR: im_res = {eC, rgv[7:1]};
          RMC_O_ASR: im_res = {rgv[7], rgv[7:1]};
          RMC_O_NEG: im_res = 8'h00 - rgv;
          default:   im_res = rgv;                           // TR
        endcase
        case (er.op)
          RMC_O_ASL, RMC_O_ROL: im_c = rgv[7];
          default:              im_c = rgv[0];               // LSR ROR ASR
        endcase
      end

      // --- memory RMW: the modify in the read cycle, on the bus data; the flags at once
      logic [7:0] mw_res, mw_bit;
      logic [6:0] mw_p;
      assign mw_bit = 8'h01 << eir[6:4];
      always_comb begin
        case (er.op)
          RMC_O_INC: mw_res = data_in + 8'd1;
          RMC_O_DEC: mw_res = data_in - 8'd1;
          RMC_O_ASL: mw_res = {data_in[6:0], 1'b0};
          RMC_O_LSR: mw_res = {1'b0, data_in[7:1]};
          RMC_O_ROL: mw_res = {data_in[6:0], eC};
          RMC_O_ROR: mw_res = {eC, data_in[7:1]};
          RMC_O_ASR: mw_res = {data_in[7], data_in[7:1]};
          RMC_O_TSB: mw_res = data_in | ea;
          RMC_O_TRB: mw_res = data_in & ~ea;
          RMC_O_RMB: mw_res = data_in & ~mw_bit;
          default:   mw_res = data_in | mw_bit;              // SMB
        endcase
        mw_p = ep;
        case (er.op)
          RMC_O_TSB, RMC_O_TRB: mw_p[1] = ((data_in & ea) == 8'h00);
          RMC_O_RMB, RMC_O_SMB: ;
          default: begin
            mw_p[6] = mw_res[7];
            mw_p[1] = (mw_res == 8'h00);
            case (er.op)
              RMC_O_ASL, RMC_O_ROL:            mw_p[0] = data_in[7];
              RMC_O_LSR, RMC_O_ROR, RMC_O_ASR: mw_p[0] = data_in[0];
              default: ;
            endcase
          end
        endcase
      end

      // --- words (INW, DEW, ASW, ROW): at the read of the high byte; N = bit 15, Z = zero word
      logic [15:0] wd_v, wd_res;
      logic [6:0]  wd_p;
      assign wd_v = {data_in, eopd[7:0]};
      always_comb begin
        case (er.op)
          RMC_O_INW: wd_res = wd_v + 16'd1;
          RMC_O_DEW: wd_res = wd_v - 16'd1;
          RMC_O_ASW: wd_res = {wd_v[14:0], 1'b0};
          default:   wd_res = {wd_v[14:0], eC};              // ROW
        endcase
        wd_p    = ep;
        wd_p[6] = wd_res[15];
        wd_p[1] = (wd_res == 16'h0000);
        if ((er.op == RMC_O_ASW) | (er.op == RMC_O_ROW)) wd_p[0] = wd_v[15];
      end

      // --- execution at T0 (row er of the instruction just finished): 1-cycle live, otherwise
      //     registered
      logic [7:0]  cx_r, cx_a, cx_x, cx_y, cx_z, cx_b;
      logic [6:0]  cx_p;
      logic        cx_n, cx_v, cx_zf, cx_c, cx_1, cx_vc;
      assign cx_1  = (er.cl == RMC_IMP1) | (er.cl == RMC_IMP2);
      assign cx_r  = cx_1 ? im_res : eres;
      assign cx_n  = (er.op == RMC_O_BIT) ? efn : cx_r[7];
      assign cx_v  = efv;
      assign cx_zf = (cx_r == 8'h00);
      assign cx_c  = cx_1 ? im_c : efc;
      always_comb begin
        cx_a = ea; cx_x = ex; cx_y = ey; cx_z = ez; cx_b = eb; cx_p = ep; cx_vc = 1'b0;
        if ((er.cl != RMC_BPM) & (er.cl != RMC_ABM)) begin
          case (er.op)
            RMC_O_LD, RMC_O_ORA, RMC_O_AND, RMC_O_EOR, RMC_O_ADC, RMC_O_SBC, RMC_O_INC, RMC_O_DEC,
            RMC_O_ASL, RMC_O_LSR, RMC_O_ROL, RMC_O_ROR, RMC_O_ASR, RMC_O_NEG, RMC_O_TR: begin
              case (er.rd)
                RMC_R_A:  cx_a  = cx_r;
                RMC_R_X:  cx_x  = cx_r;
                RMC_R_Y:  cx_y  = cx_r;
                RMC_R_Z:  cx_z  = cx_r;
                RMC_R_B:  cx_b  = cx_r;
                default: ;                                // SPL, SPH: the stack unit
              endcase
              if (~er.rd[2]) begin cx_p[6] = cx_n; cx_p[1] = cx_zf; end   // to A X Y Z: N and Z
              case (er.op)
                RMC_O_ADC, RMC_O_SBC: begin cx_p[5] = cx_v; cx_p[0] = cx_c; cx_vc = 1'b1; end
                RMC_O_ASL, RMC_O_LSR, RMC_O_ROL, RMC_O_ROR, RMC_O_ASR: cx_p[0] = cx_c;
                default: ;
              endcase
            end
            RMC_O_CMP: begin cx_p[6] = cx_n; cx_p[1] = cx_zf; cx_p[0] = cx_c; end
            RMC_O_BIT: begin cx_p[6] = cx_n; cx_p[5] = cx_v; cx_p[1] = cx_zf; cx_vc = 1'b1; end
            RMC_O_FLG: begin cx_p[er.rg] = er.rd[0]; cx_vc = (er.rg == 3'd5); end
            RMC_O_PLP: begin cx_p = {cx_r[7:6], eE, cx_r[3:0]}; cx_vc = 1'b1; end   // E and B held
            default: ;
          endcase
        end
      end

      // --- S: push (write at S, then S - 1), pull (S + 1, then read), RTN (S + n at T0), TXS/TYS at
      //     T0; with E = 1 only SPL changes. RTS already pulls at T0: from S after the T0 execution,
      //     plus 1. At T0 S and S + 1 are ready from the registers (TXS, TYS, RTN, E of CLE/SEE
      //     decided by the row); the RTS pull, which comes from the opcode on the bus, selects last
      logic        psh, pul, sp_t0, sp_rtn, sp_txs, sp_tys, sp_ec;
      logic [15:0] sp_x, sp_d, sp_n0, sp_n1, sp_c0, sp_c1, sp_r, sp_rw, sp_new;
      assign sp_t0  = (eck == E_T0);
      assign sp_rtn = (er.cl == RMC_RTN);
      assign sp_txs = (er.op == RMC_O_TR) & (er.rd == RMC_R_SL);
      assign sp_tys = (er.op == RMC_O_TR) & (er.rd == RMC_R_SH);
      assign sp_ec  = ((er.op == RMC_O_FLG) & (er.rg == 3'd4)) ? er.rd[0] : eE;   // E after CLE/SEE
      assign sp_x   = sp_txs ? {es[15:8], ex} : (sp_tys ? {ey, es[7:0]} : es);
      assign sp_d   = sp_rtn ? {8'h00, eopd[7:0]} : 16'h0000;
      assign sp_n0  = sp_x + sp_d;
      if (MAP) begin : g_sp1                  // 4510: S + d + 1 in one carry chain, not from S + d
        /* verilator lint_off UNUSEDSIGNAL */
        logic [16:0] sp_w1;                   // bit 0: the carry
        /* verilator lint_on UNUSEDSIGNAL */
        assign sp_w1 = {sp_x, 1'b1} + {sp_d, 1'b1};
        assign sp_n1 = sp_w1[16:1];
      end
      else begin : g_sp0
        assign sp_n1 = sp_x + sp_d + 16'd1;
      end
      assign sp_c0  = sp_ec ? {sp_x[15:8], sp_n0[7:0]} : sp_n0;
      assign sp_c1  = sp_ec ? {sp_x[15:8], sp_n1[7:0]} : sp_n1;
      assign sp_r   = es + (pul ? 16'h0001 : 16'hFFFF);
      assign sp_rw  = eE ? {es[15:8], sp_r[7:0]} : sp_r;
      assign sp_new = sp_t0 ? (pul ? sp_c1 : sp_c0) : sp_rw;

      // --- next-cycle address: a single adder, base + offset + carry, with wrap within the page
      //     (low byte only); recipe {base, offset, carry, wrap}
      localparam logic [2:0] GB_DL = 3'd1, GB_BD = 3'd2, GB_HL = 3'd3, GB_S = 3'd4,
                             GB_AA = 3'd5, GB_PC = 3'd6, GB_V = 3'd7;
      localparam logic [2:0] GO_0 = 3'd0, GO_IX = 3'd1, GO_DI = 3'd2, GO_SX = 3'd3, GO_DL = 3'd4;
      localparam logic [7:0] G_BD   = {GB_BD, GO_0,  2'b00},   // B:data
                             G_BDX  = {GB_BD, GO_IX, 2'b01},   // B:(data + index), within the page
                             G_DL   = {GB_DL, GO_0,  2'b00},   // data,ol
                             G_DLX  = {GB_DL, GO_IX, 2'b00},   // data,ol + index
                             G_HL1  = {GB_HL, GO_0,  2'b10},   // oh,ol + 1 (RTS, RTN)
                             G_HLX  = {GB_HL, GO_IX, 2'b00},   // oh,ol + Y ((d,SP),Y)
                             G_AA   = {GB_AA, GO_0,  2'b00},
                             G_AA1  = {GB_AA, GO_0,  2'b10},   // aa + 1
                             G_AA1P = {GB_AA, GO_0,  2'b11},   // aa + 1 within the page
                             G_BTN  = {GB_PC, GO_SX, 2'b10},   // PC + 1 + offset (REL, BBR/BBS)
                             G_PCDL = {GB_PC, GO_DL, 2'b00},   // PC + word (WREL, BSR)
                             G_V    = {GB_V,  GO_0,  2'b00};   // vector
      localparam logic [2:0] NS_HOLD = 3'd0, NS_ADR = 3'd1, NS_PCI = 3'd2, NS_PCK = 3'd3, NS_STK = 3'd4;
      /* verilator lint_off UNUSEDSIGNAL */
      logic [7:0]  gac;                    // from the next-cycle case; unused with MAP = 1 (g_grec)
      /* verilator lint_on UNUSEDSIGNAL */
      logic [2:0]  ga_b, ga_o, nsel;
      logic        ga_c, ga_w;
      logic [15:0] ga_bv, ga_ov, ga_t, ga_s, kvec, pcinc;
      if (!MAP) begin : g_gcmb
        assign {ga_b, ga_o, ga_c, ga_w} = gac;
      end
      assign kvec = (esk == EQ_RES) ? 16'hFFFC : (((esk != EQ_NO) & enmi_p) ? 16'hFFFA : 16'hFFFE);
      if (MAP) begin : g_gom                 // 4510 timing: registered index (eix_q, g_grec)
        always_comb begin
          case (ga_b)
            GB_DL:   ga_bv = {data_in, eol};
            GB_BD:   ga_bv = {eb, data_in};
            GB_HL:   ga_bv = {eoh, eol};
            GB_S:    ga_bv = es;
            GB_AA:   ga_bv = eaa;
            GB_PC:   ga_bv = epc;
            GB_V:    ga_bv = kvec;
            default: ga_bv = 16'h0000;
          endcase
          case (ga_o)
            GO_IX:   ga_ov = {8'h00, eix_q};
            GO_DI:   ga_ov = {8'h00, data_in};
            GO_SX:   ga_ov = {{8{data_in[7]}}, data_in};
            GO_DL:   ga_ov = {data_in, eol};
            default: ga_ov = 16'h0000;
          endcase
        end
      end
      else begin : g_goo
        always_comb begin
          case (ga_b)
            GB_DL:   ga_bv = {data_in, eol};
            GB_BD:   ga_bv = {eb, data_in};
            GB_HL:   ga_bv = {eoh, eol};
            GB_S:    ga_bv = es;
            GB_AA:   ga_bv = eaa;
            GB_PC:   ga_bv = epc;
            GB_V:    ga_bv = kvec;
            default: ga_bv = 16'h0000;
          endcase
          case (ga_o)
            GO_IX:   ga_ov = {8'h00, eix};
            GO_DI:   ga_ov = {8'h00, data_in};
            GO_SX:   ga_ov = {{8{data_in[7]}}, data_in};
            GO_DL:   ga_ov = {data_in, eol};
            default: ga_ov = 16'h0000;
          endcase
        end
      end
      assign ga_t  = ga_bv + ga_ov + {15'd0, ga_c};
      assign ga_s  = ga_w ? {ga_bv[15:8], ga_t[7:0]} : ga_t;
      // PC + 1: at T0 from the opcode address, otherwise from PC (first byte not yet read)
      assign pcinc = ((eck == E_T0) ? ela : epc) + 16'd1;

      // at T0, from the incoming opcode: 1 cycle, dead cycle (2-cycle implied, PHx, PLx, RTI), RTS
      logic t1c, tdm, tpu;
      assign t1c = (data_in == 8'h0A) | (data_in == 8'h0B) | (data_in == 8'h18) | (data_in == 8'h1A) | (data_in == 8'h1B) |
                   (data_in == 8'h2A) | (data_in == 8'h2B) | (data_in == 8'h38) | (data_in == 8'h3A) | (data_in == 8'h3B) |
                   (data_in == 8'h4A) | (data_in == 8'h4B) | (data_in == 8'h5B) | (data_in == 8'h6A) |
                   (data_in == 8'h6B) | (data_in == 8'h7B) | (data_in == 8'h88) | (data_in == 8'h8A) | (data_in == 8'h98) |
                   (data_in == 8'h9A) | (data_in == 8'hA8) | (data_in == 8'hAA) | (data_in == 8'hB8) | (data_in == 8'hBA) |
                   (data_in == 8'hC8) | (data_in == 8'hCA) | (data_in == 8'hD8) | (data_in == 8'hE8) | (data_in == 8'hEA) |
                   (data_in == 8'hF8);
      assign tdm = (data_in == 8'h02) | (data_in == 8'h03) | (data_in == 8'h42) | (data_in == 8'h43) | (data_in == 8'h78) |
                   (data_in == 8'h58) | (MAP & (data_in == 8'h5C)) |
                   (data_in == 8'h48) | (data_in == 8'hDA) | (data_in == 8'h5A) | (data_in == 8'hDB) | (data_in == 8'h08) |
                   (data_in == 8'h68) | (data_in == 8'hFA) | (data_in == 8'h7A) | (data_in == 8'hFB) | (data_in == 8'h28) |
                   (data_in == 8'h40);
      assign tpu = (data_in == 8'h60);

      // --- next cycle
      logic [4:0]  nk;
      logic [1:0]  nsb, ncn;
      logic [7:0]  ndo, n_ol, n_oh, pbv;
      logic [15:0] n_pc, n_opd;
      logic [6:0]  n_p;
      logic        t0, ldaa, n_vc;
      always_comb begin
        nk = eck; nsb = esb; ncn = ecn; ndo = edo; n_ol = eol; n_oh = eoh; n_pc = epc; n_opd = eopd;
        n_p = ep; n_vc = 1'b0; t0 = 1'b0; psh = 1'b0; pul = 1'b0; pbv = 8'h00; ldaa = 1'b0;
        gac = 'x; nsel = NS_HOLD;                  // recipe is don't-care when the adder is unused
        case (eck)
          E_RST: begin                             // 4 cycles without effect, then FFFC, FFFD
            ncn = ecn + 2'd1;
            if (ecn == 2'd3) begin nk = E_VL; gac = G_V; nsel = NS_ADR; ldaa = 1'b1; end
          end
          E_T0: begin
            if (epend != EQ_NO) begin nk = E_DM; n_pc = ela; end     // sequence: dead at discarded opcode
            else begin
              n_pc = pcinc; nsel = NS_PCI;
              if (t1c)      t0 = 1'b1;                               // 1 cycle: the next fetch
              else if (tpu) begin pul = 1'b1; nsb = EB_L; end        // RTS: pulls PCL at once
              else if (tdm) begin nk = E_DM; ncn = 2'd0; end         // dead cycle at PC
              else          nk = E_O1;
            end
          end
          E_O1: begin
            n_pc = pcinc;
            n_ol = data_in;
            case (er.cl)
              RMC_IMM: begin t0 = 1'b1; nsel = NS_PCI; end
              RMC_BP: begin
                gac = G_BDX; nsel = NS_ADR; nk = er.wr ? E_WR : E_RD;
                if (er.wr) ndo = rgv;
              end
              RMC_BPM:          begin gac = G_BDX; nsel = NS_ADR; nk = E_RM; end
              RMC_BPB, RMC_BB:  begin gac = G_BDX; nsel = NS_ADR; nk = E_RD; end
              RMC_IX:           begin gac = G_BDX; nsel = NS_ADR; ldaa = 1'b1; nk = E_PL; end
              RMC_IY:           begin gac = G_BD; nsel = NS_ADR; ldaa = 1'b1; nk = E_PL; end
              RMC_WBP:          begin gac = G_BD; nsel = NS_ADR; ldaa = 1'b1; nk = E_RL; end
              RMC_SY:           begin gac = {GB_S, GO_DI, 1'b0, eE}; nsel = NS_ADR; ldaa = 1'b1; nk = E_PL; end
              RMC_REL: begin
                t0 = 1'b1;
                if (btk) begin gac = G_BTN; nsel = NS_ADR; end else nsel = NS_PCI;
              end
              RMC_JSR, RMC_BSR, RMC_BRK: begin psh = 1'b1; nsb = EB_H; pbv = pcinc[15:8]; end
              RMC_RTN:          begin n_opd[7:0] = data_in; pul = 1'b1; nsb = EB_L; end
              default:          begin nk = E_O2; nsel = NS_PCI; end   // ABS, WREL jumps, JMP, PHW, AUG
            endcase
          end
          E_O2: begin
            n_oh = data_in;
            if (er.cl != RMC_JSI) n_pc = pcinc;    // JSR (ABS): saved PC = address of b2
            case (er.cl)
              RMC_AB: begin
                gac = G_DLX; nsel = NS_ADR; nk = er.wr ? E_WR : E_RD;
                if (er.wr) ndo = rgv;
              end
              RMC_ABM:  begin gac = G_DLX; nsel = NS_ADR; nk = E_RM; end
              RMC_ABB:  begin gac = G_DLX; nsel = NS_ADR; nk = E_RD; end
              RMC_WREL: begin t0 = 1'b1; if (btk) begin gac = G_PCDL; nsel = NS_ADR; end else nsel = NS_PCI; end
              RMC_BB:   begin t0 = 1'b1; if (bbt) begin gac = G_BTN; nsel = NS_ADR; end else nsel = NS_PCI; end
              RMC_JMP, RMC_JSR: begin t0 = 1'b1; gac = G_DL; nsel = NS_ADR; end
              RMC_BSR:  begin t0 = 1'b1; gac = G_PCDL; nsel = NS_ADR; end
              RMC_JMI:  begin gac = G_DLX; nsel = NS_ADR; ldaa = 1'b1; nk = E_PL; end
              RMC_JSI:  begin gac = G_DLX; ldaa = 1'b1; psh = 1'b1; nsb = EB_H; pbv = epc[15:8]; end
              RMC_WAB, RMC_PWA: begin gac = G_DL; nsel = NS_ADR; ldaa = 1'b1; nk = E_RL; end
              RMC_PWI:  begin psh = 1'b1; nsb = EB_H; pbv = data_in; end
              default:  begin nk = E_O3; nsel = NS_PCI; end          // AUG
            endcase
          end
          E_O3: begin n_pc = pcinc; t0 = 1'b1; nsel = NS_PCI; end
          E_RD: begin
            case (er.cl)
              RMC_BPB, RMC_ABB: begin n_opd[7:0] = data_in; nk = E_DM; nsel = NS_PCK; end
              RMC_BB:           begin n_opd[7:0] = data_in; nk = E_O2; nsel = NS_PCK; end
              default:          begin t0 = 1'b1; nsel = NS_PCK; end   // the ALU takes the data
            endcase
          end
          E_RM: begin nk = E_WM; ndo = mw_res; n_p = mw_p; end
          E_DM: begin
            case (er.cl)
              RMC_SY: begin
                gac = G_HLX; nsel = NS_ADR; nk = er.wr ? E_WR : E_RD;
                if (er.wr) ndo = rgv;
              end
              RMC_PSH: begin psh = 1'b1; nsb = EB_X; pbv = rgv; end
              RMC_PUL: begin pul = 1'b1; nsb = EB_X; end
              RMC_RTI: begin pul = 1'b1; nsb = EB_P; end
              RMC_RTS: begin t0 = 1'b1; gac = G_HL1; nsel = NS_ADR; end
              RMC_RTN: begin
                ncn = ecn + 2'd1;
                if (ecn == 2'd2) begin t0 = 1'b1; gac = G_HL1; nsel = NS_ADR; end
              end
              RMC_BRK: begin psh = 1'b1; nsb = EB_H; pbv = epc[15:8]; end   // interrupt
              RMC_MAP: begin                                                 // MAP: op - - -
                ncn = ecn + 2'd1;
                if (ecn == 2'd2) begin t0 = 1'b1; nsel = NS_PCK; end
              end
              default: begin t0 = 1'b1; nsel = NS_PCK; end                  // IMP2, BIT
            endcase
          end
          E_PL: begin
            n_ol = data_in; nk = E_PH; nsel = NS_ADR;
            case (er.cl)
              RMC_IX, RMC_IY: gac = G_AA1P;
              RMC_SY:         gac = {GB_AA, GO_0, 1'b1, eE};
              default:        gac = G_AA1;                                 // JMP (ABS), JSR (ABS)
            endcase
          end
          E_PH: begin
            n_oh = data_in;
            case (er.cl)
              RMC_IX: begin
                gac = G_DL; nsel = NS_ADR; nk = er.wr ? E_WR : E_RD;
                if (er.wr) ndo = rgv;
              end
              RMC_IY: begin
                gac = G_DLX; nsel = NS_ADR; nk = er.wr ? E_WR : E_RD;
                if (er.wr) ndo = rgv;
              end
              RMC_SY:  begin nk = E_DM; nsel = NS_PCK; end
              default: begin t0 = 1'b1; gac = G_DL; nsel = NS_ADR; end
            endcase
          end
          E_SW: begin
            case (er.cl)
              RMC_JSR, RMC_BSR: begin
                if (esb == EB_H) begin psh = 1'b1; nsb = EB_L; pbv = epc[7:0]; end
                else begin nk = E_O2; nsel = NS_PCK; end
              end
              RMC_JSI: begin
                if (esb == EB_H) begin psh = 1'b1; nsb = EB_L; pbv = epc[7:0]; end
                else begin nk = E_PL; gac = G_AA; nsel = NS_ADR; end
              end
              RMC_BRK: begin
                case (esb)
                  EB_H:    begin psh = 1'b1; nsb = EB_L; pbv = epc[7:0]; end
                  EB_L:    begin psh = 1'b1; nsb = EB_P; pbv = pbyte; end
                  default: begin                                             // vector; I = 1, D = 0
                    nk = E_VL; gac = G_V; nsel = NS_ADR; ldaa = 1'b1;
                    n_p[2] = 1'b1; n_p[3] = 1'b0;
                  end
                endcase
              end
              RMC_PWI: begin
                if (esb == EB_H) begin psh = 1'b1; nsb = EB_L; pbv = eol; end
                else begin t0 = 1'b1; nsel = NS_PCK; end
              end
              RMC_PWA: begin
                if (esb == EB_H) begin psh = 1'b1; nsb = EB_L; pbv = eopd[7:0]; end
                else begin t0 = 1'b1; nsel = NS_PCK; end
              end
              default: begin t0 = 1'b1; nsel = NS_PCK; end                  // PHx
            endcase
          end
          E_SR: begin
            case (er.cl)
              RMC_RTS, RMC_RTN: begin
                if (esb == EB_L) begin n_ol = data_in; pul = 1'b1; nsb = EB_H; end
                else begin n_oh = data_in; nk = E_DM; gac = G_DL; nsel = NS_ADR; ncn = 2'd0; end
              end
              RMC_RTI: begin
                case (esb)
                  EB_P: begin                                                // P at once, E, B held
                    n_p = {data_in[7:6], eE, data_in[3:0]}; n_vc = 1'b1;
                    pul = 1'b1; nsb = EB_L;
                  end
                  EB_L:    begin n_ol = data_in; pul = 1'b1; nsb = EB_H; end
                  default: begin t0 = 1'b1; gac = G_DL; nsel = NS_ADR; end
                endcase
              end
              default: begin t0 = 1'b1; nsel = NS_PCK; end                  // PLx: ALU takes the data
            endcase
          end
          E_RL: begin
            n_opd[7:0] = data_in; nk = E_RH; nsel = NS_ADR;
            gac = (er.cl == RMC_WBP) ? G_AA1P : G_AA1;                      // INW, DEW: within page B
          end
          E_RH: begin
            if (er.cl == RMC_PWA) begin psh = 1'b1; nsb = EB_H; pbv = data_in; end
            else begin
              n_opd = wd_res; n_p = wd_p;
              nk = E_WL; gac = G_AA; nsel = NS_ADR; ndo = wd_res[7:0];
            end
          end
          E_WL: begin
            nk = E_WH; nsel = NS_ADR; ndo = eopd[15:8];
            gac = (er.cl == RMC_WBP) ? G_AA1P : G_AA1;
          end
          E_VL: begin n_ol = data_in; nk = E_VH; gac = G_AA1; nsel = NS_ADR; end
          E_VH: begin t0 = 1'b1; gac = G_DL; nsel = NS_ADR; end
          default: begin t0 = 1'b1; nsel = NS_PCK; end                      // WR, WM, WH
        endcase
        if (psh) begin nk = E_SW; nsel = NS_STK; ndo = pbv; end
        if (pul) begin nk = E_SR; nsel = NS_STK; end
        if (t0)  nk = E_T0;
      end

      // MAP = 1 (4510 timing): registered address-adder recipe, computed from the inputs of the state
      // registers (cycle, row class, E), hence the one of the cycle where it is used. It depends only
      // on these three: where the adder is unused (branch not taken, push, wait) the choice is free
      if (MAP) begin : g_grec
      logic [4:0] ck_n, cl_x;
      logic [1:0] ix_x;
      logic       e_n;
      logic [7:0] gac_n, gac_q, x_n, y_n, z_n;
      assign ck_n = rst ? E_RST : (ld ? esi.ck : (adv ? nk : eck));
      // row class and index after the edge, from the table on the bus opcode (in a T0 that goes to O1
      // there is no sequence: the opcode is data_in; in a T0 that goes elsewhere the recipe and index
      // are unused) or from the chain, without going through edi
      /* verilator lint_off UNUSEDSIGNAL */
      rmce_row_t r_bus, r_ld;              // class and index are needed
      /* verilator lint_on UNUSEDSIGNAL */
      rm6502_dce02 u_dbus (.opc(data_in), .row(r_bus));
      rm6502_dce02 u_dld  (.opc(esi.ir), .row(r_ld));
      assign cl_x = ld ? r_ld.cl : ((adv & (eck == E_T0)) ? r_bus.cl : er.cl);
      assign ix_x = rst ? er_d.ix : (ld ? r_ld.ix : ((adv & (eck == E_T0)) ? r_bus.ix : er.ix));
      // registered adder index: X, Y, Z after the edge
      assign x_n = ld ? esi.x : ((adv & (eck == E_T0)) ? cx_x : ex);
      assign y_n = ld ? esi.y : ((adv & (eck == E_T0)) ? cx_y : ey);
      assign z_n = rst ? 8'h00 : (ld ? esi.z : ((adv & (eck == E_T0)) ? cx_z : ez));
      always_ff @(posedge clk) begin
        case (ix_x)
          RMC_I_X: eix_q <= x_n;
          RMC_I_Y: eix_q <= y_n;
          RMC_I_Z: eix_q <= z_n;
          default: eix_q <= 8'h00;
        endcase
      end
      assign e_n  = rst ? 1'b1 : (ld ? esi.p[4] : (adv ? (sp_t0 ? cx_p[4] : n_p[4]) : eE));
      always_comb begin
        gac_n = G_DL;
        case (ck_n)
          E_RST: gac_n = G_V;                                              // FFFC
          E_O1: begin
            case (cl_x)
              RMC_IY, RMC_WBP: gac_n = G_BD;
              RMC_SY:          gac_n = {GB_S, GO_DI, 1'b0, e_n};
              RMC_REL:         gac_n = G_BTN;
              default:         gac_n = G_BDX;                              // BP BPM BPB BB IX
            endcase
          end
          E_O2: begin
            case (cl_x)
              RMC_WREL, RMC_BSR:                  gac_n = G_PCDL;
              RMC_BB:                             gac_n = G_BTN;
              RMC_JMP, RMC_JSR, RMC_WAB, RMC_PWA: gac_n = G_DL;
              default:                            gac_n = G_DLX;          // AB ABM ABB JMI JSI
            endcase
          end
          E_DM:  gac_n = (cl_x == RMC_SY) ? G_HLX : G_HL1;                 // (d,SP),Y; RTS RTN
          E_PL: begin
            case (cl_x)
              RMC_IX, RMC_IY: gac_n = G_AA1P;
              RMC_SY:         gac_n = {GB_AA, GO_0, 1'b1, e_n};
              default:        gac_n = G_AA1;                               // JMP (ABS), JSR (ABS)
            endcase
          end
          E_PH:  gac_n = (cl_x == RMC_IY) ? G_DLX : G_DL;
          E_SW:  gac_n = (cl_x == RMC_JSI) ? G_AA : G_V;                   // JSR (ABS,X); vector
          E_SR:  gac_n = G_DL;                                             // RTS RTN RTI
          E_RL, E_WL: gac_n = (cl_x == RMC_WBP) ? G_AA1P : G_AA1;          // INW, DEW: within page B
          E_RH:  gac_n = G_AA;
          E_VL:  gac_n = G_AA1;
          E_VH:  gac_n = G_DL;
          default: ;
        endcase
      end
      always_ff @(posedge clk) gac_q <= gac_n;
      assign {ga_b, ga_o, ga_c, ga_w} = gac_q;
      end

      logic [15:0] naf;
      if (MAP) begin : g_nafm
        // 4510 timing: stack without the sign coming from the pull (push at S, pull at S + 1; T0: S + 1
        // of RTS); in T0 the next cycle is the wait (sequence), S + 1 (RTS) or PC + 1, selected by tpu
        // last
        logic [15:0] sp_p1, sp_p1w, naf_c;
        assign sp_p1  = es + 16'd1;
        assign sp_p1w = eE ? {es[15:8], sp_p1[7:0]} : sp_p1;
        always_comb begin
          case (nsel)
            NS_ADR:  naf_c = ga_s;
            NS_PCI:  naf_c = pcinc;
            NS_PCK:  naf_c = epc;
            NS_STK:  naf_c = pul ? (sp_t0 ? sp_c1 : sp_p1w) : es;
            default: naf_c = ela;
          endcase
        end
        assign naf = (eck == E_T0) ? ((epend != EQ_NO) ? ela : (tpu ? sp_c1 : pcinc)) : naf_c;
      end
      else begin : g_nafo
        always_comb begin
          case (nsel)
            NS_ADR:  naf = ga_s;
            NS_PCI:  naf = pcinc;
            NS_PCK:  naf = epc;
            NS_STK:  naf = pul ? sp_new : es;
            default: naf = ela;
          endcase
        end
      end

      // lines of the next cycle and core registers
      logic nrw, nsync;
      assign nrw    = ~((nk == E_WR) | (nk == E_WM) | (nk == E_SW) | (nk == E_WL) | (nk == E_WH));
      assign nsync  = (nk == E_T0);
      logic [15:0] addr_l;                       // next address, logical
      assign addr_l = rst ? ela : (ss_load ? esi.addr : (adv ? naf : ela));
      assign rw_k   = rst ? 1'b1 : (ss_load ? esi.rw : (adv ? nrw : rw));
      assign sync_k = rst ? 1'b0 : (ss_load ? esi.sync : (adv ? nsync : sync));

      // interrupts (docs/05-65ce02-4510.md §6, as on the 65C02): sampled at every cen; decision in the
      // last cycle of a multi-cycle instruction, never after a 1-cycle one nor after a sequence
      logic [1:0] epoll;
      logic       enmi_e, eso_e;
      // CLI and SEI (2 cycles): the new I already applies to the polling of their last cycle
      // (docs/05-65ce02-4510.md §7 M6b)
      logic ei_p;
      assign ei_p   = ((er.op == RMC_O_FLG) & (er.rg == 3'd2)) ? er.rd[0] : eI;
      assign epoll  = enmi_p ? EQ_NMI : ((eirq_s & ~ei_p) ? EQ_IRQ : EQ_NO);
      assign enmi_e = smp & enmi_l & ~nmi_n;
      assign eso_e  = smp & ~rst & eso_l & ~so_n;

      always_ff @(posedge clk) begin
        if (rst) begin
          ep[4] <= 1'b1; ep[3] <= 1'b0; ep[2] <= 1'b1;                     // E = 1, D = 0, I = 1
          es[15:8] <= 8'h01; eb <= 8'h00; ez <= 8'h00;
          eck <= E_RST; ecn <= 2'd0; esk <= EQ_RES; epend <= EQ_NO; enmi_p <= 1'b0;
          eir <= 8'hEA; er <= er_d;
        end
        else if (ld) begin
          edo <= esi.dout; ea <= esi.a; ex <= esi.x; ey <= esi.y; ez <= esi.z; eb <= esi.b;
          es <= esi.s; ep <= esi.p; epc <= esi.pc; eir <= esi.ir; er <= er_d;
          eol <= esi.ol; eoh <= esi.oh; eaa <= esi.aa; eopd <= esi.opd;
          eck <= esi.ck; esb <= esi.sb; ecn <= esi.cn; esk <= esi.sk; epend <= esi.pend;
          enmi_p <= esi.nmi_p;
          eres <= esi.res; efn <= esi.fn; efv <= esi.fv; efc <= esi.fc;
        end
        else begin
          if (adv) begin
            eck <= nk; esb <= nsb; ecn <= ncn; edo <= ndo; eol <= n_ol; eoh <= n_oh; epc <= n_pc;
            eopd <= n_opd;
            if (ldaa) eaa <= ga_s;
            if (eck != E_DM) begin eres <= cu_res; efn <= cu_m[7]; efv <= cu_vf; efc <= cu_cadd; end
            if (sp_t0 | psh | pul) es <= sp_new;
            epend <= (t0 & (eck != E_T0) & (eck != E_VH) & ~einh) ? epoll : EQ_NO;
            ep <= sp_t0 ? cx_p : n_p;
            if (eck == E_T0) begin
              ea <= cx_a; ex <= cx_x; ey <= cx_y; ez <= cx_z; eb <= cx_b;
              eir <= edi; er <= er_d; esk <= epend;
            end
            // the NMI is consumed when an interrupt vector is selected; a late one is lost
            // (docs/01-nmos.md §6)
            if ((eck == E_SW) & (esb == EB_P) & (esk != EQ_NO) & (esk != EQ_RES)) enmi_p <= 1'b0;
            if ((eck == E_VH) & nmi_n & (esk != EQ_NO) & (esk != EQ_RES)) enmi_p <= 1'b0;
          end
          // S.O. sets V, if the cycle does not write V
          if (eso_e & ~(adv & (sp_t0 ? cx_vc : n_vc))) ep[5] <= 1'b1;
          if (enmi_e) enmi_p <= 1'b1;
        end
        if (ld) begin
          enmi_l <= esi.nmi_l; eirq_s <= esi.irq_s; eso_l <= esi.so_l;
        end
        else if (smp) begin
          enmi_l <= nmi_n; eirq_s <= ~irq_n; eso_l <= so_n;
        end
      end

      assign dout_k = edo;
      assign ind_k  = ((eir == 8'hB1) & (eck == E_RD)) | ((eir == 8'h91) & (eck == E_WR));

      // --- 4510 (MAP = 1, docs/05-65ce02-4510.md §7): mapper registers loaded from A, X, Y, Z at the
      //     end of the last cycle of MAP (the next cycle is already translated with the new mapper);
      //     translation of every access: output[19:8] = A15-A8 + region offset, if the block is
      //     mapped; MAP/ low. Inhibit: on during the MAP cycles, off on execution of a NOP (EA) at the
      //     following T0; the NMI meanwhile stays remembered. Reset: mapper and inhibit at zero.
      //     Logical address inside, physical outside
      if (MAP) begin : g_map
        logic [7:0]  ema, emx, emy, emz, nma, nmx, nmy, nmz;
        logic [15:0] elog;
        logic [3:0]  eahi;
        logic        emapn, einh_q, mlast;
        // keep: without it, synthesis merges the source translations into one sum with the selector
        // in front (measured: u_trl with the stack, pul in front of the sum)
        wire  [11:0] tl_ph /* synthesis keep */;
        wire         tl_mp /* synthesis keep */;
        rm6502_ssmap_t msi;
        assign msi = rm6502_ssmap_t'(ss_din[SSW-1:$bits(rm6502_ssce_t)]);
        assign ss_k[SSW-1:$bits(rm6502_ssce_t)] = {ema, emx, emy, emz, einh_q};   // order of rm6502_ssmap_t
        assign ela  = elog;
        assign einh = einh_q;
        // end of the last cycle of MAP: the mapper takes A, X, Y, Z (already updated at the T0 of
        // MAP)
        assign mlast = (eck == E_DM) & (er.cl == RMC_MAP) & (ecn == 2'd2);
        assign {nma, nmx, nmy, nmz} = mlast ? {ea, ex, ey, ez} : {ema, emx, emy, emz};
        // translation of every source before the selection: PC (with the new mapper, the only one that
        // sees it: after MAP the next access is at PC), PC + 1, S, S + 1 of the pull, S + 1 of the T0
        // (RTS). Wait: the current physical address
        logic [7:0]  sp_p1h;                 // S + 1 of the pull, high byte, without the sign from the pull
        assign sp_p1h = eE ? es[15:8] : (es[15:8] + {7'd0, &es[7:0]});
        wire  [11:0] pk_ph /* synthesis keep */;
        wire  [11:0] pi_ph /* synthesis keep */;
        wire  [11:0] se_ph /* synthesis keep */;
        wire  [11:0] s1_ph /* synthesis keep */;
        wire  [11:0] sc_ph /* synthesis keep */;
        wire         pk_mp /* synthesis keep */;
        wire         pi_mp /* synthesis keep */;
        wire         se_mp /* synthesis keep */;
        wire         s1_mp /* synthesis keep */;
        wire         sc_mp /* synthesis keep */;
        logic [11:0] o_ph;
        logic        o_mp;
        rm6502_maptr u_tpk (.ah(epc[15:8]),    .ma(nma), .mx(nmx), .my(nmy), .mz(nmz), .ph(pk_ph), .mp(pk_mp));
        rm6502_maptr u_tpi (.ah(pcinc[15:8]),  .ma(ema), .mx(emx), .my(emy), .mz(emz), .ph(pi_ph), .mp(pi_mp));
        rm6502_maptr u_tse (.ah(es[15:8]),     .ma(ema), .mx(emx), .my(emy), .mz(emz), .ph(se_ph), .mp(se_mp));
        rm6502_maptr u_ts1 (.ah(sp_p1h),.ma(ema), .mx(emx), .my(emy), .mz(emz), .ph(s1_ph), .mp(s1_mp));
        rm6502_maptr u_tsc (.ah(sp_c1[15:8]),  .ma(ema), .mx(emx), .my(emy), .mz(emz), .ph(sc_ph), .mp(sc_mp));
        always_comb begin
          if (eck == E_T0)                       // T0: wait, S + 1 of RTS or PC + 1, tpu last
            {o_ph, o_mp} = (epend != EQ_NO) ? {eahi, addr[15:8], ~emapn} : (tpu ? {sc_ph, sc_mp} : {pi_ph, pi_mp});
          else begin
            case (nsel)
              NS_PCI:  {o_ph, o_mp} = {pi_ph, pi_mp};
              NS_PCK:  {o_ph, o_mp} = {pk_ph, pk_mp};
              NS_STK:  {o_ph, o_mp} = pul ? (sp_t0 ? {sc_ph, sc_mp} : {s1_ph, s1_mp}) : {se_ph, se_mp};
              default: {o_ph, o_mp} = {eahi, addr[15:8], ~emapn};
            endcase
          end
        end
        // adder: the two regions summed in parallel, the block selects at the end
        // keep: without it, synthesis merges the two sums into one with the selector on the operand
        // (measured)
        wire  [11:0] a_lo /* synthesis keep */;
        wire  [11:0] a_up /* synthesis keep */;
        // keep: the final selection stays a LUT of s_up, s_lo, a_up, a_lo, t_ph after the two sums
        wire  [11:0] t_ph /* synthesis keep */;
        wire         s_up /* synthesis keep */;
        wire         s_lo /* synthesis keep */;
        wire         t_mp /* synthesis keep */;
        logic [11:0] f_ph;
        logic        a_mp, a_go;
        assign a_lo = {4'h0, ga_s[15:8]} + {emx[3:0], ema};
        assign a_up = {4'h0, ga_s[15:8]} + {emz[3:0], emy};
        assign a_mp = ga_s[15] ? emz[{1'b1, ga_s[14:13]}] : emx[{1'b1, ga_s[14:13]}];
        assign a_go = ~rst & ~ss_load & adv & (nsel == NS_ADR);
        assign s_up = a_go & a_mp & ga_s[15];
        assign s_lo = a_go & a_mp & ~ga_s[15];
        rm6502_maptr u_trl (.ah(esi.addr[15:8]), .ma(msi.ma), .mx(msi.mx), .my(msi.my), .mz(msi.mz), .ph(tl_ph), .mp(tl_mp));
        // [19:8] and mapped block of the next cycle: everything that is not a region sum, then the two
        assign {t_ph, t_mp} = rst ? {4'h0, elog[15:8], 1'b0} :
                              (ss_load ? {tl_ph, tl_mp} :
                              (~adv ? {eahi, addr[15:8], ~emapn} :
                              ((nsel == NS_ADR) ? {4'h0, ga_s[15:8], 1'b0} : {o_ph, o_mp})));
        assign f_ph = s_up ? a_up : (s_lo ? a_lo : t_ph);
        always_ff @(posedge clk) begin
          eahi  <= f_ph[11:8];
          emapn <= ~(s_up | s_lo | t_mp);
          if (rst) begin
            ema <= 8'h00; emx <= 8'h00; emy <= 8'h00; emz <= 8'h00; einh_q <= 1'b0;   // empty mapper
          end
          else if (ld) begin
            ema <= msi.ma; emx <= msi.mx; emy <= msi.my; emz <= msi.mz; einh_q <= msi.inh;
          end
          else if (adv) begin
            ema <= nma; emx <= nmx; emy <= nmy; emz <= nmz;
            if ((eck == E_DM) & (er.cl == RMC_MAP)) einh_q <= 1'b1;
            else if ((eck == E_T0) & (eir == 8'hEA)) einh_q <= 1'b0;
          end
        end
        always_ff @(posedge clk) elog <= addr_l;
        assign addr_k = {f_ph[7:0], rst ? elog[7:0] : (ss_load ? esi.addr[7:0] : (adv ? naf[7:0] : addr[7:0]))};
        assign ahi_e  = eahi;
        assign mapn_e = emapn;
      end
      else begin : g_nmap
        assign ela    = addr;
        assign einh   = 1'b0;
        assign addr_k = addr_l;
      end
    end
  endgenerate

endmodule


// HuC6280 opcode signals (docs/03-huc6280.md §3): a function of the decoder row and the opcode
// only. rm6502 computes it on the incoming opcode and registers it with the row.
/* verilator lint_off DECLFILENAME */
module rm6502_hfl (
/* verilator lint_on DECLFILENAME */
  /* verilator lint_off UNUSEDSIGNAL */
  input  rm6502_pkg::rm6502_row_t r,   // only some fields
  /* verilator lint_on UNUSEDSIGNAL */
  input  logic [7:0]              op,
  output logic [25:0]             f
);
  import rm6502_pkg::*;
  logic nx, jsr, bsr;
  assign nx  = (r.cls == RM_CL_NOPX);
  assign jsr = (r.cls == RM_CL_JSR);
  assign bsr = jsr & (r.mode == RM_M_REL);
  assign f = {nx,                                                   // c_nopx
              nx & (r.alu == RM_ALU_R),                             // c_undef
              nx & (r.alu == RM_ALU_M),                             // c_clr
              nx & (r.alu == RM_ALU_AND),                           // c_blk
              nx & (r.alu == RM_ALU_TAM),                           // c_tam
              nx & (r.alu == RM_ALU_TMA),                           // c_tma
              nx & (r.alu == RM_ALU_ST),                            // c_st
              nx & (r.alu == RM_ALU_SWP),                           // c_swp
              nx & (r.alu == RM_ALU_CS),                            // c_cs
              nx & (r.alu == RM_ALU_SET),                           // c_set
              bsr,                                                  // c_bsr
              jsr & ~bsr,                                           // c_jsr
              (r.cls == RM_CL_READ) & (r.fk == RM_FK_TST),          // c_tst
              (r.cls == RM_CL_BB),                                  // c_bb
              (r.cls == RM_CL_PUSH),                                // c_push
              (r.cls == RM_CL_PULL),                                // c_pull
              (r.cls == RM_CL_IMP),                                 // c_imp
              (r.cls == RM_CL_RMW) & (r.rmw == RM_RMW_NONE) & ~r.rd[0],   // c_bits: RMB, SMB
              (r.cls == RM_CL_READ) & ((r.alu == RM_ALU_ADC) | (r.alu == RM_ALU_SBC)),   // c_dec w/o D
              (r.cls == RM_CL_READ) & r.wr[0] & (r.fk == RM_FK_RES) &                      // c_top w/o T
                ((r.alu == RM_ALU_OR) | (r.alu == RM_ALU_AND) | (r.alu == RM_ALU_EOR) | (r.alu == RM_ALU_ADC)),
              (r.grp == RM_G_UNS),                                  // c_rpc
              (r.mode == RM_M_IZY),                                 // c_izy
              op == 8'hC3, op == 8'hD3, op == 8'hE3, op == 8'hF3};  // c_tdd, c_tin, c_tia, c_tai
endmodule

// 65816 decode row (docs/04-65816.md, 65816_opcode.tsv): table of the 256 opcodes, combinational.
// Mnemonic, mode and Table 5-7 block in the comment of each row.
/* verilator lint_off DECLFILENAME */
module rm6502_d816 (
/* verilator lint_on DECLFILENAME */
  input  logic [7:0]              opc,
  output rm6502_pkg::rm816_row_t  row
);
  import rm6502_pkg::*;
  // the table writes a bit vector (as in rm6502_decode); the row is its reading as a struct
  logic [$bits(rm816_row_t)-1:0] k;
  assign row = rm816_row_t'(k);
  always_comb begin
    case (opc)
      8'h00: k = {RM8_BRK, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // BRK s 22j
      8'h01: k = {RM8_INX, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ORA (d,x) 11
      8'h02: k = {RM8_BRK, RM8_C_NO, RM8_O_COP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // COP s 22j
      8'h03: k = {RM8_SR, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ORA d,s 23
      8'h04: k = {RM8_DP, RM8_C_RMW, RM8_O_TSB, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // TSB d 10b
      8'h05: k = {RM8_DP, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ORA d 10a
      8'h06: k = {RM8_DP, RM8_C_RMW, RM8_O_ASL, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ASL d 10b
      8'h07: k = {RM8_INL, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ORA [d] 15
      8'h08: k = {RM8_PSH, RM8_C_NO, RM8_O_NOP, RM8_R_P, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // PHP s 22c
      8'h09: k = {RM8_IMM, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ORA # 18
      8'h0A: k = {RM8_IMP, RM8_C_NO, RM8_O_ASL, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ASL A 8
      8'h0B: k = {RM8_PSH, RM8_C_NO, RM8_O_NOP, RM8_R_D, RM8_R_A, RM8_W_16, 1'b1, 1'b0};   // PHD s 22c
      8'h0C: k = {RM8_ABS, RM8_C_RMW, RM8_O_TSB, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // TSB a 1d
      8'h0D: k = {RM8_ABS, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ORA a 1a
      8'h0E: k = {RM8_ABS, RM8_C_RMW, RM8_O_ASL, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ASL a 1d
      8'h0F: k = {RM8_ABL, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ORA al 4a
      8'h10: k = {RM8_BRA, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // BPL r 20
      8'h11: k = {RM8_INY, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // ORA (d),y 13
      8'h12: k = {RM8_IND, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ORA (d) 12
      8'h13: k = {RM8_SRY, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // ORA (d,s),y 24
      8'h14: k = {RM8_DP, RM8_C_RMW, RM8_O_TRB, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // TRB d 10b
      8'h15: k = {RM8_DPX, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ORA d,x 16a
      8'h16: k = {RM8_DPX, RM8_C_RMW, RM8_O_ASL, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ASL d,x 16b
      8'h17: k = {RM8_ILY, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // ORA [d],y 14
      8'h18: k = {RM8_IMP, RM8_C_NO, RM8_O_FLG, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // CLC i 19a
      8'h19: k = {RM8_ABY, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // ORA a,y 7
      8'h1A: k = {RM8_IMP, RM8_C_NO, RM8_O_INC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // INC A 8
      8'h1B: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_A, RM8_R_S, RM8_W_16, 1'b0, 1'b0};   // TCS i 19a
      8'h1C: k = {RM8_ABS, RM8_C_RMW, RM8_O_TRB, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // TRB a 1d
      8'h1D: k = {RM8_ABX, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ORA a,x 6a
      8'h1E: k = {RM8_ABX, RM8_C_RMW, RM8_O_ASL, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ASL a,x 6b
      8'h1F: k = {RM8_ALX, RM8_C_RD, RM8_O_ORA, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ORA al,x 5
      8'h20: k = {RM8_JSR, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // JSR a 1c
      8'h21: k = {RM8_INX, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // AND (d,x) 11
      8'h22: k = {RM8_JSL, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b1, 1'b0};   // JSL al 4c
      8'h23: k = {RM8_SR, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // AND d,s 23
      8'h24: k = {RM8_DP, RM8_C_RD, RM8_O_BIT, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // BIT d 10a
      8'h25: k = {RM8_DP, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // AND d 10a
      8'h26: k = {RM8_DP, RM8_C_RMW, RM8_O_ROL, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ROL d 10b
      8'h27: k = {RM8_INL, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // AND [d] 15
      8'h28: k = {RM8_PUL, RM8_C_NO, RM8_O_LD, RM8_R_P, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // PLP s 22b
      8'h29: k = {RM8_IMM, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // AND # 18
      8'h2A: k = {RM8_IMP, RM8_C_NO, RM8_O_ROL, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ROL A 8
      8'h2B: k = {RM8_PUL, RM8_C_NO, RM8_O_LD, RM8_R_D, RM8_R_A, RM8_W_16, 1'b1, 1'b0};   // PLD s 22b
      8'h2C: k = {RM8_ABS, RM8_C_RD, RM8_O_BIT, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // BIT a 1a
      8'h2D: k = {RM8_ABS, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // AND a 1a
      8'h2E: k = {RM8_ABS, RM8_C_RMW, RM8_O_ROL, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ROL a 1d
      8'h2F: k = {RM8_ABL, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // AND al 4a
      8'h30: k = {RM8_BRA, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_X, RM8_W_8, 1'b0, 1'b0};   // BMI r 20
      8'h31: k = {RM8_INY, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // AND (d),y 13
      8'h32: k = {RM8_IND, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // AND (d) 12
      8'h33: k = {RM8_SRY, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // AND (d,s),y 24
      8'h34: k = {RM8_DPX, RM8_C_RD, RM8_O_BIT, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // BIT d,x 16a
      8'h35: k = {RM8_DPX, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // AND d,x 16a
      8'h36: k = {RM8_DPX, RM8_C_RMW, RM8_O_ROL, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ROL d,x 16b
      8'h37: k = {RM8_ILY, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // AND [d],y 14
      8'h38: k = {RM8_IMP, RM8_C_NO, RM8_O_FLG, RM8_R_A, RM8_R_X, RM8_W_8, 1'b0, 1'b0};   // SEC i 19a
      8'h39: k = {RM8_ABY, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // AND a,y 7
      8'h3A: k = {RM8_IMP, RM8_C_NO, RM8_O_DEC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // DEC A 8
      8'h3B: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_S, RM8_R_A, RM8_W_16, 1'b0, 1'b0};   // TSC i 19a
      8'h3C: k = {RM8_ABX, RM8_C_RD, RM8_O_BIT, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // BIT a,x 6a
      8'h3D: k = {RM8_ABX, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // AND a,x 6a
      8'h3E: k = {RM8_ABX, RM8_C_RMW, RM8_O_ROL, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ROL a,x 6b
      8'h3F: k = {RM8_ALX, RM8_C_RD, RM8_O_AND, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // AND al,x 5
      8'h40: k = {RM8_RTI, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_16, 1'b0, 1'b0};   // RTI s 22g
      8'h41: k = {RM8_INX, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // EOR (d,x) 11
      8'h42: k = {RM8_WDM, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // WDM i 18
      8'h43: k = {RM8_SR, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // EOR d,s 23
      8'h44: k = {RM8_MV, RM8_C_NO, RM8_O_MVP, RM8_R_A, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // MVP xyc 9b
      8'h45: k = {RM8_DP, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // EOR d 10a
      8'h46: k = {RM8_DP, RM8_C_RMW, RM8_O_LSR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LSR d 10b
      8'h47: k = {RM8_INL, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // EOR [d] 15
      8'h48: k = {RM8_PSH, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // PHA s 22c
      8'h49: k = {RM8_IMM, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // EOR # 18
      8'h4A: k = {RM8_IMP, RM8_C_NO, RM8_O_LSR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LSR A 8
      8'h4B: k = {RM8_PSH, RM8_C_NO, RM8_O_NOP, RM8_R_PB, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // PHK s 22c
      8'h4C: k = {RM8_JMP, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // JMP a 1b
      8'h4D: k = {RM8_ABS, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // EOR a 1a
      8'h4E: k = {RM8_ABS, RM8_C_RMW, RM8_O_LSR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LSR a 1d
      8'h4F: k = {RM8_ABL, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // EOR al 4a
      8'h50: k = {RM8_BRA, RM8_C_NO, RM8_O_NOP, RM8_R_X, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // BVC r 20
      8'h51: k = {RM8_INY, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // EOR (d),y 13
      8'h52: k = {RM8_IND, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // EOR (d) 12
      8'h53: k = {RM8_SRY, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // EOR (d,s),y 24
      8'h54: k = {RM8_MV, RM8_C_NO, RM8_O_MVN, RM8_R_A, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // MVN xyc 9a
      8'h55: k = {RM8_DPX, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // EOR d,x 16a
      8'h56: k = {RM8_DPX, RM8_C_RMW, RM8_O_LSR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LSR d,x 16b
      8'h57: k = {RM8_ILY, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // EOR [d],y 14
      8'h58: k = {RM8_IMP, RM8_C_NO, RM8_O_FLG, RM8_R_Y, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // CLI i 19a
      8'h59: k = {RM8_ABY, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // EOR a,y 7
      8'h5A: k = {RM8_PSH, RM8_C_NO, RM8_O_NOP, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // PHY s 22c
      8'h5B: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_A, RM8_R_D, RM8_W_16, 1'b0, 1'b0};   // TCD i 19a
      8'h5C: k = {RM8_JML, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // JMP al 4b
      8'h5D: k = {RM8_ABX, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // EOR a,x 6a
      8'h5E: k = {RM8_ABX, RM8_C_RMW, RM8_O_LSR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LSR a,x 6b
      8'h5F: k = {RM8_ALX, RM8_C_RD, RM8_O_EOR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // EOR al,x 5
      8'h60: k = {RM8_RTS, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_16, 1'b0, 1'b0};   // RTS s 22h
      8'h61: k = {RM8_INX, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ADC (d,x) 11
      8'h62: k = {RM8_PER, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_16, 1'b1, 1'b0};   // PER s 22f
      8'h63: k = {RM8_SR, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ADC d,s 23
      8'h64: k = {RM8_DP, RM8_C_WR, RM8_O_STZ, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STZ d 10a
      8'h65: k = {RM8_DP, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ADC d 10a
      8'h66: k = {RM8_DP, RM8_C_RMW, RM8_O_ROR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ROR d 10b
      8'h67: k = {RM8_INL, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ADC [d] 15
      8'h68: k = {RM8_PUL, RM8_C_NO, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // PLA s 22b
      8'h69: k = {RM8_IMM, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ADC # 18
      8'h6A: k = {RM8_IMP, RM8_C_NO, RM8_O_ROR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ROR A 8
      8'h6B: k = {RM8_RTL, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_16, 1'b1, 1'b0};   // RTL s 22i
      8'h6C: k = {RM8_JPI, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // JMP (a) 3b
      8'h6D: k = {RM8_ABS, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ADC a 1a
      8'h6E: k = {RM8_ABS, RM8_C_RMW, RM8_O_ROR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ROR a 1d
      8'h6F: k = {RM8_ABL, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ADC al 4a
      8'h70: k = {RM8_BRA, RM8_C_NO, RM8_O_NOP, RM8_R_X, RM8_R_X, RM8_W_8, 1'b0, 1'b0};   // BVS r 20
      8'h71: k = {RM8_INY, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // ADC (d),y 13
      8'h72: k = {RM8_IND, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ADC (d) 12
      8'h73: k = {RM8_SRY, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // ADC (d,s),y 24
      8'h74: k = {RM8_DPX, RM8_C_WR, RM8_O_STZ, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STZ d,x 16a
      8'h75: k = {RM8_DPX, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ADC d,x 16a
      8'h76: k = {RM8_DPX, RM8_C_RMW, RM8_O_ROR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ROR d,x 16b
      8'h77: k = {RM8_ILY, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // ADC [d],y 14
      8'h78: k = {RM8_IMP, RM8_C_NO, RM8_O_FLG, RM8_R_Y, RM8_R_X, RM8_W_8, 1'b0, 1'b0};   // SEI i 19a
      8'h79: k = {RM8_ABY, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // ADC a,y 7
      8'h7A: k = {RM8_PUL, RM8_C_NO, RM8_O_LD, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // PLY s 22b
      8'h7B: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_D, RM8_R_A, RM8_W_16, 1'b0, 1'b0};   // TDC i 19a
      8'h7C: k = {RM8_JPX, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // JMP (a,x) 2a
      8'h7D: k = {RM8_ABX, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ADC a,x 6a
      8'h7E: k = {RM8_ABX, RM8_C_RMW, RM8_O_ROR, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ROR a,x 6b
      8'h7F: k = {RM8_ALX, RM8_C_RD, RM8_O_ADC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // ADC al,x 5
      8'h80: k = {RM8_BRA, RM8_C_NO, RM8_O_NOP, RM8_R_D, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // BRA r 20
      8'h81: k = {RM8_INX, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STA (d,x) 11
      8'h82: k = {RM8_BRL, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // BRL rl 21
      8'h83: k = {RM8_SR, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STA d,s 23
      8'h84: k = {RM8_DP, RM8_C_WR, RM8_O_ST, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // STY d 10a
      8'h85: k = {RM8_DP, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STA d 10a
      8'h86: k = {RM8_DP, RM8_C_WR, RM8_O_ST, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // STX d 10a
      8'h87: k = {RM8_INL, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STA [d] 15
      8'h88: k = {RM8_IMP, RM8_C_NO, RM8_O_DEC, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // DEY i 19a
      8'h89: k = {RM8_IMM, RM8_C_RD, RM8_O_BITI, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // BIT # 18
      8'h8A: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_X, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // TXA i 19a
      8'h8B: k = {RM8_PSH, RM8_C_NO, RM8_O_NOP, RM8_R_DB, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // PHB s 22c
      8'h8C: k = {RM8_ABS, RM8_C_WR, RM8_O_ST, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // STY a 1a
      8'h8D: k = {RM8_ABS, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STA a 1a
      8'h8E: k = {RM8_ABS, RM8_C_WR, RM8_O_ST, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // STX a 1a
      8'h8F: k = {RM8_ABL, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STA al 4a
      8'h90: k = {RM8_BRA, RM8_C_NO, RM8_O_NOP, RM8_R_Y, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // BCC r 20
      8'h91: k = {RM8_INY, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // STA (d),y 13
      8'h92: k = {RM8_IND, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STA (d) 12
      8'h93: k = {RM8_SRY, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // STA (d,s),y 24
      8'h94: k = {RM8_DPX, RM8_C_WR, RM8_O_ST, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // STY d,x 16a
      8'h95: k = {RM8_DPX, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STA d,x 16a
      8'h96: k = {RM8_DPY, RM8_C_WR, RM8_O_ST, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b1};   // STX d,y 17
      8'h97: k = {RM8_ILY, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // STA [d],y 14
      8'h98: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_Y, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // TYA i 19a
      8'h99: k = {RM8_ABY, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // STA a,y 7
      8'h9A: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_X, RM8_R_S, RM8_W_16, 1'b0, 1'b0};   // TXS i 19a
      8'h9B: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_X, RM8_R_Y, RM8_W_X, 1'b0, 1'b0};   // TXY i 19a
      8'h9C: k = {RM8_ABS, RM8_C_WR, RM8_O_STZ, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STZ a 1a
      8'h9D: k = {RM8_ABX, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STA a,x 6a
      8'h9E: k = {RM8_ABX, RM8_C_WR, RM8_O_STZ, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STZ a,x 6a
      8'h9F: k = {RM8_ALX, RM8_C_WR, RM8_O_ST, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // STA al,x 5
      8'hA0: k = {RM8_IMM, RM8_C_RD, RM8_O_LD, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // LDY # 18
      8'hA1: k = {RM8_INX, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LDA (d,x) 11
      8'hA2: k = {RM8_IMM, RM8_C_RD, RM8_O_LD, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // LDX # 18
      8'hA3: k = {RM8_SR, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LDA d,s 23
      8'hA4: k = {RM8_DP, RM8_C_RD, RM8_O_LD, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // LDY d 10a
      8'hA5: k = {RM8_DP, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LDA d 10a
      8'hA6: k = {RM8_DP, RM8_C_RD, RM8_O_LD, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // LDX d 10a
      8'hA7: k = {RM8_INL, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LDA [d] 15
      8'hA8: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_A, RM8_R_Y, RM8_W_X, 1'b0, 1'b0};   // TAY i 19a
      8'hA9: k = {RM8_IMM, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LDA # 18
      8'hAA: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_A, RM8_R_X, RM8_W_X, 1'b0, 1'b0};   // TAX i 19a
      8'hAB: k = {RM8_PUL, RM8_C_NO, RM8_O_LD, RM8_R_DB, RM8_R_A, RM8_W_8, 1'b1, 1'b0};   // PLB s 22b
      8'hAC: k = {RM8_ABS, RM8_C_RD, RM8_O_LD, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // LDY a 1a
      8'hAD: k = {RM8_ABS, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LDA a 1a
      8'hAE: k = {RM8_ABS, RM8_C_RD, RM8_O_LD, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // LDX a 1a
      8'hAF: k = {RM8_ABL, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LDA al 4a
      8'hB0: k = {RM8_BRA, RM8_C_NO, RM8_O_NOP, RM8_R_Y, RM8_R_X, RM8_W_8, 1'b0, 1'b0};   // BCS r 20
      8'hB1: k = {RM8_INY, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // LDA (d),y 13
      8'hB2: k = {RM8_IND, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LDA (d) 12
      8'hB3: k = {RM8_SRY, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // LDA (d,s),y 24
      8'hB4: k = {RM8_DPX, RM8_C_RD, RM8_O_LD, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // LDY d,x 16a
      8'hB5: k = {RM8_DPX, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LDA d,x 16a
      8'hB6: k = {RM8_DPY, RM8_C_RD, RM8_O_LD, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b1};   // LDX d,y 17
      8'hB7: k = {RM8_ILY, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // LDA [d],y 14
      8'hB8: k = {RM8_IMP, RM8_C_NO, RM8_O_FLG, RM8_R_PB, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // CLV i 19a
      8'hB9: k = {RM8_ABY, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // LDA a,y 7
      8'hBA: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_S, RM8_R_X, RM8_W_X, 1'b0, 1'b0};   // TSX i 19a
      8'hBB: k = {RM8_IMP, RM8_C_NO, RM8_O_TFR, RM8_R_Y, RM8_R_X, RM8_W_X, 1'b0, 1'b0};   // TYX i 19a
      8'hBC: k = {RM8_ABX, RM8_C_RD, RM8_O_LD, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // LDY a,x 6a
      8'hBD: k = {RM8_ABX, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LDA a,x 6a
      8'hBE: k = {RM8_ABY, RM8_C_RD, RM8_O_LD, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b1};   // LDX a,y 7
      8'hBF: k = {RM8_ALX, RM8_C_RD, RM8_O_LD, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // LDA al,x 5
      8'hC0: k = {RM8_IMM, RM8_C_RD, RM8_O_CMP, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // CPY # 18
      8'hC1: k = {RM8_INX, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // CMP (d,x) 11
      8'hC2: k = {RM8_REP, RM8_C_NO, RM8_O_REP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // REP # 18
      8'hC3: k = {RM8_SR, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // CMP d,s 23
      8'hC4: k = {RM8_DP, RM8_C_RD, RM8_O_CMP, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // CPY d 10a
      8'hC5: k = {RM8_DP, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // CMP d 10a
      8'hC6: k = {RM8_DP, RM8_C_RMW, RM8_O_DEC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // DEC d 10b
      8'hC7: k = {RM8_INL, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // CMP [d] 15
      8'hC8: k = {RM8_IMP, RM8_C_NO, RM8_O_INC, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // INY i 19a
      8'hC9: k = {RM8_IMM, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // CMP # 18
      8'hCA: k = {RM8_IMP, RM8_C_NO, RM8_O_DEC, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // DEX i 19a
      8'hCB: k = {RM8_WAI, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // WAI i 19d
      8'hCC: k = {RM8_ABS, RM8_C_RD, RM8_O_CMP, RM8_R_Y, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // CPY a 1a
      8'hCD: k = {RM8_ABS, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // CMP a 1a
      8'hCE: k = {RM8_ABS, RM8_C_RMW, RM8_O_DEC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // DEC a 1d
      8'hCF: k = {RM8_ABL, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // CMP al 4a
      8'hD0: k = {RM8_BRA, RM8_C_NO, RM8_O_NOP, RM8_R_S, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // BNE r 20
      8'hD1: k = {RM8_INY, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // CMP (d),y 13
      8'hD2: k = {RM8_IND, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // CMP (d) 12
      8'hD3: k = {RM8_SRY, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // CMP (d,s),y 24
      8'hD4: k = {RM8_PEI, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_16, 1'b1, 1'b0};   // PEI s 22e
      8'hD5: k = {RM8_DPX, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // CMP d,x 16a
      8'hD6: k = {RM8_DPX, RM8_C_RMW, RM8_O_DEC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // DEC d,x 16b
      8'hD7: k = {RM8_ILY, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // CMP [d],y 14
      8'hD8: k = {RM8_IMP, RM8_C_NO, RM8_O_FLG, RM8_R_S, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // CLD i 19a
      8'hD9: k = {RM8_ABY, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // CMP a,y 7
      8'hDA: k = {RM8_PSH, RM8_C_NO, RM8_O_NOP, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // PHX s 22c
      8'hDB: k = {RM8_STP, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // STP i 19c
      8'hDC: k = {RM8_JLI, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // JMP (a) 3a
      8'hDD: k = {RM8_ABX, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // CMP a,x 6a
      8'hDE: k = {RM8_ABX, RM8_C_RMW, RM8_O_DEC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // DEC a,x 6b
      8'hDF: k = {RM8_ALX, RM8_C_RD, RM8_O_CMP, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // CMP al,x 5
      8'hE0: k = {RM8_IMM, RM8_C_RD, RM8_O_CMP, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // CPX # 18
      8'hE1: k = {RM8_INX, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // SBC (d,x) 11
      8'hE2: k = {RM8_REP, RM8_C_NO, RM8_O_SEP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // SEP # 18
      8'hE3: k = {RM8_SR, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // SBC d,s 23
      8'hE4: k = {RM8_DP, RM8_C_RD, RM8_O_CMP, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // CPX d 10a
      8'hE5: k = {RM8_DP, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // SBC d 10a
      8'hE6: k = {RM8_DP, RM8_C_RMW, RM8_O_INC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // INC d 10b
      8'hE7: k = {RM8_INL, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // SBC [d] 15
      8'hE8: k = {RM8_IMP, RM8_C_NO, RM8_O_INC, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // INX i 19a
      8'hE9: k = {RM8_IMM, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // SBC # 18
      8'hEA: k = {RM8_IMP, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // NOP i 19a
      8'hEB: k = {RM8_XBA, RM8_C_NO, RM8_O_XBA, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // XBA i 19b
      8'hEC: k = {RM8_ABS, RM8_C_RD, RM8_O_CMP, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // CPX a 1a
      8'hED: k = {RM8_ABS, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // SBC a 1a
      8'hEE: k = {RM8_ABS, RM8_C_RMW, RM8_O_INC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // INC a 1d
      8'hEF: k = {RM8_ABL, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // SBC al 4a
      8'hF0: k = {RM8_BRA, RM8_C_NO, RM8_O_NOP, RM8_R_S, RM8_R_X, RM8_W_8, 1'b0, 1'b0};   // BEQ r 20
      8'hF1: k = {RM8_INY, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // SBC (d),y 13
      8'hF2: k = {RM8_IND, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // SBC (d) 12
      8'hF3: k = {RM8_SRY, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // SBC (d,s),y 24
      8'hF4: k = {RM8_PEA, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_16, 1'b1, 1'b0};   // PEA s 22d
      8'hF5: k = {RM8_DPX, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // SBC d,x 16a
      8'hF6: k = {RM8_DPX, RM8_C_RMW, RM8_O_INC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // INC d,x 16b
      8'hF7: k = {RM8_ILY, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // SBC [d],y 14
      8'hF8: k = {RM8_IMP, RM8_C_NO, RM8_O_FLG, RM8_R_S, RM8_R_X, RM8_W_8, 1'b0, 1'b0};   // SED i 19a
      8'hF9: k = {RM8_ABY, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b1};   // SBC a,y 7
      8'hFA: k = {RM8_PUL, RM8_C_NO, RM8_O_LD, RM8_R_X, RM8_R_A, RM8_W_X, 1'b0, 1'b0};   // PLX s 22b
      8'hFB: k = {RM8_IMP, RM8_C_NO, RM8_O_XCE, RM8_R_A, RM8_R_A, RM8_W_8, 1'b0, 1'b0};   // XCE i 19a
      8'hFC: k = {RM8_JSX, RM8_C_NO, RM8_O_NOP, RM8_R_A, RM8_R_A, RM8_W_8, 1'b1, 1'b0};   // JSR (a,x) 2b
      8'hFD: k = {RM8_ABX, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // SBC a,x 6a
      8'hFE: k = {RM8_ABX, RM8_C_RMW, RM8_O_INC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // INC a,x 6b
      8'hFF: k = {RM8_ALX, RM8_C_RD, RM8_O_SBC, RM8_R_A, RM8_R_A, RM8_W_M, 1'b0, 1'b0};   // SBC al,x 5
      default: k = '0;
    endcase
  end
endmodule

// rm6502_dce02 -- 65CE02: row per opcode (docs/data/65ce02_opcode.tsv, classes of
// docs/05-65ce02-4510.md §5). Generated by gen_dce02.py; the row is written into a vector and
// then converted to the type.
module rm6502_dce02 (
  input  logic [7:0]                opc,
  output rm6502_pkg::rmce_row_t     row
);
  import rm6502_pkg::*;
  logic [$bits(rmce_row_t)-1:0] k;
  always_comb begin
    case (opc)
      8'h00: k = {RMC_BRK, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BRK IMPL
      8'h01: k = {RMC_IX, RMC_O_ORA, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ORA (BP,X)
      8'h02: k = {RMC_IMP2, RMC_O_FLG, 3'd4, 3'd0, RMC_I_NO, 1'b0};   // CLE IMPL
      8'h03: k = {RMC_IMP2, RMC_O_FLG, 3'd4, 3'd1, RMC_I_NO, 1'b0};   // SEE IMPL
      8'h04: k = {RMC_BPM, RMC_O_TSB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // TSB BP
      8'h05: k = {RMC_BP, RMC_O_ORA, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ORA BP
      8'h06: k = {RMC_BPM, RMC_O_ASL, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ASL BP
      8'h07: k = {RMC_BPM, RMC_O_RMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // RMB0 BP
      8'h08: k = {RMC_PSH, RMC_O_NOP, RMC_R_P, RMC_R_A, RMC_I_NO, 1'b0};   // PHP IMPL
      8'h09: k = {RMC_IMM, RMC_O_ORA, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ORA IMM
      8'h0A: k = {RMC_IMP1, RMC_O_ASL, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ASL ACC
      8'h0B: k = {RMC_IMP1, RMC_O_TR, RMC_R_SH, RMC_R_Y, RMC_I_NO, 1'b0};   // TSY IMPL
      8'h0C: k = {RMC_ABM, RMC_O_TSB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // TSB ABS
      8'h0D: k = {RMC_AB, RMC_O_ORA, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ORA ABS
      8'h0E: k = {RMC_ABM, RMC_O_ASL, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ASL ABS
      8'h0F: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBR0 BPREL
      8'h10: k = {RMC_REL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BPL REL
      8'h11: k = {RMC_IY, RMC_O_ORA, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // ORA (BP),Y
      8'h12: k = {RMC_IY, RMC_O_ORA, RMC_R_A, RMC_R_A, RMC_I_Z, 1'b0};   // ORA (BP),Z
      8'h13: k = {RMC_WREL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BPL WREL
      8'h14: k = {RMC_BPM, RMC_O_TRB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // TRB BP
      8'h15: k = {RMC_BP, RMC_O_ORA, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ORA BP,X
      8'h16: k = {RMC_BPM, RMC_O_ASL, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ASL BP,X
      8'h17: k = {RMC_BPM, RMC_O_RMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // RMB1 BP
      8'h18: k = {RMC_IMP1, RMC_O_FLG, 3'd0, 3'd0, RMC_I_NO, 1'b0};   // CLC IMPL
      8'h19: k = {RMC_AB, RMC_O_ORA, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // ORA ABS,Y
      8'h1A: k = {RMC_IMP1, RMC_O_INC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // INC ACC
      8'h1B: k = {RMC_IMP1, RMC_O_INC, RMC_R_Z, RMC_R_Z, RMC_I_NO, 1'b0};   // INZ IMPL
      8'h1C: k = {RMC_ABM, RMC_O_TRB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // TRB ABS
      8'h1D: k = {RMC_AB, RMC_O_ORA, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ORA ABS,X
      8'h1E: k = {RMC_ABM, RMC_O_ASL, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ASL ABS,X
      8'h1F: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBR1 BPREL
      8'h20: k = {RMC_JSR, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // JSR ABS
      8'h21: k = {RMC_IX, RMC_O_AND, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // AND (BP,X)
      8'h22: k = {RMC_JSI, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // JSR (ABS)
      8'h23: k = {RMC_JSI, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // JSR (ABS,X)
      8'h24: k = {RMC_BPB, RMC_O_BIT, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BIT BP
      8'h25: k = {RMC_BP, RMC_O_AND, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // AND BP
      8'h26: k = {RMC_BPM, RMC_O_ROL, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ROL BP
      8'h27: k = {RMC_BPM, RMC_O_RMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // RMB2 BP
      8'h28: k = {RMC_PUL, RMC_O_PLP, RMC_R_A, RMC_R_P, RMC_I_NO, 1'b0};   // PLP IMPL
      8'h29: k = {RMC_IMM, RMC_O_AND, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // AND IMM
      8'h2A: k = {RMC_IMP1, RMC_O_ROL, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ROL ACC
      8'h2B: k = {RMC_IMP1, RMC_O_TR, RMC_R_Y, RMC_R_SH, RMC_I_NO, 1'b0};   // TYS IMPL
      8'h2C: k = {RMC_ABB, RMC_O_BIT, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BIT ABS
      8'h2D: k = {RMC_AB, RMC_O_AND, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // AND ABS
      8'h2E: k = {RMC_ABM, RMC_O_ROL, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ROL ABS
      8'h2F: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBR2 BPREL
      8'h30: k = {RMC_REL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BMI REL
      8'h31: k = {RMC_IY, RMC_O_AND, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // AND (BP),Y
      8'h32: k = {RMC_IY, RMC_O_AND, RMC_R_A, RMC_R_A, RMC_I_Z, 1'b0};   // AND (BP),Z
      8'h33: k = {RMC_WREL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BMI WREL
      8'h34: k = {RMC_BPB, RMC_O_BIT, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // BIT BP,X
      8'h35: k = {RMC_BP, RMC_O_AND, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // AND BP,X
      8'h36: k = {RMC_BPM, RMC_O_ROL, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ROL BP,X
      8'h37: k = {RMC_BPM, RMC_O_RMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // RMB3 BP
      8'h38: k = {RMC_IMP1, RMC_O_FLG, 3'd0, 3'd1, RMC_I_NO, 1'b0};   // SEC IMPL
      8'h39: k = {RMC_AB, RMC_O_AND, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // AND ABS,Y
      8'h3A: k = {RMC_IMP1, RMC_O_DEC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // DEC ACC
      8'h3B: k = {RMC_IMP1, RMC_O_DEC, RMC_R_Z, RMC_R_Z, RMC_I_NO, 1'b0};   // DEZ IMPL
      8'h3C: k = {RMC_ABB, RMC_O_BIT, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // BIT ABS,X
      8'h3D: k = {RMC_AB, RMC_O_AND, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // AND ABS,X
      8'h3E: k = {RMC_ABM, RMC_O_ROL, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ROL ABS,X
      8'h3F: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBR3 BPREL
      8'h40: k = {RMC_RTI, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // RTI IMPL
      8'h41: k = {RMC_IX, RMC_O_EOR, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // EOR (BP,X)
      8'h42: k = {RMC_IMP2, RMC_O_NEG, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // NEG ACC
      8'h43: k = {RMC_IMP2, RMC_O_ASR, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ASR ACC
      8'h44: k = {RMC_BPM, RMC_O_ASR, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ASR BP
      8'h45: k = {RMC_BP, RMC_O_EOR, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // EOR BP
      8'h46: k = {RMC_BPM, RMC_O_LSR, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // LSR BP
      8'h47: k = {RMC_BPM, RMC_O_RMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // RMB4 BP
      8'h48: k = {RMC_PSH, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // PHA IMPL
      8'h49: k = {RMC_IMM, RMC_O_EOR, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // EOR IMM
      8'h4A: k = {RMC_IMP1, RMC_O_LSR, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // LSR ACC
      8'h4B: k = {RMC_IMP1, RMC_O_TR, RMC_R_A, RMC_R_Z, RMC_I_NO, 1'b0};   // TAZ IMPL
      8'h4C: k = {RMC_JMP, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // JMP ABS
      8'h4D: k = {RMC_AB, RMC_O_EOR, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // EOR ABS
      8'h4E: k = {RMC_ABM, RMC_O_LSR, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // LSR ABS
      8'h4F: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBR4 BPREL
      8'h50: k = {RMC_REL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BVC REL
      8'h51: k = {RMC_IY, RMC_O_EOR, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // EOR (BP),Y
      8'h52: k = {RMC_IY, RMC_O_EOR, RMC_R_A, RMC_R_A, RMC_I_Z, 1'b0};   // EOR (BP),Z
      8'h53: k = {RMC_WREL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BVC WREL
      8'h54: k = {RMC_BPM, RMC_O_ASR, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ASR BP,X
      8'h55: k = {RMC_BP, RMC_O_EOR, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // EOR BP,X
      8'h56: k = {RMC_BPM, RMC_O_LSR, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // LSR BP,X
      8'h57: k = {RMC_BPM, RMC_O_RMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // RMB5 BP
      8'h58: k = {RMC_IMP2, RMC_O_FLG, 3'd2, 3'd0, RMC_I_NO, 1'b0};   // CLI IMPL
      8'h59: k = {RMC_AB, RMC_O_EOR, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // EOR ABS,Y
      8'h5A: k = {RMC_PSH, RMC_O_NOP, RMC_R_Y, RMC_R_A, RMC_I_NO, 1'b0};   // PHY IMPL
      8'h5B: k = {RMC_IMP1, RMC_O_TR, RMC_R_A, RMC_R_B, RMC_I_NO, 1'b0};   // TAB IMPL
      8'h5C: k = {RMC_AUG, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // AUG IMPL
      8'h5D: k = {RMC_AB, RMC_O_EOR, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // EOR ABS,X
      8'h5E: k = {RMC_ABM, RMC_O_LSR, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // LSR ABS,X
      8'h5F: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBR5 BPREL
      8'h60: k = {RMC_RTS, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // RTS IMPL
      8'h61: k = {RMC_IX, RMC_O_ADC, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ADC (BP,X)
      8'h62: k = {RMC_RTN, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // RTN IMM
      8'h63: k = {RMC_BSR, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BSR WREL
      8'h64: k = {RMC_BP, RMC_O_ST, RMC_R_Z, RMC_R_A, RMC_I_NO, 1'b1};   // STZ BP
      8'h65: k = {RMC_BP, RMC_O_ADC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ADC BP
      8'h66: k = {RMC_BPM, RMC_O_ROR, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ROR BP
      8'h67: k = {RMC_BPM, RMC_O_RMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // RMB6 BP
      8'h68: k = {RMC_PUL, RMC_O_LD, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // PLA IMPL
      8'h69: k = {RMC_IMM, RMC_O_ADC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ADC IMM
      8'h6A: k = {RMC_IMP1, RMC_O_ROR, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ROR ACC
      8'h6B: k = {RMC_IMP1, RMC_O_TR, RMC_R_Z, RMC_R_A, RMC_I_NO, 1'b0};   // TZA IMPL
      8'h6C: k = {RMC_JMI, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // JMP (ABS)
      8'h6D: k = {RMC_AB, RMC_O_ADC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ADC ABS
      8'h6E: k = {RMC_ABM, RMC_O_ROR, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ROR ABS
      8'h6F: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBR6 BPREL
      8'h70: k = {RMC_REL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BVS REL
      8'h71: k = {RMC_IY, RMC_O_ADC, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // ADC (BP),Y
      8'h72: k = {RMC_IY, RMC_O_ADC, RMC_R_A, RMC_R_A, RMC_I_Z, 1'b0};   // ADC (BP),Z
      8'h73: k = {RMC_WREL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BVS WREL
      8'h74: k = {RMC_BP, RMC_O_ST, RMC_R_Z, RMC_R_A, RMC_I_X, 1'b1};   // STZ BP,X
      8'h75: k = {RMC_BP, RMC_O_ADC, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ADC BP,X
      8'h76: k = {RMC_BPM, RMC_O_ROR, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ROR BP,X
      8'h77: k = {RMC_BPM, RMC_O_RMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // RMB7 BP
      8'h78: k = {RMC_IMP2, RMC_O_FLG, 3'd2, 3'd1, RMC_I_NO, 1'b0};   // SEI IMPL
      8'h79: k = {RMC_AB, RMC_O_ADC, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // ADC ABS,Y
      8'h7A: k = {RMC_PUL, RMC_O_LD, RMC_R_A, RMC_R_Y, RMC_I_NO, 1'b0};   // PLY IMPL
      8'h7B: k = {RMC_IMP1, RMC_O_TR, RMC_R_B, RMC_R_A, RMC_I_NO, 1'b0};   // TBA IMPL
      8'h7C: k = {RMC_JMI, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // JMP (ABS,X)
      8'h7D: k = {RMC_AB, RMC_O_ADC, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ADC ABS,X
      8'h7E: k = {RMC_ABM, RMC_O_ROR, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // ROR ABS,X
      8'h7F: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBR7 BPREL
      8'h80: k = {RMC_REL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BRU REL
      8'h81: k = {RMC_IX, RMC_O_ST, RMC_R_A, RMC_R_A, RMC_I_X, 1'b1};   // STA (BP,X)
      8'h82: k = {RMC_SY, RMC_O_ST, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b1};   // STA (D,SP),Y
      8'h83: k = {RMC_WREL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BRU WREL
      8'h84: k = {RMC_BP, RMC_O_ST, RMC_R_Y, RMC_R_A, RMC_I_NO, 1'b1};   // STY BP
      8'h85: k = {RMC_BP, RMC_O_ST, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b1};   // STA BP
      8'h86: k = {RMC_BP, RMC_O_ST, RMC_R_X, RMC_R_A, RMC_I_NO, 1'b1};   // STX BP
      8'h87: k = {RMC_BPM, RMC_O_SMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // SMB0 BP
      8'h88: k = {RMC_IMP1, RMC_O_DEC, RMC_R_Y, RMC_R_Y, RMC_I_NO, 1'b0};   // DEY IMPL
      8'h89: k = {RMC_IMM, RMC_O_BIT, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BIT IMM
      8'h8A: k = {RMC_IMP1, RMC_O_TR, RMC_R_X, RMC_R_A, RMC_I_NO, 1'b0};   // TXA IMPL
      8'h8B: k = {RMC_AB, RMC_O_ST, RMC_R_Y, RMC_R_A, RMC_I_X, 1'b1};   // STY ABS,X
      8'h8C: k = {RMC_AB, RMC_O_ST, RMC_R_Y, RMC_R_A, RMC_I_NO, 1'b1};   // STY ABS
      8'h8D: k = {RMC_AB, RMC_O_ST, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b1};   // STA ABS
      8'h8E: k = {RMC_AB, RMC_O_ST, RMC_R_X, RMC_R_A, RMC_I_NO, 1'b1};   // STX ABS
      8'h8F: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBS0 BPREL
      8'h90: k = {RMC_REL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BCC REL
      8'h91: k = {RMC_IY, RMC_O_ST, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b1};   // STA (BP),Y
      8'h92: k = {RMC_IY, RMC_O_ST, RMC_R_A, RMC_R_A, RMC_I_Z, 1'b1};   // STA (BP),Z
      8'h93: k = {RMC_WREL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BCC WREL
      8'h94: k = {RMC_BP, RMC_O_ST, RMC_R_Y, RMC_R_A, RMC_I_X, 1'b1};   // STY BP,X
      8'h95: k = {RMC_BP, RMC_O_ST, RMC_R_A, RMC_R_A, RMC_I_X, 1'b1};   // STA BP,X
      8'h96: k = {RMC_BP, RMC_O_ST, RMC_R_X, RMC_R_A, RMC_I_Y, 1'b1};   // STX BP,Y
      8'h97: k = {RMC_BPM, RMC_O_SMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // SMB1 BP
      8'h98: k = {RMC_IMP1, RMC_O_TR, RMC_R_Y, RMC_R_A, RMC_I_NO, 1'b0};   // TYA IMPL
      8'h99: k = {RMC_AB, RMC_O_ST, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b1};   // STA ABS,Y
      8'h9A: k = {RMC_IMP1, RMC_O_TR, RMC_R_X, RMC_R_SL, RMC_I_NO, 1'b0};   // TXS IMPL
      8'h9B: k = {RMC_AB, RMC_O_ST, RMC_R_X, RMC_R_A, RMC_I_Y, 1'b1};   // STX ABS,Y
      8'h9C: k = {RMC_AB, RMC_O_ST, RMC_R_Z, RMC_R_A, RMC_I_NO, 1'b1};   // STZ ABS
      8'h9D: k = {RMC_AB, RMC_O_ST, RMC_R_A, RMC_R_A, RMC_I_X, 1'b1};   // STA ABS,X
      8'h9E: k = {RMC_AB, RMC_O_ST, RMC_R_Z, RMC_R_A, RMC_I_X, 1'b1};   // STZ ABS,X
      8'h9F: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBS1 BPREL
      8'hA0: k = {RMC_IMM, RMC_O_LD, RMC_R_A, RMC_R_Y, RMC_I_NO, 1'b0};   // LDY IMM
      8'hA1: k = {RMC_IX, RMC_O_LD, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // LDA (BP,X)
      8'hA2: k = {RMC_IMM, RMC_O_LD, RMC_R_A, RMC_R_X, RMC_I_NO, 1'b0};   // LDX IMM
      8'hA3: k = {RMC_IMM, RMC_O_LD, RMC_R_A, RMC_R_Z, RMC_I_NO, 1'b0};   // LDZ IMM
      8'hA4: k = {RMC_BP, RMC_O_LD, RMC_R_A, RMC_R_Y, RMC_I_NO, 1'b0};   // LDY BP
      8'hA5: k = {RMC_BP, RMC_O_LD, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // LDA BP
      8'hA6: k = {RMC_BP, RMC_O_LD, RMC_R_A, RMC_R_X, RMC_I_NO, 1'b0};   // LDX BP
      8'hA7: k = {RMC_BPM, RMC_O_SMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // SMB2 BP
      8'hA8: k = {RMC_IMP1, RMC_O_TR, RMC_R_A, RMC_R_Y, RMC_I_NO, 1'b0};   // TAY IMPL
      8'hA9: k = {RMC_IMM, RMC_O_LD, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // LDA IMM
      8'hAA: k = {RMC_IMP1, RMC_O_TR, RMC_R_A, RMC_R_X, RMC_I_NO, 1'b0};   // TAX IMPL
      8'hAB: k = {RMC_AB, RMC_O_LD, RMC_R_A, RMC_R_Z, RMC_I_NO, 1'b0};   // LDZ ABS
      8'hAC: k = {RMC_AB, RMC_O_LD, RMC_R_A, RMC_R_Y, RMC_I_NO, 1'b0};   // LDY ABS
      8'hAD: k = {RMC_AB, RMC_O_LD, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // LDA ABS
      8'hAE: k = {RMC_AB, RMC_O_LD, RMC_R_A, RMC_R_X, RMC_I_NO, 1'b0};   // LDX ABS
      8'hAF: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBS2 BPREL
      8'hB0: k = {RMC_REL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BCS REL
      8'hB1: k = {RMC_IY, RMC_O_LD, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // LDA (BP),Y
      8'hB2: k = {RMC_IY, RMC_O_LD, RMC_R_A, RMC_R_A, RMC_I_Z, 1'b0};   // LDA (BP),Z
      8'hB3: k = {RMC_WREL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BCS WREL
      8'hB4: k = {RMC_BP, RMC_O_LD, RMC_R_A, RMC_R_Y, RMC_I_X, 1'b0};   // LDY BP,X
      8'hB5: k = {RMC_BP, RMC_O_LD, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // LDA BP,X
      8'hB6: k = {RMC_BP, RMC_O_LD, RMC_R_A, RMC_R_X, RMC_I_Y, 1'b0};   // LDX BP,Y
      8'hB7: k = {RMC_BPM, RMC_O_SMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // SMB3 BP
      8'hB8: k = {RMC_IMP1, RMC_O_FLG, 3'd5, 3'd0, RMC_I_NO, 1'b0};   // CLV IMPL
      8'hB9: k = {RMC_AB, RMC_O_LD, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // LDA ABS,Y
      8'hBA: k = {RMC_IMP1, RMC_O_TR, RMC_R_SL, RMC_R_X, RMC_I_NO, 1'b0};   // TSX IMPL
      8'hBB: k = {RMC_AB, RMC_O_LD, RMC_R_A, RMC_R_Z, RMC_I_X, 1'b0};   // LDZ ABS,X
      8'hBC: k = {RMC_AB, RMC_O_LD, RMC_R_A, RMC_R_Y, RMC_I_X, 1'b0};   // LDY ABS,X
      8'hBD: k = {RMC_AB, RMC_O_LD, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // LDA ABS,X
      8'hBE: k = {RMC_AB, RMC_O_LD, RMC_R_A, RMC_R_X, RMC_I_Y, 1'b0};   // LDX ABS,Y
      8'hBF: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBS3 BPREL
      8'hC0: k = {RMC_IMM, RMC_O_CMP, RMC_R_Y, RMC_R_A, RMC_I_NO, 1'b0};   // CPY IMM
      8'hC1: k = {RMC_IX, RMC_O_CMP, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // CMP (BP,X)
      8'hC2: k = {RMC_IMM, RMC_O_CMP, RMC_R_Z, RMC_R_A, RMC_I_NO, 1'b0};   // CPZ IMM
      8'hC3: k = {RMC_WBP, RMC_O_DEW, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // DEW BP
      8'hC4: k = {RMC_BP, RMC_O_CMP, RMC_R_Y, RMC_R_A, RMC_I_NO, 1'b0};   // CPY BP
      8'hC5: k = {RMC_BP, RMC_O_CMP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // CMP BP
      8'hC6: k = {RMC_BPM, RMC_O_DEC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // DEC BP
      8'hC7: k = {RMC_BPM, RMC_O_SMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // SMB4 BP
      8'hC8: k = {RMC_IMP1, RMC_O_INC, RMC_R_Y, RMC_R_Y, RMC_I_NO, 1'b0};   // INY IMPL
      8'hC9: k = {RMC_IMM, RMC_O_CMP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // CMP IMM
      8'hCA: k = {RMC_IMP1, RMC_O_DEC, RMC_R_X, RMC_R_X, RMC_I_NO, 1'b0};   // DEX IMPL
      8'hCB: k = {RMC_WAB, RMC_O_ASW, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ASW ABS
      8'hCC: k = {RMC_AB, RMC_O_CMP, RMC_R_Y, RMC_R_A, RMC_I_NO, 1'b0};   // CPY ABS
      8'hCD: k = {RMC_AB, RMC_O_CMP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // CMP ABS
      8'hCE: k = {RMC_ABM, RMC_O_DEC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // DEC ABS
      8'hCF: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBS4 BPREL
      8'hD0: k = {RMC_REL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BNE REL
      8'hD1: k = {RMC_IY, RMC_O_CMP, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // CMP (BP),Y
      8'hD2: k = {RMC_IY, RMC_O_CMP, RMC_R_A, RMC_R_A, RMC_I_Z, 1'b0};   // CMP (BP),Z
      8'hD3: k = {RMC_WREL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BNE WREL
      8'hD4: k = {RMC_BP, RMC_O_CMP, RMC_R_Z, RMC_R_A, RMC_I_NO, 1'b0};   // CPZ BP
      8'hD5: k = {RMC_BP, RMC_O_CMP, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // CMP BP,X
      8'hD6: k = {RMC_BPM, RMC_O_DEC, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // DEC BP,X
      8'hD7: k = {RMC_BPM, RMC_O_SMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // SMB5 BP
      8'hD8: k = {RMC_IMP1, RMC_O_FLG, 3'd3, 3'd0, RMC_I_NO, 1'b0};   // CLD IMPL
      8'hD9: k = {RMC_AB, RMC_O_CMP, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // CMP ABS,Y
      8'hDA: k = {RMC_PSH, RMC_O_NOP, RMC_R_X, RMC_R_A, RMC_I_NO, 1'b0};   // PHX IMPL
      8'hDB: k = {RMC_PSH, RMC_O_NOP, RMC_R_Z, RMC_R_A, RMC_I_NO, 1'b0};   // PHZ IMPL
      8'hDC: k = {RMC_AB, RMC_O_CMP, RMC_R_Z, RMC_R_A, RMC_I_NO, 1'b0};   // CPZ ABS
      8'hDD: k = {RMC_AB, RMC_O_CMP, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // CMP ABS,X
      8'hDE: k = {RMC_ABM, RMC_O_DEC, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // DEC ABS,X
      8'hDF: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBS5 BPREL
      8'hE0: k = {RMC_IMM, RMC_O_CMP, RMC_R_X, RMC_R_A, RMC_I_NO, 1'b0};   // CPX IMM
      8'hE1: k = {RMC_IX, RMC_O_SBC, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // SBC (BP,X)
      8'hE2: k = {RMC_SY, RMC_O_LD, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // LDA (D,SP),Y
      8'hE3: k = {RMC_WBP, RMC_O_INW, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // INW BP
      8'hE4: k = {RMC_BP, RMC_O_CMP, RMC_R_X, RMC_R_A, RMC_I_NO, 1'b0};   // CPX BP
      8'hE5: k = {RMC_BP, RMC_O_SBC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // SBC BP
      8'hE6: k = {RMC_BPM, RMC_O_INC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // INC BP
      8'hE7: k = {RMC_BPM, RMC_O_SMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // SMB6 BP
      8'hE8: k = {RMC_IMP1, RMC_O_INC, RMC_R_X, RMC_R_X, RMC_I_NO, 1'b0};   // INX IMPL
      8'hE9: k = {RMC_IMM, RMC_O_SBC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // SBC IMM
      8'hEA: k = {RMC_IMP1, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // NOP IMPL
      8'hEB: k = {RMC_WAB, RMC_O_ROW, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // ROW ABS
      8'hEC: k = {RMC_AB, RMC_O_CMP, RMC_R_X, RMC_R_A, RMC_I_NO, 1'b0};   // CPX ABS
      8'hED: k = {RMC_AB, RMC_O_SBC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // SBC ABS
      8'hEE: k = {RMC_ABM, RMC_O_INC, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // INC ABS
      8'hEF: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBS6 BPREL
      8'hF0: k = {RMC_REL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BEQ REL
      8'hF1: k = {RMC_IY, RMC_O_SBC, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // SBC (BP),Y
      8'hF2: k = {RMC_IY, RMC_O_SBC, RMC_R_A, RMC_R_A, RMC_I_Z, 1'b0};   // SBC (BP),Z
      8'hF3: k = {RMC_WREL, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BEQ WREL
      8'hF4: k = {RMC_PWI, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // PHW IMMW
      8'hF5: k = {RMC_BP, RMC_O_SBC, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // SBC BP,X
      8'hF6: k = {RMC_BPM, RMC_O_INC, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // INC BP,X
      8'hF7: k = {RMC_BPM, RMC_O_SMB, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // SMB7 BP
      8'hF8: k = {RMC_IMP1, RMC_O_FLG, 3'd3, 3'd1, RMC_I_NO, 1'b0};   // SED IMPL
      8'hF9: k = {RMC_AB, RMC_O_SBC, RMC_R_A, RMC_R_A, RMC_I_Y, 1'b0};   // SBC ABS,Y
      8'hFA: k = {RMC_PUL, RMC_O_LD, RMC_R_A, RMC_R_X, RMC_I_NO, 1'b0};   // PLX IMPL
      8'hFB: k = {RMC_PUL, RMC_O_LD, RMC_R_A, RMC_R_Z, RMC_I_NO, 1'b0};   // PLZ IMPL
      8'hFC: k = {RMC_PWA, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // PHW ABSW
      8'hFD: k = {RMC_AB, RMC_O_SBC, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // SBC ABS,X
      8'hFE: k = {RMC_ABM, RMC_O_INC, RMC_R_A, RMC_R_A, RMC_I_X, 1'b0};   // INC ABS,X
      8'hFF: k = {RMC_BB, RMC_O_NOP, RMC_R_A, RMC_R_A, RMC_I_NO, 1'b0};   // BBS7 BPREL
      default: k = '0;
    endcase
  end
  assign row = rmce_row_t'(k);
endmodule


// rm6502_maptr -- 4510: address translation through the mapper (docs/05-65ce02-4510.md §7, M3).
// Block = A15-A13, low region 0-3 (offset LOWER = X[3:0], A), high 4-7 (offset UPPER = Z[3:0], Y);
// MAP BLK: X[7:4] = blocks 3-0, Z[7:4] = blocks 7-4. Mapped: [19:8] = {0000, A15-A8} + offset
// modulo 2^12; unmapped: {0000, A15-A8}.
module rm6502_maptr (
  input  logic [7:0]  ah,     // A15-A8
  input  logic [7:0]  ma,
  input  logic [7:0]  mx,
  input  logic [7:0]  my,
  input  logic [7:0]  mz,
  output logic [11:0] ph,     // physical address, bits 19-8
  output logic        mp      // mapped block
);
  logic [11:0] off;
  assign mp  = ah[7] ? mz[{1'b1, ah[6:5]}] : mx[{1'b1, ah[6:5]}];
  assign off = ah[7] ? {mz[3:0], my} : {mx[3:0], ma};
  assign ph  = mp ? ({4'h0, ah} + off) : {4'h0, ah};
endmodule
