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

// rm6502_pkg -- types, parameters and decode format of the 6502 family.
// Sources: docs/ of this project; each section cites its own.

package rm6502_pkg;

  // ---------------------------------------------------------------------------
  // 1. Silicon parameters (docs/06-integration.md §2). A variant name is just a
  //    bundle of bits: no variant is hardwired elsewhere.
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic       decimal;    // 0: ADC and SBC always binary
    logic       has_ror;    // 0: chip before June 1976
    logic [3:0] port;       // 6510 I/O port: 0, 6 or 8 lines
    logic [7:0] ane_magic;  // ANE constant (8B)
    logic [7:0] lxa_magic;  // LXA constant (AB)
  } rm6502_cfg_t;

  // Public constants: used by whoever instantiates the chip, not by the package itself.
  /* verilator lint_off UNUSEDPARAM */
  localparam rm6502_cfg_t RM6502_CFG_6502 =
    '{decimal: 1'b1, has_ror: 1'b1, port: 4'd0, ane_magic: 8'hEE, lxa_magic: 8'hEE};

  localparam rm6502_cfg_t RM6502_CFG_2A03 =
    '{decimal: 1'b0, has_ror: 1'b1, port: 4'd0, ane_magic: 8'hEE, lxa_magic: 8'hEE};
  /* verilator lint_on UNUSEDPARAM */

  // ---------------------------------------------------------------------------
  // 2. Core state and savestate (docs/06-integration.md §3). Every flip-flop is a field of
  //    rm6502_ss_t: ss_dout is this struct, ss_load reloads it.
  // ---------------------------------------------------------------------------

  /* verilator lint_off UNUSEDPARAM */
  /* verilator lint_off UNUSEDSIGNAL */
  // Microstates: one for each bus cycle type of docs/01-nmos.md.
  // 000xx = cycles on the PC; 01001-01111 = write cycles.
  localparam logic [4:0] RM_ST_T0   = 5'd0;   // opcode, SYNC
  localparam logic [4:0] RM_ST_T1   = 5'd1;   // byte after the opcode
  localparam logic [4:0] RM_ST_ABH  = 5'd2;   // high byte of the absolute address
  localparam logic [4:0] RM_ST_RTSX = 5'd3;   // RTS: PC read and discarded
  localparam logic [4:0] RM_ST_ZPI  = 5'd4;   // indexed zero page: base read and discarded
  localparam logic [4:0] RM_ST_PTL  = 5'd5;   // pointer, low byte
  localparam logic [4:0] RM_ST_PTH  = 5'd6;   // pointer, high byte
  localparam logic [4:0] RM_ST_FIX  = 5'd7;   // indexed, high byte without carry
  localparam logic [4:0] RM_ST_EA   = 5'd8;   // read at the effective address
  localparam logic [4:0] RM_ST_WO   = 5'd9;   // write of the data read
  localparam logic [4:0] RM_ST_WN   = 5'd10;  // write of the new data
  localparam logic [4:0] RM_ST_WR   = 5'd11;  // write
  localparam logic [4:0] RM_ST_PSH  = 5'd12;  // PHA
  localparam logic [4:0] RM_ST_PW   = 5'd13;  // P on the stack (PHP, BRK, interrupts)
  localparam logic [4:0] RM_ST_PCHW = 5'd14;  // PCH on the stack
  localparam logic [4:0] RM_ST_PCLW = 5'd15;  // PCL on the stack
  localparam logic [4:0] RM_ST_SD   = 5'd16;  // stack read and discarded
  localparam logic [4:0] RM_ST_PL   = 5'd17;  // A or P from the stack
  localparam logic [4:0] RM_ST_PLL  = 5'd18;  // PCL from the stack
  localparam logic [4:0] RM_ST_PLH  = 5'd19;  // PCH from the stack
  localparam logic [4:0] RM_ST_VL   = 5'd20;  // vector, low byte
  localparam logic [4:0] RM_ST_VH   = 5'd21;  // vector, high byte
  localparam logic [4:0] RM_ST_JSRH = 5'd22;  // JSR: high byte of the target
  localparam logic [4:0] RM_ST_R0   = 5'd23;  // RES: cycle before the sequence
  localparam logic [4:0] RM_ST_BR2  = 5'd24;  // branch taken
  localparam logic [4:0] RM_ST_BR3  = 5'd25;  // branch taken to another page
  localparam logic [4:0] RM_ST_J2   = 5'd26;  // jam: FFFF
  localparam logic [4:0] RM_ST_J3   = 5'd27;  // jam: FFFE
  localparam logic [4:0] RM_ST_J4   = 5'd28;  // jam: FFFE
  localparam logic [4:0] RM_ST_J5   = 5'd29;  // jam: FFFF until reset

  // 65C02 (docs/02-cmos.md): own microstates, on the NMOS jam codes and on two free ones.
  localparam logic [4:0] RM_ST_PTX  = 5'd26;  // JMP (ind): pointer in the wrong page
  localparam logic [4:0] RM_ST_DX   = 5'd27;  // decimal ADC, SBC: extra cycle; last cycle of 5C, DC, FC
  localparam logic [4:0] RM_ST_BBO  = 5'd28;  // BBR, BBS: offset
  localparam logic [4:0] RM_ST_WAI  = 5'd29;  // WAI waiting, STP stopped
  localparam logic [4:0] RM_ST_LN1  = 5'd30;  // 5C: extra cycles
  localparam logic [4:0] RM_ST_LN2  = 5'd31;

  // HuC6280: states with sx = 1 (rm6502_ssh_t), docs/03-huc6280.md §7
  localparam logic [4:0] RM_HX_TB   = 5'd0;   // TST: address byte after the immediate
  localparam logic [4:0] RM_HX_TMI  = 5'd1;   // T = 1: internal cycle
  localparam logic [4:0] RM_HX_TMR  = 5'd2;   // T = 1: read of M(X)
  localparam logic [4:0] RM_HX_TMW  = 5'd3;   // T = 1: write of M(X)
  localparam logic [4:0] RM_HX_TP1  = 5'd4;   // transfer: Y, A, X on the stack
  localparam logic [4:0] RM_HX_TP2  = 5'd5;
  localparam logic [4:0] RM_HX_TP3  = 5'd6;
  localparam logic [4:0] RM_HX_TR1  = 5'd7;   // source, destination, length
  localparam logic [4:0] RM_HX_TR6  = 5'd12;
  localparam logic [4:0] RM_HX_XR   = 5'd13;  // one byte: read
  localparam logic [4:0] RM_HX_XI   = 5'd14;
  localparam logic [4:0] RM_HX_XW   = 5'd15;  // one byte: write
  localparam logic [4:0] RM_HX_XI2  = 5'd16;
  localparam logic [4:0] RM_HX_RS1  = 5'd17;  // X, A, Y from the stack
  localparam logic [4:0] RM_HX_RS3  = 5'd19;

  // ALU commands for the current cycle, prepared in the previous cycle
  typedef struct packed {
    logic [1:0] l;     // logic 10 = AND, 01 = OR, 11 = EOR, 00 = RB; sum {use M, invert}
    logic [1:0] d;     // output 0 = logic, 1 = left, 2 = right, 3 = sum
    logic       k;     // sum: carry in at 1; shift: C shifts in
    logic [3:0] wr;    // writes {S, Y, X, A}
    logic [5:0] fl;    // touches {N, V, D, I, Z, C}
    logic [1:0] src;   // flags 00 = result, 01 = BIT, 10 = constant, 11 = status byte in M
    logic       set;   // value of the constant
  } rm6502_exec_t;

  typedef struct packed {
    logic [7:0]   a;
    logic [7:0]   x;
    logic [7:0]   y;
    logic [7:0]   s;
    logic [15:0]  pc;
    logic [5:0]   p;      // {N, V, D, I, Z, C}
    logic [7:0]   ir;
    logic [7:0]   m;      // data read, data to write, ALU operand
    logic [7:0]   rb;     // other ALU operand
    logic [15:0]  addr;
    logic [4:0]   st;
    logic         rw;
    logic         sync;
    logic         cy;     // carry of the index sum
    logic         intr;   // hardware interrupt sequence (or already decided, in branches)
    logic         res;    // RES sequence
    logic         nmi_l;  // NMI at the previous sample
    logic         nmi_p;  // NMI to be serviced
    logic         irq_s;  // IRQ at the previous sample
    logic         so_l;   // S.O. at the previous sample
    rm6502_exec_t q;
  } rm6502_ss_t;

  // HuC6280: extra state, appended to rm6502_ss_t (only with HUC = 1)
  typedef struct packed {
    logic [63:0] mpr;      // MPR7 ... MPR0
    logic        sx;       // RM_HX_* states
    logic [2:0]  hw;       // internal cycles still to do (table and VDC wait)
    logic        hp;       // at the end of the internal cycles the interrupt is checked
    logic [2:0]  pend;     // rw, sync, vma of the waiting cycle
    logic        vma;      // the current cycle accesses memory
    logic [2:0]  lah;      // logical address bits 15-13
    logic [4:0]  ph;       // physical address bits 20-16
    logic        t;        // T flag
    logic        tx;       // the current instruction has T = 1
    logic        hsm;      // high speed
    logic [1:0]  vsel;     // decided interrupt: 0 NMI, 1 TIMER, 2 IRQ1, 3 IRQ2
    logic [15:0] src;
    logic [15:0] dst;
    logic [15:0] blen;     // length; also the TST immediate
    logic        alt;      // TIA, TAI: alternating address
  } rm6502_ssh_t;

  localparam int unsigned RM6502_SS_DECODE = 0;
  localparam int unsigned RM6502_SS_CORE   = $bits(rm6502_ss_t);
  localparam int unsigned RM6502_SS_PORT   = 0;  // the 6510 port does not exist yet

  function automatic int unsigned rm6502_ss_bits(input logic [3:0] port);
    rm6502_ss_bits = RM6502_SS_DECODE + RM6502_SS_CORE +
                     ((port != 4'd0) ? RM6502_SS_PORT : 0);
  endfunction

  function automatic int unsigned rm6502_ss_width(input logic [3:0] port);
    rm6502_ss_width = (rm6502_ss_bits(port) == 0) ? 1 : rm6502_ss_bits(port);
  endfunction

  // With the HuC6280 (HUC = 1) the chain is rm6502_ss_t followed by rm6502_ssh_t
  function automatic int unsigned rm6502_ss_width_h(input logic [3:0] port, input logic huc);
    rm6502_ss_width_h = rm6502_ss_width(port) + (huc ? $bits(rm6502_ssh_t) : 0);
  endfunction

  // State held on the opcode read at `pc`, lines inactive. A, X, Y, S and P
  // of the previous instruction become visible at the close of that cycle.
  // p = {N, V, -, -, D, I, Z, C}.
  function automatic rm6502_ss_t rm6502_ss_boot(
    input logic [15:0] pc, input logic [7:0] a, input logic [7:0] x,
    input logic [7:0] y, input logic [7:0] s, input logic [7:0] p);
    rm6502_ss_boot       = '0;
    rm6502_ss_boot.a     = a;
    rm6502_ss_boot.x     = x;
    rm6502_ss_boot.y     = y;
    rm6502_ss_boot.s     = s;
    rm6502_ss_boot.pc    = pc;
    rm6502_ss_boot.p     = {p[7:6], p[3:0]};
    rm6502_ss_boot.ir    = 8'hEA;
    rm6502_ss_boot.addr  = pc;
    rm6502_ss_boot.st    = RM_ST_T0;
    rm6502_ss_boot.rw    = 1'b1;
    rm6502_ss_boot.sync  = 1'b1;
    rm6502_ss_boot.nmi_l = 1'b1;
    rm6502_ss_boot.so_l  = 1'b1;
    rm6502_ss_boot.q.l   = 2'b10;
  endfunction
  /* verilator lint_on UNUSEDSIGNAL */
  /* verilator lint_on UNUSEDPARAM */

  // ---------------------------------------------------------------------------
  // 3. Decode format
  // ---------------------------------------------------------------------------

  // Group (docs/01-nmos.md §7)
  typedef enum logic [1:0] {
    RM_G_DOC = 2'd0,  // documented
    RM_G_ILL = 2'd1,  // stable illegal
    RM_G_UNS = 2'd2,  // bus-dependent, unstable on silicon. HuC6280: the internal cycle
                      // given by huc6280_bus.tsv reads the PC (taken branches, 11, 61 with D=1)
    RM_G_JAM = 2'd3   // jam
  } rm6502_grp_e;

  // Class: together with the mode it sets the bus sequence (docs/01-nmos.md §4).
  // Bit 3 says that the sequence uses the stack.
  typedef enum logic [3:0] {
    RM_CL_READ   = 4'd0,   // reads the operand (immediate too)
    RM_CL_WRITE  = 4'd1,   // writes to memory
    RM_CL_RMW    = 4'd2,   // read-modify-write
    RM_CL_IMP    = 4'd3,   // two cycles, no operand
    RM_CL_BRANCH = 4'd4,
    RM_CL_JMP    = 4'd5,   // abs or ind depending on the mode
    RM_CL_JAM    = 4'd6,
    RM_CL_BB     = 4'd7,   // BBR, BBS (65C02)
    RM_CL_PUSH   = 4'd8,   // PHA, PHP
    RM_CL_PULL   = 4'd9,   // PLA, PLP
    RM_CL_JSR    = 4'd10,
    RM_CL_RTS    = 4'd11,
    RM_CL_RTI    = 4'd12,
    RM_CL_BRK    = 4'd13,
    RM_CL_WAI    = 4'd14,  // WAI, STP (65C02)
    RM_CL_NOPX   = 4'd15   // 65C02 NOP (docs/02-cmos.md §4): mode imp 1 cycle, mode abs 8, or 4 with ALU M
  } rm6502_cls_e;

  // Mode: {family, index}. Family 0 = no address, 1 = zero page,
  // 2 = absolute, 3 = indirect. Index 1 = X, 2 = Y, for families 1-3.
  // 65C02: (zp) and zp,rel on the two free codes; (abs,X) is class JMP with mode ABX.
  typedef enum logic [3:0] {
    RM_M_IMP = 4'b00_00,
    RM_M_ACC = 4'b00_01,
    RM_M_IMM = 4'b00_10,
    RM_M_REL = 4'b00_11,
    RM_M_ZP  = 4'b01_00,
    RM_M_ZPX = 4'b01_01,
    RM_M_ZPY = 4'b01_10,
    RM_M_JAM = 4'b01_11,
    RM_M_ABS = 4'b10_00,
    RM_M_ABX = 4'b10_01,
    RM_M_ABY = 4'b10_10,
    RM_M_IND = 4'b11_00,
    RM_M_IZX = 4'b11_01,
    RM_M_IZY = 4'b11_10,
    RM_M_BB  = 4'b10_11,
    RM_M_ZPI = 4'b11_11
  } rm6502_mode_e;

  // ALU. R = AND of the registers in `rd` (FF if none), M = operand.
  // Codes 0-7 are opcode bits 7..5 in the regular columns of the table.
  typedef enum logic [3:0] {
    RM_ALU_OR  = 4'd0,  // R | M
    RM_ALU_AND = 4'd1,  // R & M
    RM_ALU_EOR = 4'd2,  // R ^ M
    RM_ALU_ADC = 4'd3,  // R + M + C, decimal if D
    RM_ALU_R   = 4'd4,  // R
    RM_ALU_M   = 4'd5,  // M
    RM_ALU_CMP = 4'd6,  // R - M, always binary, C = no borrow
    RM_ALU_SBC = 4'd7,  // R + /M + C, decimal if D
    RM_ALU_MAG = 4'd8,  // X in `rd`: (A | ANE_MAGIC) & X & M; otherwise (A | LXA_MAGIC) & M (docs/01-nmos.md §7)
    RM_ALU_SH  = 4'd9,  // R & (H+1), H = high byte of the base (docs/01-nmos.md §7)
    // HuC6280, class NOPX (docs/03-huc6280.md §3): R = undefined, M = CLA/CLX/CLY, AND = transfer
    RM_ALU_TAM = 4'd10,
    RM_ALU_TMA = 4'd11,
    RM_ALU_ST  = 4'd12,  // ST0, ST1, ST2
    RM_ALU_SWP = 4'd13,  // SXY, SAX, SAY: the two registers in `rd`
    RM_ALU_CS  = 4'd14,  // CSL, CSH
    RM_ALU_SET = 4'd15
  } rm6502_alu_e;

  // Modify. Class RMW: applied to M BEFORE the ALU, and the result is written.
  // Other classes: applied to the ALU result.
  // 65C02, class RMW with NONE: M | K (ALU OR) or M & ~K (ALU AND), with K = A if A is in
  // `rd`, otherwise bit 2^n with n = opcode[6:4] (TSB, TRB, SMB, RMB, docs/02-cmos.md §3);
  // Z, if touched, from A & M. Class WRITE with ALU M: 00 is written (STZ).
  // RRA and ARR contain a ROR rotation: with HAS_ROR = 0 no document says what
  // they do, so the parameter only affects the five ROR opcodes.
  // Codes are opcode bits 7..5 in the regular columns of the table.
  typedef enum logic [2:0] {
    RM_RMW_ASL   = 3'd0,
    RM_RMW_ROL   = 3'd1,
    RM_RMW_LSR   = 3'd2,
    RM_RMW_ROR   = 3'd3,
    RM_RMW_NONE  = 3'd4,
    RM_RMW_NOROR = 3'd5,  // ROR on a chip without ROR: operation [TO BE VERIFIED], docs/06-integration.md §2
    RM_RMW_DEC   = 3'd6,
    RM_RMW_INC   = 3'd7
  } rm6502_rmw_e;

  // Source of the touched flags (docs/01-nmos.md §2, §7)
  typedef enum logic [2:0] {
    RM_FK_RES = 3'd0,  // from the result; C and V from the ALU, C from the shift if the ALU does not provide it
    RM_FK_BIT = 3'd1,  // N = M7, V = M6, Z from the result
    RM_FK_ANC = 3'd2,  // N, Z from the result, C = N
    RM_FK_ARR = 3'd3,  // ARR rule
    RM_FK_CLR = 3'd4,  // at 0
    RM_FK_SET = 3'd5,  // at 1
    RM_FK_TST = 3'd6   // HuC6280 TST: like BIT, with the immediate in place of A
  } rm6502_fk_e;

  // Branch identity: valid only with class BRANCH. The condition is not
  // written in the documents (docs/01-nmos.md §2): here is the name, not the rule.
  typedef enum logic [2:0] {
    RM_BR_BPL = 3'd0,
    RM_BR_BMI = 3'd1,
    RM_BR_BVC = 3'd2,
    RM_BR_BVS = 3'd3,
    RM_BR_BCC = 3'd4,
    RM_BR_BCS = 3'd5,
    RM_BR_BNE = 3'd6,
    RM_BR_BEQ = 3'd7
  } rm6502_br_e;

  // Register masks {P, S, Y, X, A}: data read / written by the operation.
  // S used as stack pointer is implicit in the class (docs/01-nmos.md §1).
  // P in `rd` = status byte pushed on the stack; P in `wr` = status byte pulled
  // from the stack, on the bits of `fl` only.
  // Register data in `wr`: the final result (after the modify), except with
  // class WRITE, where it is R and the result goes to memory (SHS: S = A & X,
  // docs/01-nmos.md §7).
  localparam logic [4:0] RM_R_0   = 5'b00000;
  localparam logic [4:0] RM_R_A   = 5'b00001;
  localparam logic [4:0] RM_R_X   = 5'b00010;
  localparam logic [4:0] RM_R_Y   = 5'b00100;
  localparam logic [4:0] RM_R_S   = 5'b01000;
  localparam logic [4:0] RM_R_P   = 5'b10000;
  localparam logic [4:0] RM_R_AX  = 5'b00011;
  localparam logic [4:0] RM_R_AXS = 5'b01011;

  // Masks of the touched flags {N, V, D, I, Z, C}
  localparam logic [5:0] RM_F_0    = 6'b000000;
  localparam logic [5:0] RM_F_C    = 6'b000001;
  localparam logic [5:0] RM_F_I    = 6'b000100;
  localparam logic [5:0] RM_F_D    = 6'b001000;
  localparam logic [5:0] RM_F_V    = 6'b010000;
  localparam logic [5:0] RM_F_NZ   = 6'b100010;
  /* verilator lint_off UNUSEDPARAM */
  localparam logic [5:0] RM_F_Z    = 6'b000010;
  localparam logic [5:0] RM_F_ID   = 6'b001100;  // 65C02 BRK: I at 1 and D at 0 (docs/02-cmos.md §2)
  /* verilator lint_on UNUSEDPARAM */
  localparam logic [5:0] RM_F_NZC  = 6'b100011;
  localparam logic [5:0] RM_F_NVZ  = 6'b110010;
  localparam logic [5:0] RM_F_NVZC = 6'b110011;
  localparam logic [5:0] RM_F_ALL  = 6'b111111;

  // Decoded row
  typedef struct packed {
    rm6502_grp_e  grp;
    rm6502_cls_e  cls;
    rm6502_mode_e mode;
    logic [1:0]   bytes;
    rm6502_alu_e  alu;
    rm6502_rmw_e  rmw;
    logic [4:0]   rd;
    logic [4:0]   wr;
    logic [5:0]   fl;
    rm6502_fk_e   fk;
    rm6502_br_e   br;
  } rm6502_row_t;

  // ---------------------------------------------------------------------------
  // 4. Quantities derived from class and mode
  // ---------------------------------------------------------------------------

  // Instruction bytes (docs/data): BRK counts as 1 (docs/01-nmos.md §2).
  function automatic logic [1:0] rm6502_bytes(input rm6502_mode_e mode);
    case (mode)
      RM_M_IMP, RM_M_ACC, RM_M_JAM:           rm6502_bytes = 2'd1;
      RM_M_ABS, RM_M_ABX, RM_M_ABY, RM_M_IND: rm6502_bytes = 2'd3;
      default:                                rm6502_bytes = 2'd2;
    endcase
  endfunction

  function automatic logic [1:0] rm6502_bytes_cmos(input rm6502_mode_e mode);
    rm6502_bytes_cmos = (mode == RM_M_BB) ? 2'd3 : rm6502_bytes(mode);
  endfunction

  // 65C02: one-byte, one-cycle opcodes (docs/02-cmos.md §4). Needed already at the close of the
  // opcode read, before decoding; the bench compares it with the table.
  function automatic logic rm6502_nop1(input logic [7:0] op, input logic has_bits, input logic has_wai_stp);
    rm6502_nop1 = ((op[2:0] == 3'b011) && !(has_wai_stp && ((op == 8'hCB) || (op == 8'hDB)))) ||
                  ((op[2:0] == 3'b111) && !has_bits);
  endfunction

  // rm6280: state outside the CPU (timer, interrupts, ports), appended to the CPU chain
  typedef struct packed {
    logic [1:0] tcnt;     // slow-cycle periods
    logic [6:0] reload;
    logic [6:0] count;
    logic [9:0] pre;      // 1024 periods per decrement
    logic       run;
    logic       tiq;
    logic [2:0] dis;      // IRQ2D, IRQ1D, TIQD
    logic [7:0] o;        // port O
  } rm6280_ss_t;

  function automatic int unsigned rm6280_ss_width();
    rm6280_ss_width = rm6502_ss_width_h(4'd0, 1'b1) + $bits(rm6280_ss_t);
  endfunction

  // HuC6280: decisions taken at the close of the opcode read, before decoding
  // (huc6280_bus.tsv); the bench compares them with the table.
  // Block transfer: right after the opcode, the stack is written.
  function automatic logic rm6502_huc_blk(input logic [7:0] op);
    rm6502_huc_blk = (op == 8'h73) || (op == 8'hC3) || (op == 8'hD3) || (op == 8'hE3) || (op == 8'hF3);
  endfunction

  // The second cycle is internal: undefined opcodes, PLA PLP PLX PLY, RTS, RTI, BSR
  function automatic logic rm6502_huc_t1i(input logic [7:0] op);
    case (op)
      8'h0B, 8'h1B, 8'h2B, 8'h33, 8'h3B, 8'h4B, 8'h5B, 8'h5C, 8'h63, 8'h6B, 8'h7B,
      8'h8B, 8'h9B, 8'hAB, 8'hBB, 8'hCB, 8'hDB, 8'hDC, 8'hE2, 8'hEB, 8'hFB, 8'hFC,
      8'h68, 8'h28, 8'hFA, 8'h7A, 8'h60, 8'h40, 8'h44: rm6502_huc_t1i = 1'b1;
      default:                                          rm6502_huc_t1i = 1'b0;
    endcase
  endfunction

  // 1 = one extra cycle when the index crosses a page (docs/01-nmos.md §4)
  function automatic logic rm6502_page(input rm6502_cls_e cls, input rm6502_mode_e mode);
    rm6502_page = (cls == RM_CL_READ) &&
                  ((mode == RM_M_ABX) || (mode == RM_M_ABY) || (mode == RM_M_IZY));
  endfunction

  // Cycles without page crossing and, for branches, with the branch not taken (docs/01-nmos.md §4).
  // JAM: 0, as in the 256-opcode table.
  function automatic logic [3:0] rm6502_cycles(input rm6502_cls_e cls, input rm6502_mode_e mode);
    case (cls)
      RM_CL_READ:
        case (mode)
          RM_M_IMM:                     rm6502_cycles = 4'd2;
          RM_M_ZP:                      rm6502_cycles = 4'd3;
          RM_M_ZPX, RM_M_ZPY:           rm6502_cycles = 4'd4;
          RM_M_ABS, RM_M_ABX, RM_M_ABY: rm6502_cycles = 4'd4;
          RM_M_IZX:                     rm6502_cycles = 4'd6;
          RM_M_IZY:                     rm6502_cycles = 4'd5;
          default:                      rm6502_cycles = 4'd0;
        endcase
      RM_CL_WRITE:
        case (mode)
          RM_M_ZP:            rm6502_cycles = 4'd3;
          RM_M_ZPX, RM_M_ZPY: rm6502_cycles = 4'd4;
          RM_M_ABS:           rm6502_cycles = 4'd4;
          RM_M_ABX, RM_M_ABY: rm6502_cycles = 4'd5;
          RM_M_IZX, RM_M_IZY: rm6502_cycles = 4'd6;
          default:            rm6502_cycles = 4'd0;
        endcase
      RM_CL_RMW:
        case (mode)
          RM_M_ZP:            rm6502_cycles = 4'd5;
          RM_M_ZPX:           rm6502_cycles = 4'd6;
          RM_M_ABS:           rm6502_cycles = 4'd6;
          RM_M_ABX, RM_M_ABY: rm6502_cycles = 4'd7;
          RM_M_IZX, RM_M_IZY: rm6502_cycles = 4'd8;
          default:            rm6502_cycles = 4'd0;
        endcase
      RM_CL_IMP:    rm6502_cycles = 4'd2;
      RM_CL_BRANCH: rm6502_cycles = 4'd2;
      RM_CL_JMP:    rm6502_cycles = (mode == RM_M_IND) ? 4'd5 : 4'd3;
      RM_CL_PUSH:   rm6502_cycles = 4'd3;
      RM_CL_PULL:   rm6502_cycles = 4'd4;
      RM_CL_JSR:    rm6502_cycles = 4'd6;
      RM_CL_RTS:    rm6502_cycles = 4'd6;
      RM_CL_RTI:    rm6502_cycles = 4'd6;
      RM_CL_BRK:    rm6502_cycles = 4'd7;
      default:      rm6502_cycles = 4'd0;
    endcase
  endfunction

  // ---------------------------------------------------------------------------
  // 4. 65816 (docs/04-65816.md, docs/06-integration.md §5): decode row, helpers, savestate
  // ---------------------------------------------------------------------------
  // Bus sequences (am), from the blocks of Table 5-7 (65816_bus.tsv). Only the 65816 uses them
  // (C816 = 1).
  /* verilator lint_off UNUSEDPARAM */
  localparam logic [5:0] RM8_IMM = 6'd0;
  localparam logic [5:0] RM8_ABS = 6'd1;
  localparam logic [5:0] RM8_ABX = 6'd2;
  localparam logic [5:0] RM8_ABY = 6'd3;
  localparam logic [5:0] RM8_ABL = 6'd4;
  localparam logic [5:0] RM8_ALX = 6'd5;
  localparam logic [5:0] RM8_DP = 6'd6;
  localparam logic [5:0] RM8_DPX = 6'd7;
  localparam logic [5:0] RM8_DPY = 6'd8;
  localparam logic [5:0] RM8_IND = 6'd9;
  localparam logic [5:0] RM8_INX = 6'd10;
  localparam logic [5:0] RM8_INY = 6'd11;
  localparam logic [5:0] RM8_INL = 6'd12;
  localparam logic [5:0] RM8_ILY = 6'd13;
  localparam logic [5:0] RM8_SR = 6'd14;
  localparam logic [5:0] RM8_SRY = 6'd15;
  localparam logic [5:0] RM8_IMP = 6'd16;
  localparam logic [5:0] RM8_XBA = 6'd17;
  localparam logic [5:0] RM8_WAI = 6'd18;
  localparam logic [5:0] RM8_STP = 6'd19;
  localparam logic [5:0] RM8_WDM = 6'd20;
  localparam logic [5:0] RM8_REP = 6'd21;
  localparam logic [5:0] RM8_BRA = 6'd22;
  localparam logic [5:0] RM8_BRL = 6'd23;
  localparam logic [5:0] RM8_JMP = 6'd24;
  localparam logic [5:0] RM8_JML = 6'd25;
  localparam logic [5:0] RM8_JPI = 6'd26;
  localparam logic [5:0] RM8_JLI = 6'd27;
  localparam logic [5:0] RM8_JPX = 6'd28;
  localparam logic [5:0] RM8_JSR = 6'd29;
  localparam logic [5:0] RM8_JSX = 6'd30;
  localparam logic [5:0] RM8_JSL = 6'd31;
  localparam logic [5:0] RM8_PSH = 6'd32;
  localparam logic [5:0] RM8_PUL = 6'd33;
  localparam logic [5:0] RM8_PEA = 6'd34;
  localparam logic [5:0] RM8_PEI = 6'd35;
  localparam logic [5:0] RM8_PER = 6'd36;
  localparam logic [5:0] RM8_RTI = 6'd37;
  localparam logic [5:0] RM8_RTS = 6'd38;
  localparam logic [5:0] RM8_RTL = 6'd39;
  localparam logic [5:0] RM8_BRK = 6'd40;
  localparam logic [5:0] RM8_MV = 6'd41;
  localparam logic [4:0] RM8_O_NOP = 5'd0;
  localparam logic [4:0] RM8_O_LD = 5'd1;
  localparam logic [4:0] RM8_O_ST = 5'd2;
  localparam logic [4:0] RM8_O_STZ = 5'd3;
  localparam logic [4:0] RM8_O_ORA = 5'd4;
  localparam logic [4:0] RM8_O_AND = 5'd5;
  localparam logic [4:0] RM8_O_EOR = 5'd6;
  localparam logic [4:0] RM8_O_ADC = 5'd7;
  localparam logic [4:0] RM8_O_SBC = 5'd8;
  localparam logic [4:0] RM8_O_CMP = 5'd9;
  localparam logic [4:0] RM8_O_BIT = 5'd10;
  localparam logic [4:0] RM8_O_BITI = 5'd11;
  localparam logic [4:0] RM8_O_TSB = 5'd12;
  localparam logic [4:0] RM8_O_TRB = 5'd13;
  localparam logic [4:0] RM8_O_ASL = 5'd14;
  localparam logic [4:0] RM8_O_LSR = 5'd15;
  localparam logic [4:0] RM8_O_ROL = 5'd16;
  localparam logic [4:0] RM8_O_ROR = 5'd17;
  localparam logic [4:0] RM8_O_INC = 5'd18;
  localparam logic [4:0] RM8_O_DEC = 5'd19;
  localparam logic [4:0] RM8_O_TFR = 5'd20;
  localparam logic [4:0] RM8_O_FLG = 5'd21;
  localparam logic [4:0] RM8_O_REP = 5'd22;
  localparam logic [4:0] RM8_O_SEP = 5'd23;
  localparam logic [4:0] RM8_O_XCE = 5'd24;
  localparam logic [4:0] RM8_O_XBA = 5'd25;
  localparam logic [4:0] RM8_O_MVN = 5'd26;
  localparam logic [4:0] RM8_O_MVP = 5'd27;
  localparam logic [4:0] RM8_O_COP = 5'd28;
  localparam logic [1:0] RM8_C_RD = 2'd0;
  localparam logic [1:0] RM8_C_WR = 2'd1;
  localparam logic [1:0] RM8_C_RMW = 2'd2;
  localparam logic [1:0] RM8_C_NO = 2'd3;
  localparam logic [2:0] RM8_R_A = 3'd0;
  localparam logic [2:0] RM8_R_X = 3'd1;
  localparam logic [2:0] RM8_R_Y = 3'd2;
  localparam logic [2:0] RM8_R_S = 3'd3;
  localparam logic [2:0] RM8_R_D = 3'd4;
  localparam logic [2:0] RM8_R_DB = 3'd5;
  localparam logic [2:0] RM8_R_PB = 3'd6;
  localparam logic [2:0] RM8_R_P = 3'd7;
  localparam logic [1:0] RM8_W_8 = 2'd0;
  localparam logic [1:0] RM8_W_M = 2'd1;
  localparam logic [1:0] RM8_W_X = 2'd2;
  localparam logic [1:0] RM8_W_16 = 2'd3;
  /* verilator lint_on UNUSEDPARAM */

  // am: sequence; cl: read, write, read-modify-write; op: operation (executed at the T0 after the
  // instruction, or in the modify cycle); rg, rd: register (source and destination of transfers;
  // for flags rg = bit of P and rd[0] = value; for branches rg = flag, 4 = always, and rd[0] =
  // value); wd: width (8, M, X, 16); s16: in emulation, 16-bit S during the instruction.
  typedef struct packed {
    logic [5:0] am;
    logic [1:0] cl;
    logic [4:0] op;
    logic [2:0] rg;
    logic [2:0] rd;
    logic [1:0] wd;
    logic       s16;
    logic       iy;       // Y index (a,y  d,y  (d),y  [d],y  (d,s),y)
  } rm816_row_t;

  // The 256-opcode table is the module rm6502_d816 (in rm6502.sv)

  // Direct page (docs/04-65816.md §4): D + DO + 16-bit index in bank 0; with wrap (emulation,
  // DL = 0, 6502 modes) the high byte stays that of D.
  function automatic logic [15:0] rm816_dpa(input logic [15:0] d, input logic [7:0] off,
                                            input logic [15:0] ix, input logic wrap);
    rm816_dpa = wrap ? {d[15:8], off + ix[7:0]} : (d + {8'h00, off} + ix);
  endfunction

  // Pointer + 1: 16-bit, or within the page with wrap
  function automatic logic [15:0] rm816_inc(input logic [15:0] v, input logic wrap);
    rm816_inc = wrap ? {v[15:8], v[7:0] + 8'd1} : (v + 16'd1);
  endfunction

  // S after a write (sd) or before a read (si): 16-bit, or in page 1 (emulation)
  function automatic logic [15:0] rm816_sd(input logic [15:0] s, input logic s16);
    rm816_sd = s16 ? (s - 16'd1) : {8'h01, s[7:0] - 8'd1};
  endfunction
  function automatic logic [15:0] rm816_si(input logic [15:0] s, input logic s16);
    rm816_si = s16 ? (s + 16'd1) : {8'h01, s[7:0] + 8'd1};
  endfunction

  // 65816 savestate chain (C816 = 1): every flip-flop, including addr, rw and sync
  typedef struct packed {
    logic [15:0] addr;
    logic        rw;
    logic        sync;
    logic [7:0]  bank;
    logic        vda;
    logic        vpa;
    logic        vpb;
    logic        mlb;
    logic [7:0]  dout;
    logic [15:0] a;
    logic [15:0] x;
    logic [15:0] y;
    logic [15:0] s;
    logic [15:0] d;
    logic [15:0] pc;
    logic [15:0] ipc;      // opcode of the current instruction (ABORT, MVN/MVP)
    logic [15:0] is_;      // S at the start of the instruction (ABORT)
    logic [15:0] aa;       // address of the data or of the pointer, low 16 bits
    logic [15:0] opd;      // data read (or immediate, or modified value)
    logic [7:0]  db;
    logic [7:0]  pb;
    logic [7:0]  p;        // N V M X D I Z C
    logic [7:0]  ir;
    logic [7:0]  ol;
    logic [7:0]  oh;
    logic [7:0]  ob;
    logic [7:0]  ab;       // data bank
    logic        e;
    logic [4:0]  ck;       // type of the current cycle
    logic [1:0]  sb;       // byte of the stack sequence
    logic [1:0]  wk;       // WAI: cycles before wake-up
    logic [2:0]  sk;       // sequence in progress (interrupt, ABORT, reset)
    logic [2:0]  pend;     // sequence at the next T0
    logic        nmi_s;
    logic        nmi_p;
    logic        abq;
    logic [15:0] res;      // ALU of the last cycle: result, C, V, N of BIT (N, Z at T0 from the result)
    logic        fc;
    logic        fv;
    logic        fnb;
    logic        c8;       // page carry AAL + index, from the read of AAL
    logic        bx;       // relative branch: page crossing, from the read of the offset
  } rm6502_ss816_t;

  // ---------------------------------------------------------------------------
  // 5. NMOS variants with on-chip registers (docs/01-nmos.md §8, docs/06-integration.md §6):
  //    chain = CPU (rm6502 NMOS) in the low bits, then the module registers
  // ---------------------------------------------------------------------------
  // 6510, 8500, 8502, 6508: port registers
  typedef struct packed {
    logic [7:0] dir;      // 0000: direction, 1 = output
    logic [7:0] out;      // 0001: output
  } rm6510_ss_t;
  function automatic int unsigned rm6510_ss_width();
    rm6510_ss_width = rm6502_ss_width(4'd0) + $bits(rm6510_ss_t);
  endfunction
  // 6508: port and 256 bytes of RAM (byte i in bits 8i+7..8i of the ram field)
  typedef struct packed {
    logic [2047:0] ram;
    logic [7:0]    dir;
    logic [7:0]    out;
  } rm6508_ss_t;
  function automatic int unsigned rm6508_ss_width();
    rm6508_ss_width = rm6502_ss_width(4'd0) + $bits(rm6508_ss_t);
  endfunction
  // 6509: bank registers
  typedef struct packed {
    logic [3:0] indb;     // 0001: indirect bank
    logic [3:0] exe;      // 0000: execution bank
  } rm6509_ss_t;
  function automatic int unsigned rm6509_ss_width();
    rm6509_ss_width = rm6502_ss_width(4'd0) + $bits(rm6509_ss_t);
  endfunction

  // Chain width for each variant: with C816 = 1 the 65816, otherwise as rm6502_ss_width_h
  function automatic int unsigned rm6502_ss_width_x(input logic [3:0] port, input logic huc,
                                                    input logic c816);
    rm6502_ss_width_x = c816 ? $bits(rm6502_ss816_t) : rm6502_ss_width_h(port, huc);
  endfunction

  // ---------------------------------------------------------------------------
  // 6. 65CE02 (docs/05-65ce02-4510.md, docs/06-integration.md §7), CE02 = 1
  // ---------------------------------------------------------------------------
  // Opcode table row (rm6502_dce02): cycle sequence (docs/05-65ce02-4510.md §5), operation,
  // source and destination register (A X Y Z B SPL SPH P), address index, write.
  /* verilator lint_off UNUSEDPARAM */
  localparam logic [4:0] RMC_MAP  = 5'd31;   // 4510: MAP (5C with MAP = 1), op - - -
  localparam logic [4:0] RMC_IMP1 = 5'd0,  RMC_IMP2 = 5'd1,  RMC_IMM  = 5'd2,  RMC_BP   = 5'd3,
                         RMC_BPM  = 5'd4,  RMC_BPB  = 5'd5,  RMC_AB   = 5'd6,  RMC_ABM  = 5'd7,
                         RMC_ABB  = 5'd8,  RMC_IX   = 5'd9,  RMC_IY   = 5'd10, RMC_SY   = 5'd11,
                         RMC_REL  = 5'd12, RMC_WREL = 5'd13, RMC_BB   = 5'd14, RMC_JMP  = 5'd15,
                         RMC_JMI  = 5'd16, RMC_JSR  = 5'd17, RMC_BSR  = 5'd18, RMC_JSI  = 5'd19,
                         RMC_RTS  = 5'd20, RMC_RTI  = 5'd21, RMC_RTN  = 5'd22, RMC_BRK  = 5'd23,
                         RMC_PSH  = 5'd24, RMC_PUL  = 5'd25, RMC_WBP  = 5'd26, RMC_WAB  = 5'd27,
                         RMC_PWI  = 5'd28, RMC_PWA  = 5'd29, RMC_AUG  = 5'd30;
  localparam logic [4:0] RMC_O_NOP = 5'd0,  RMC_O_LD  = 5'd1,  RMC_O_ORA = 5'd2,  RMC_O_AND = 5'd3,
                         RMC_O_EOR = 5'd4,  RMC_O_ADC = 5'd5,  RMC_O_SBC = 5'd6,  RMC_O_CMP = 5'd7,
                         RMC_O_BIT = 5'd8,  RMC_O_ST  = 5'd9,  RMC_O_INC = 5'd10, RMC_O_DEC = 5'd11,
                         RMC_O_ASL = 5'd12, RMC_O_LSR = 5'd13, RMC_O_ROL = 5'd14, RMC_O_ROR = 5'd15,
                         RMC_O_ASR = 5'd16, RMC_O_NEG = 5'd17, RMC_O_TSB = 5'd18, RMC_O_TRB = 5'd19,
                         RMC_O_RMB = 5'd20, RMC_O_SMB = 5'd21, RMC_O_TR  = 5'd22, RMC_O_FLG = 5'd23,
                         RMC_O_INW = 5'd24, RMC_O_DEW = 5'd25, RMC_O_ASW = 5'd26, RMC_O_ROW = 5'd27,
                         RMC_O_PLP = 5'd28;
  localparam logic [2:0] RMC_R_A = 3'd0, RMC_R_X = 3'd1, RMC_R_Y = 3'd2, RMC_R_Z = 3'd3,
                         RMC_R_B = 3'd4, RMC_R_SL = 3'd5, RMC_R_SH = 3'd6, RMC_R_P = 3'd7;
  localparam logic [1:0] RMC_I_NO = 2'd0, RMC_I_X = 2'd1, RMC_I_Y = 2'd2, RMC_I_Z = 2'd3;
  /* verilator lint_on UNUSEDPARAM */
  // FLG: rg = bit of P (0 C, 1 Z, 2 I, 3 D, 4 E, 5 V), rd[0] = value
  typedef struct packed {
    logic [4:0] cl;
    logic [4:0] op;
    logic [2:0] rg;
    logic [2:0] rd;
    logic [1:0] ix;
    logic       wr;
  } rmce_row_t;

  // 65CE02 savestate chain: every flip-flop, including addr, rw and sync
  typedef struct packed {
    logic [15:0] addr;
    logic        rw;
    logic        sync;
    logic [7:0]  dout;
    logic [7:0]  a;
    logic [7:0]  x;
    logic [7:0]  y;
    logic [7:0]  z;
    logic [7:0]  b;        // base page
    logic [15:0] s;        // SPH, SPL
    logic [6:0]  p;        // N V E D I Z C (B is not stored)
    logic [15:0] pc;       // first byte not yet read
    logic [7:0]  ir;
    logic [7:0]  ol;
    logic [7:0]  oh;
    logic [15:0] aa;       // pointer or data address, vector
    logic [15:0] opd;      // data read (BIT, BBR/BBS, word), n of RTN
    logic [4:0]  ck;       // type of the current cycle
    logic [1:0]  sb;       // stack sequence byte
    logic [1:0]  cn;       // counter: reset cycles, RTN dead cycles
    logic [1:0]  sk;       // sequence in progress (interrupt, reset)
    logic [1:0]  pend;     // sequence at the next T0
    logic        nmi_l;
    logic        nmi_p;
    logic        irq_s;
    logic        so_l;
    logic [7:0]  res;      // data ALU: result (BIT: A AND M), for N and Z at T0
    logic        fn;       // N of BIT (bit 7 of the data)
    logic        fv;
    logic        fc;
  } rm6502_ssce_t;

  // Chain width for each variant, 65CE02 included
  function automatic int unsigned rm6502_ss_width_v(input logic [3:0] port, input logic huc,
                                                    input logic c816, input logic ce02);
    rm6502_ss_width_v = ce02 ? $bits(rm6502_ssce_t) : rm6502_ss_width_x(port, huc, c816);
  endfunction

  // 4510 (CE02 = 1, MAP = 1): mapper registers and interrupt inhibit, on top of the 65CE02 chain
  // (docs/06-integration.md §8)
  typedef struct packed {
    logic [7:0] ma;        // from A: low offset, bits 15-8
    logic [7:0] mx;        // from X: mapped blocks 3-0, low offset 19-16
    logic [7:0] my;        // from Y: high offset, bits 15-8
    logic [7:0] mz;        // from Z: mapped blocks 7-4, high offset 19-16
    logic       inh;       // interrupts inhibited after MAP, until a NOP is executed
  } rm6502_ssmap_t;

  // With the opcode transformation (OPC_XF = 1, NMOS and CMOS only) the chain has bit F on top
  // (docs/06-integration.md §9): rm6502_ss_t, then F
  function automatic int unsigned rm6502_ss_width_w(input logic [3:0] port, input logic huc,
                                                    input logic c816, input logic ce02, input logic opc_xf);
    rm6502_ss_width_w = rm6502_ss_width_v(port, huc, c816, ce02) + (opc_xf ? 1 : 0);
  endfunction

  // With MAP = 1 (4510) the 65CE02 chain has rm6502_ssmap_t on top
  function automatic int unsigned rm6502_ss_width_z(input logic [3:0] port, input logic huc, input logic c816,
                                                    input logic ce02, input logic opc_xf, input logic map);
    rm6502_ss_width_z = rm6502_ss_width_w(port, huc, c816, ce02, opc_xf) + (map ? $bits(rm6502_ssmap_t) : 0);
  endfunction

  // ---------------------------------------------------------------------------
  // 7. rm4510, peripherals of the 4510 (docs/06-integration.md §8, docs/05-65ce02-4510.md §8 and §9)
  // ---------------------------------------------------------------------------
  // One 4526 I/O core (A: ports A, B, timers A, B, TODA, SDRA, ICRA; B: ports C, D, timers C, D, ...)
  typedef struct packed {
    logic [7:0]  pr1, ddr1, pr2, ddr2;   // ports (A, B or C, D)
    logic [15:0] ta, la, tb, lb;         // counters and latches of the two timers
    logic [6:0]  cr1, cr2;               // CRA/CRC and CRB/CRD without LOAD: bits 7-5, 3-0
    logic        tga, tgb, pla, plb;     // toggle and pulse outputs
    logic [4:0]  icd, icm;               // ICR: data and mask
    logic [3:0]  tth;                    // TOD: tenths, seconds, minutes, hours ({PM, hours})
    logic [6:0]  sec, mnt;
    logic [5:0]  hr;
    logic [3:0]  atth;                   // alarm
    logic [6:0]  asec, amnt;
    logic [5:0]  ahr;
    logic [3:0]  ltth;                   // read latch
    logic [6:0]  lsec, lmnt;
    logic [5:0]  lhr;
    logic        lat, run;               // latch active, TOD running
    logic [7:0]  sdr, sr;                // SDR and shift register
    logic        pend, act;              // SDR: data pending, transmission in progress
    logic [4:0]  ucnt;                   // underflows in the outgoing byte (1-16)
    logic        cnto, spo;              // CNT and SP outputs
    logic [2:0]  incnt;                  // bits shifted in
  } rm4526_ss_t;

  // UART, port E excluded (docs/05-65ce02-4510.md §8, §9 P12, P23, P24)
  typedef struct packed {
    logic [7:0]  xmt, rcv, urcr, brlo, brhi;
    logic [3:0]  urien;                  // URIEN bits 7-4
    logic        txf, rfull, ovr, prty, frme, idle, endt, tdone;
    logic [15:0] bcnt;                   // baud divisor
    logic        txa;                    // transmission in progress
    logic [7:0]  txsr;
    logic [4:0]  tfmt;                   // format fixed at transfer: synchronous, CH, PARITY EN, EVEN
    logic [3:0]  tslot, tsub;            // character slot, 16x pulses within the slot
    logic        txd, pc2o;
    logic        rxa;                    // asynchronous reception in progress
    logic [3:0]  rfmt;                   // format latched when the start bit opens: CH, PARITY EN, EVEN
    logic [7:0]  rcnt;                   // 16x pulses since the start bit opened
    logic [7:0]  rsr;
    logic        rpar;                   // received parity bit
    logic [2:0]  rbit;                   // bits received in synchronous mode
    logic [7:0]  icnt;                   // consecutive marks, for IDLE
  } rm4511_ss_t;

  // rest of the 4510: port E, FSREG, PC/, input samples
  typedef struct packed {
    logic [1:0]  fsreg, pre, ddre;
    logic [2:0]  pcs;                    // accesses to PRD in the three previous cycles (PC/)
    logic [9:0]  smp;                    // samples at bcen: CNTA SPA CNTB SPB FLAGA FLAGB RXD PRC2 RESTR PRC57
  } rm4510_ss_t;

  // bits to count from 0 to n
  function automatic int unsigned rm4510_cw(input int unsigned n);
    rm4510_cw = (n < 2) ? 1 : $clog2(n + 1);
  endfunction

  // rm4510 chain: CPU, two cores, UART, rest, then the counters with width from the parameters
  // (C1MHZ divisor, two 10 Hz divisors, power-on, RESTORE)
  function automatic int unsigned rm4510_ss_width(input int unsigned c1_div, input int unsigned tod_div60,
                                                  input int unsigned tod_div50, input int unsigned por_ticks,
                                                  input int unsigned restore_ticks);
    rm4510_ss_width = rm6502_ss_width_z(4'd0, 1'b0, 1'b0, 1'b1, 1'b0, 1'b1) + 2 * $bits(rm4526_ss_t) +
                      $bits(rm4511_ss_t) + $bits(rm4510_ss_t) + rm4510_cw(c1_div - 1) +
                      2 * rm4510_cw((tod_div60 > tod_div50) ? tod_div60 : tod_div50) +
                      rm4510_cw(por_ticks) + rm4510_cw(restore_ticks);
  endfunction

endpackage
