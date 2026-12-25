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

// rm6502_decode -- from the opcode to the decode row (docs/01-nmos.md).
// Combinational, zero flip-flops, driven by two tables:
//   A_xxx  : one row per operation (group, class, ALU, modify, registers, flags);
//   the case: one row per opcode (operation, mode); one for the NMOS, one for the 65C02, one for
//   the HuC6280.
// They are constants, composed at elaboration: the logic has a single level.
// A silicon variant is made by changing rows, or with a parameter.

(* romstyle = "logic", altera_attribute = "-name AUTO_ROM_RECOGNITION OFF" *)
module rm6502_decode #(
  parameter bit HAS_ROR     = 1'b1,  // docs/06-integration.md §2
  parameter bit CMOS        = 1'b0,  // 1 = 65C02 table (docs/02-cmos.md)
  parameter bit HAS_BITS    = 1'b0,  // RMB, SMB, BBR, BBS
  parameter bit HAS_WAI_STP = 1'b0,
  parameter bit HUC         = 1'b0   // 1 = HuC6280 table (docs/03-huc6280.md)
) (
  input  logic [7:0]              opcode,
  output rm6502_pkg::rm6502_row_t row
);

  import rm6502_pkg::*;

  typedef struct packed {
    rm6502_grp_e grp;
    rm6502_cls_e cls;
    rm6502_alu_e alu;
    rm6502_rmw_e rmw;
    logic [4:0]  rd;
    logic [4:0]  wr;
    logic [5:0]  fl;
    rm6502_fk_e  fk;
  } attr_t;

  typedef struct packed {
    attr_t        a;
    rm6502_mode_e mode;
  } dec_t;

  // Rows are plain vectors, not structs: with struct constants in the case
  // Quartus 17.0 stops on an internal error.
  localparam int unsigned AW = $bits(attr_t);

  // ROR missing: the operation that takes its place is [TO BE VERIFIED] (docs/06-integration.md §2)
  localparam rm6502_rmw_e ROR_OP = HAS_ROR ? RM_RMW_ROR : RM_RMW_NOROR;

  /* verilator lint_off UNUSEDPARAM */
  // Operation table.
  //                                   group     class         ALU         modify       read      written   flags      source
  // --- documented (docs/01-nmos.md)
  localparam logic [AW-1:0] A_LDA  = {RM_G_DOC, RM_CL_READ,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_A,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_LDX  = {RM_G_DOC, RM_CL_READ,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_X,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_LDY  = {RM_G_DOC, RM_CL_READ,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_Y,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_STA  = {RM_G_DOC, RM_CL_WRITE,  RM_ALU_R,   RM_RMW_NONE, RM_R_A,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_STX  = {RM_G_DOC, RM_CL_WRITE,  RM_ALU_R,   RM_RMW_NONE, RM_R_X,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_STY  = {RM_G_DOC, RM_CL_WRITE,  RM_ALU_R,   RM_RMW_NONE, RM_R_Y,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_TAX  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_A,   RM_R_X,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_TAY  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_A,   RM_R_Y,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_TXA  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_X,   RM_R_A,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_TYA  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_Y,   RM_R_A,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_TSX  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_S,   RM_R_X,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_TXS  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_X,   RM_R_S,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_ORA  = {RM_G_DOC, RM_CL_READ,   RM_ALU_OR,  RM_RMW_NONE, RM_R_A,   RM_R_A,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_AND  = {RM_G_DOC, RM_CL_READ,   RM_ALU_AND, RM_RMW_NONE, RM_R_A,   RM_R_A,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_EOR  = {RM_G_DOC, RM_CL_READ,   RM_ALU_EOR, RM_RMW_NONE, RM_R_A,   RM_R_A,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_ADC  = {RM_G_DOC, RM_CL_READ,   RM_ALU_ADC, RM_RMW_NONE, RM_R_A,   RM_R_A,   RM_F_NVZC, RM_FK_RES};
  localparam logic [AW-1:0] A_SBC  = {RM_G_DOC, RM_CL_READ,   RM_ALU_SBC, RM_RMW_NONE, RM_R_A,   RM_R_A,   RM_F_NVZC, RM_FK_RES};
  localparam logic [AW-1:0] A_CMP  = {RM_G_DOC, RM_CL_READ,   RM_ALU_CMP, RM_RMW_NONE, RM_R_A,   RM_R_0,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_CPX  = {RM_G_DOC, RM_CL_READ,   RM_ALU_CMP, RM_RMW_NONE, RM_R_X,   RM_R_0,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_CPY  = {RM_G_DOC, RM_CL_READ,   RM_ALU_CMP, RM_RMW_NONE, RM_R_Y,   RM_R_0,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_BIT  = {RM_G_DOC, RM_CL_READ,   RM_ALU_AND, RM_RMW_NONE, RM_R_A,   RM_R_0,   RM_F_NVZ,  RM_FK_BIT};
  localparam logic [AW-1:0] A_ASL  = {RM_G_DOC, RM_CL_RMW,    RM_ALU_M,   RM_RMW_ASL,  RM_R_0,   RM_R_0,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_ROL  = {RM_G_DOC, RM_CL_RMW,    RM_ALU_M,   RM_RMW_ROL,  RM_R_0,   RM_R_0,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_LSR  = {RM_G_DOC, RM_CL_RMW,    RM_ALU_M,   RM_RMW_LSR,  RM_R_0,   RM_R_0,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_ROR  = {RM_G_DOC, RM_CL_RMW,    RM_ALU_M,   ROR_OP,      RM_R_0,   RM_R_0,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_DEC  = {RM_G_DOC, RM_CL_RMW,    RM_ALU_M,   RM_RMW_DEC,  RM_R_0,   RM_R_0,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_INC  = {RM_G_DOC, RM_CL_RMW,    RM_ALU_M,   RM_RMW_INC,  RM_R_0,   RM_R_0,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_ASLA = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_ASL,  RM_R_A,   RM_R_A,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_ROLA = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_ROL,  RM_R_A,   RM_R_A,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_LSRA = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_LSR,  RM_R_A,   RM_R_A,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_RORA = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   ROR_OP,      RM_R_A,   RM_R_A,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_DEX  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_DEC,  RM_R_X,   RM_R_X,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_DEY  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_DEC,  RM_R_Y,   RM_R_Y,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_INX  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_INC,  RM_R_X,   RM_R_X,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_INY  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_INC,  RM_R_Y,   RM_R_Y,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_CLC  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_C,    RM_FK_CLR};
  localparam logic [AW-1:0] A_SEC  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_C,    RM_FK_SET};
  localparam logic [AW-1:0] A_CLI  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_I,    RM_FK_CLR};
  localparam logic [AW-1:0] A_SEI  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_I,    RM_FK_SET};
  localparam logic [AW-1:0] A_CLV  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_V,    RM_FK_CLR};
  localparam logic [AW-1:0] A_CLD  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_D,    RM_FK_CLR};
  localparam logic [AW-1:0] A_SED  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_D,    RM_FK_SET};
  localparam logic [AW-1:0] A_NOP  = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_BRX  = {RM_G_DOC, RM_CL_BRANCH, RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_PHA  = {RM_G_DOC, RM_CL_PUSH,   RM_ALU_R,   RM_RMW_NONE, RM_R_A,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_PHP  = {RM_G_DOC, RM_CL_PUSH,   RM_ALU_R,   RM_RMW_NONE, RM_R_P,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_PLA  = {RM_G_DOC, RM_CL_PULL,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_A,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_PLP  = {RM_G_DOC, RM_CL_PULL,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_P,   RM_F_ALL,  RM_FK_RES};
  localparam logic [AW-1:0] A_JMP  = {RM_G_DOC, RM_CL_JMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_JSR  = {RM_G_DOC, RM_CL_JSR,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_RTS  = {RM_G_DOC, RM_CL_RTS,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_RTI  = {RM_G_DOC, RM_CL_RTI,    RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_P,   RM_F_ALL,  RM_FK_RES};
  localparam logic [AW-1:0] A_BRK  = {RM_G_DOC, RM_CL_BRK,    RM_ALU_R,   RM_RMW_NONE, RM_R_P,   RM_R_0,   RM_F_I,    RM_FK_SET};
  // --- illegal: modify + ALU (docs/01-nmos.md §7)
  localparam logic [AW-1:0] A_SLO  = {RM_G_ILL, RM_CL_RMW,    RM_ALU_OR,  RM_RMW_ASL,  RM_R_A,   RM_R_A,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_RLA  = {RM_G_ILL, RM_CL_RMW,    RM_ALU_AND, RM_RMW_ROL,  RM_R_A,   RM_R_A,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_SRE  = {RM_G_ILL, RM_CL_RMW,    RM_ALU_EOR, RM_RMW_LSR,  RM_R_A,   RM_R_A,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_RRA  = {RM_G_ILL, RM_CL_RMW,    RM_ALU_ADC, RM_RMW_ROR,  RM_R_A,   RM_R_A,   RM_F_NVZC, RM_FK_RES};
  localparam logic [AW-1:0] A_DCP  = {RM_G_ILL, RM_CL_RMW,    RM_ALU_CMP, RM_RMW_DEC,  RM_R_A,   RM_R_0,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_ISB  = {RM_G_ILL, RM_CL_RMW,    RM_ALU_SBC, RM_RMW_INC,  RM_R_A,   RM_R_A,   RM_F_NVZC, RM_FK_RES};
  // --- illegal: other stable ones (docs/01-nmos.md §7)
  localparam logic [AW-1:0] A_SAX  = {RM_G_ILL, RM_CL_WRITE,  RM_ALU_R,   RM_RMW_NONE, RM_R_AX,  RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_LAX  = {RM_G_ILL, RM_CL_READ,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_AX,  RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_LAS  = {RM_G_ILL, RM_CL_READ,   RM_ALU_AND, RM_RMW_NONE, RM_R_S,   RM_R_AXS, RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_ANC  = {RM_G_ILL, RM_CL_READ,   RM_ALU_AND, RM_RMW_NONE, RM_R_A,   RM_R_A,   RM_F_NZC,  RM_FK_ANC};
  localparam logic [AW-1:0] A_ALR  = {RM_G_ILL, RM_CL_READ,   RM_ALU_AND, RM_RMW_LSR,  RM_R_A,   RM_R_A,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_ARR  = {RM_G_ILL, RM_CL_READ,   RM_ALU_AND, RM_RMW_ROR,  RM_R_A,   RM_R_A,   RM_F_NVZC, RM_FK_ARR};
  localparam logic [AW-1:0] A_SBX  = {RM_G_ILL, RM_CL_READ,   RM_ALU_CMP, RM_RMW_NONE, RM_R_AX,  RM_R_X,   RM_F_NZC,  RM_FK_RES};
  localparam logic [AW-1:0] A_SBI  = {RM_G_ILL, RM_CL_READ,   RM_ALU_SBC, RM_RMW_NONE, RM_R_A,   RM_R_A,   RM_F_NVZC, RM_FK_RES};
  localparam logic [AW-1:0] A_NPI  = {RM_G_ILL, RM_CL_IMP,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_NPR  = {RM_G_ILL, RM_CL_READ,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  // --- unstable (docs/01-nmos.md §7): one row each
  localparam logic [AW-1:0] A_ANE  = {RM_G_UNS, RM_CL_READ,   RM_ALU_MAG, RM_RMW_NONE, RM_R_AX,  RM_R_A,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_LXA  = {RM_G_UNS, RM_CL_READ,   RM_ALU_MAG, RM_RMW_NONE, RM_R_A,   RM_R_AX,  RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_SHA  = {RM_G_UNS, RM_CL_WRITE,  RM_ALU_SH,  RM_RMW_NONE, RM_R_AX,  RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_SHS  = {RM_G_UNS, RM_CL_WRITE,  RM_ALU_SH,  RM_RMW_NONE, RM_R_AX,  RM_R_S,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_SHY  = {RM_G_UNS, RM_CL_WRITE,  RM_ALU_SH,  RM_RMW_NONE, RM_R_Y,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_SHX  = {RM_G_UNS, RM_CL_WRITE,  RM_ALU_SH,  RM_RMW_NONE, RM_R_X,   RM_R_0,   RM_F_0,    RM_FK_RES};
  // --- jam (docs/01-nmos.md §7)
  localparam logic [AW-1:0] A_JAM  = {RM_G_JAM, RM_CL_JAM,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  // --- 65C02 (docs/02-cmos.md §3 and §4)
  localparam logic [AW-1:0] A_INCA = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_INC,  RM_R_A,   RM_R_A,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_DECA = {RM_G_DOC, RM_CL_IMP,    RM_ALU_R,   RM_RMW_DEC,  RM_R_A,   RM_R_A,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_PHX  = {RM_G_DOC, RM_CL_PUSH,   RM_ALU_R,   RM_RMW_NONE, RM_R_X,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_PHY  = {RM_G_DOC, RM_CL_PUSH,   RM_ALU_R,   RM_RMW_NONE, RM_R_Y,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_PLX  = {RM_G_DOC, RM_CL_PULL,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_X,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_PLY  = {RM_G_DOC, RM_CL_PULL,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_Y,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_STZ  = {RM_G_DOC, RM_CL_WRITE,  RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_TSB  = {RM_G_DOC, RM_CL_RMW,    RM_ALU_OR,  RM_RMW_NONE, RM_R_A,   RM_R_0,   RM_F_Z,    RM_FK_RES};
  localparam logic [AW-1:0] A_TRB  = {RM_G_DOC, RM_CL_RMW,    RM_ALU_AND, RM_RMW_NONE, RM_R_A,   RM_R_0,   RM_F_Z,    RM_FK_RES};
  localparam logic [AW-1:0] A_SMB  = {RM_G_DOC, RM_CL_RMW,    RM_ALU_OR,  RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_RMB  = {RM_G_DOC, RM_CL_RMW,    RM_ALU_AND, RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_BBX  = {RM_G_DOC, RM_CL_BB,     RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_BTI  = {RM_G_DOC, RM_CL_READ,   RM_ALU_AND, RM_RMW_NONE, RM_R_A,   RM_R_0,   RM_F_Z,    RM_FK_RES};
  localparam logic [AW-1:0] A_BRKC = {RM_G_DOC, RM_CL_BRK,    RM_ALU_R,   RM_RMW_NONE, RM_R_P,   RM_R_0,   RM_F_ID,   RM_FK_SET};
  localparam logic [AW-1:0] A_WAI  = {RM_G_DOC, RM_CL_WAI,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_NPX  = {RM_G_ILL, RM_CL_NOPX,   RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_NP4  = {RM_G_ILL, RM_CL_NOPX,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};

  // Instructions the silicon may lack: one-byte, one-cycle NOP (docs/02-cmos.md §4)
  localparam int unsigned KW = AW + $bits(rm6502_mode_e);
  localparam logic [KW-1:0] K_NP1 = {A_NPX, RM_M_IMP};
  localparam logic [KW-1:0] K_RMB = HAS_BITS ? {A_RMB, RM_M_ZP} : K_NP1;
  localparam logic [KW-1:0] K_SMB = HAS_BITS ? {A_SMB, RM_M_ZP} : K_NP1;
  localparam logic [KW-1:0] K_BBX = HAS_BITS ? {A_BBX, RM_M_BB} : K_NP1;
  localparam logic [KW-1:0] K_WAI = HAS_WAI_STP ? {A_WAI, RM_M_IMP} : K_NP1;
  // --- HuC6280 (docs/03-huc6280.md §3; RM_G_UNS: an internal cycle reads the PC, huc6280_bus.tsv)
  localparam logic [AW-1:0] A_ST   = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_ST,  RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_TAM  = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_TAM, RM_RMW_NONE, RM_R_A,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_TMA  = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_TMA, RM_RMW_NONE, RM_R_0,   RM_R_A,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_CS   = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_CS,  RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_SET  = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_SET, RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_CLA  = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_A,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_CLX  = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_X,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_CLY  = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_M,   RM_RMW_NONE, RM_R_0,   RM_R_Y,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_BLK  = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_AND, RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_NDF  = {RM_G_ILL, RM_CL_NOPX,   RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_TSBH = {RM_G_DOC, RM_CL_RMW,    RM_ALU_OR,  RM_RMW_NONE, RM_R_A,   RM_R_0,   RM_F_NVZ,  RM_FK_RES};
  localparam logic [AW-1:0] A_TRBH = {RM_G_DOC, RM_CL_RMW,    RM_ALU_AND, RM_RMW_NONE, RM_R_A,   RM_R_0,   RM_F_NVZ,  RM_FK_RES};
  localparam logic [AW-1:0] A_TST  = {RM_G_DOC, RM_CL_READ,   RM_ALU_AND, RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_NVZ,  RM_FK_TST};
  localparam logic [AW-1:0] A_BSR  = {RM_G_DOC, RM_CL_JSR,    RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_BRXP = {RM_G_UNS, RM_CL_BRANCH, RM_ALU_R,   RM_RMW_NONE, RM_R_0,   RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_ORAP = {RM_G_UNS, RM_CL_READ,   RM_ALU_OR,  RM_RMW_NONE, RM_R_A,   RM_R_A,   RM_F_NZ,   RM_FK_RES};
  localparam logic [AW-1:0] A_ADCP = {RM_G_UNS, RM_CL_READ,   RM_ALU_ADC, RM_RMW_NONE, RM_R_A,   RM_R_A,   RM_F_NVZC, RM_FK_RES};
  localparam logic [AW-1:0] A_HSXY = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_SWP, RM_RMW_NONE, RM_R_X | RM_R_Y, RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_HSAX = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_SWP, RM_RMW_NONE, RM_R_A | RM_R_X, RM_R_0,   RM_F_0,    RM_FK_RES};
  localparam logic [AW-1:0] A_HSAY = {RM_G_DOC, RM_CL_NOPX,   RM_ALU_SWP, RM_RMW_NONE, RM_R_A | RM_R_Y, RM_R_0,   RM_F_0,    RM_FK_RES};
  /* verilator lint_on UNUSEDPARAM */

  // Opcode table.
  /* verilator lint_off UNUSEDSIGNAL */
  logic [AW+$bits(rm6502_mode_e)-1:0] k;
  logic [AW+$bits(rm6502_mode_e)-1:0] kc;
  // kh undriven with HUC = 0: tying it to zero would change the NMOS fit (see rm6502.sv)
  /* verilator lint_off UNDRIVEN */
  logic [AW+$bits(rm6502_mode_e)-1:0] kh;
  /* verilator lint_on UNDRIVEN */
  /* verilator lint_on UNUSEDSIGNAL */
  dec_t d;

  always_comb begin
    unique case (opcode)
      8'h00: k = {A_BRK,  RM_M_IMP}; // BRK
      8'h01: k = {A_ORA,  RM_M_IZX}; // ORA
      8'h02: k = {A_JAM,  RM_M_JAM}; // JAM
      8'h03: k = {A_SLO,  RM_M_IZX}; // SLO
      8'h04: k = {A_NPR,  RM_M_ZP}; // NOP
      8'h05: k = {A_ORA,  RM_M_ZP}; // ORA
      8'h06: k = {A_ASL,  RM_M_ZP}; // ASL
      8'h07: k = {A_SLO,  RM_M_ZP}; // SLO
      8'h08: k = {A_PHP,  RM_M_IMP}; // PHP
      8'h09: k = {A_ORA,  RM_M_IMM}; // ORA
      8'h0A: k = {A_ASLA, RM_M_ACC}; // ASL
      8'h0B: k = {A_ANC,  RM_M_IMM}; // ANC
      8'h0C: k = {A_NPR,  RM_M_ABS}; // NOP
      8'h0D: k = {A_ORA,  RM_M_ABS}; // ORA
      8'h0E: k = {A_ASL,  RM_M_ABS}; // ASL
      8'h0F: k = {A_SLO,  RM_M_ABS}; // SLO
      8'h10: k = {A_BRX,  RM_M_REL}; // BPL
      8'h11: k = {A_ORA,  RM_M_IZY}; // ORA
      8'h12: k = {A_JAM,  RM_M_JAM}; // JAM
      8'h13: k = {A_SLO,  RM_M_IZY}; // SLO
      8'h14: k = {A_NPR,  RM_M_ZPX}; // NOP
      8'h15: k = {A_ORA,  RM_M_ZPX}; // ORA
      8'h16: k = {A_ASL,  RM_M_ZPX}; // ASL
      8'h17: k = {A_SLO,  RM_M_ZPX}; // SLO
      8'h18: k = {A_CLC,  RM_M_IMP}; // CLC
      8'h19: k = {A_ORA,  RM_M_ABY}; // ORA
      8'h1A: k = {A_NPI,  RM_M_IMP}; // NOP
      8'h1B: k = {A_SLO,  RM_M_ABY}; // SLO
      8'h1C: k = {A_NPR,  RM_M_ABX}; // NOP
      8'h1D: k = {A_ORA,  RM_M_ABX}; // ORA
      8'h1E: k = {A_ASL,  RM_M_ABX}; // ASL
      8'h1F: k = {A_SLO,  RM_M_ABX}; // SLO
      8'h20: k = {A_JSR,  RM_M_ABS}; // JSR
      8'h21: k = {A_AND,  RM_M_IZX}; // AND
      8'h22: k = {A_JAM,  RM_M_JAM}; // JAM
      8'h23: k = {A_RLA,  RM_M_IZX}; // RLA
      8'h24: k = {A_BIT,  RM_M_ZP}; // BIT
      8'h25: k = {A_AND,  RM_M_ZP}; // AND
      8'h26: k = {A_ROL,  RM_M_ZP}; // ROL
      8'h27: k = {A_RLA,  RM_M_ZP}; // RLA
      8'h28: k = {A_PLP,  RM_M_IMP}; // PLP
      8'h29: k = {A_AND,  RM_M_IMM}; // AND
      8'h2A: k = {A_ROLA, RM_M_ACC}; // ROL
      8'h2B: k = {A_ANC,  RM_M_IMM}; // ANC
      8'h2C: k = {A_BIT,  RM_M_ABS}; // BIT
      8'h2D: k = {A_AND,  RM_M_ABS}; // AND
      8'h2E: k = {A_ROL,  RM_M_ABS}; // ROL
      8'h2F: k = {A_RLA,  RM_M_ABS}; // RLA
      8'h30: k = {A_BRX,  RM_M_REL}; // BMI
      8'h31: k = {A_AND,  RM_M_IZY}; // AND
      8'h32: k = {A_JAM,  RM_M_JAM}; // JAM
      8'h33: k = {A_RLA,  RM_M_IZY}; // RLA
      8'h34: k = {A_NPR,  RM_M_ZPX}; // NOP
      8'h35: k = {A_AND,  RM_M_ZPX}; // AND
      8'h36: k = {A_ROL,  RM_M_ZPX}; // ROL
      8'h37: k = {A_RLA,  RM_M_ZPX}; // RLA
      8'h38: k = {A_SEC,  RM_M_IMP}; // SEC
      8'h39: k = {A_AND,  RM_M_ABY}; // AND
      8'h3A: k = {A_NPI,  RM_M_IMP}; // NOP
      8'h3B: k = {A_RLA,  RM_M_ABY}; // RLA
      8'h3C: k = {A_NPR,  RM_M_ABX}; // NOP
      8'h3D: k = {A_AND,  RM_M_ABX}; // AND
      8'h3E: k = {A_ROL,  RM_M_ABX}; // ROL
      8'h3F: k = {A_RLA,  RM_M_ABX}; // RLA
      8'h40: k = {A_RTI,  RM_M_IMP}; // RTI
      8'h41: k = {A_EOR,  RM_M_IZX}; // EOR
      8'h42: k = {A_JAM,  RM_M_JAM}; // JAM
      8'h43: k = {A_SRE,  RM_M_IZX}; // SRE
      8'h44: k = {A_NPR,  RM_M_ZP}; // NOP
      8'h45: k = {A_EOR,  RM_M_ZP}; // EOR
      8'h46: k = {A_LSR,  RM_M_ZP}; // LSR
      8'h47: k = {A_SRE,  RM_M_ZP}; // SRE
      8'h48: k = {A_PHA,  RM_M_IMP}; // PHA
      8'h49: k = {A_EOR,  RM_M_IMM}; // EOR
      8'h4A: k = {A_LSRA, RM_M_ACC}; // LSR
      8'h4B: k = {A_ALR,  RM_M_IMM}; // ALR
      8'h4C: k = {A_JMP,  RM_M_ABS}; // JMP
      8'h4D: k = {A_EOR,  RM_M_ABS}; // EOR
      8'h4E: k = {A_LSR,  RM_M_ABS}; // LSR
      8'h4F: k = {A_SRE,  RM_M_ABS}; // SRE
      8'h50: k = {A_BRX,  RM_M_REL}; // BVC
      8'h51: k = {A_EOR,  RM_M_IZY}; // EOR
      8'h52: k = {A_JAM,  RM_M_JAM}; // JAM
      8'h53: k = {A_SRE,  RM_M_IZY}; // SRE
      8'h54: k = {A_NPR,  RM_M_ZPX}; // NOP
      8'h55: k = {A_EOR,  RM_M_ZPX}; // EOR
      8'h56: k = {A_LSR,  RM_M_ZPX}; // LSR
      8'h57: k = {A_SRE,  RM_M_ZPX}; // SRE
      8'h58: k = {A_CLI,  RM_M_IMP}; // CLI
      8'h59: k = {A_EOR,  RM_M_ABY}; // EOR
      8'h5A: k = {A_NPI,  RM_M_IMP}; // NOP
      8'h5B: k = {A_SRE,  RM_M_ABY}; // SRE
      8'h5C: k = {A_NPR,  RM_M_ABX}; // NOP
      8'h5D: k = {A_EOR,  RM_M_ABX}; // EOR
      8'h5E: k = {A_LSR,  RM_M_ABX}; // LSR
      8'h5F: k = {A_SRE,  RM_M_ABX}; // SRE
      8'h60: k = {A_RTS,  RM_M_IMP}; // RTS
      8'h61: k = {A_ADC,  RM_M_IZX}; // ADC
      8'h62: k = {A_JAM,  RM_M_JAM}; // JAM
      8'h63: k = {A_RRA,  RM_M_IZX}; // RRA
      8'h64: k = {A_NPR,  RM_M_ZP}; // NOP
      8'h65: k = {A_ADC,  RM_M_ZP}; // ADC
      8'h66: k = {A_ROR,  RM_M_ZP}; // ROR
      8'h67: k = {A_RRA,  RM_M_ZP}; // RRA
      8'h68: k = {A_PLA,  RM_M_IMP}; // PLA
      8'h69: k = {A_ADC,  RM_M_IMM}; // ADC
      8'h6A: k = {A_RORA, RM_M_ACC}; // ROR
      8'h6B: k = {A_ARR,  RM_M_IMM}; // ARR
      8'h6C: k = {A_JMP,  RM_M_IND}; // JMP
      8'h6D: k = {A_ADC,  RM_M_ABS}; // ADC
      8'h6E: k = {A_ROR,  RM_M_ABS}; // ROR
      8'h6F: k = {A_RRA,  RM_M_ABS}; // RRA
      8'h70: k = {A_BRX,  RM_M_REL}; // BVS
      8'h71: k = {A_ADC,  RM_M_IZY}; // ADC
      8'h72: k = {A_JAM,  RM_M_JAM}; // JAM
      8'h73: k = {A_RRA,  RM_M_IZY}; // RRA
      8'h74: k = {A_NPR,  RM_M_ZPX}; // NOP
      8'h75: k = {A_ADC,  RM_M_ZPX}; // ADC
      8'h76: k = {A_ROR,  RM_M_ZPX}; // ROR
      8'h77: k = {A_RRA,  RM_M_ZPX}; // RRA
      8'h78: k = {A_SEI,  RM_M_IMP}; // SEI
      8'h79: k = {A_ADC,  RM_M_ABY}; // ADC
      8'h7A: k = {A_NPI,  RM_M_IMP}; // NOP
      8'h7B: k = {A_RRA,  RM_M_ABY}; // RRA
      8'h7C: k = {A_NPR,  RM_M_ABX}; // NOP
      8'h7D: k = {A_ADC,  RM_M_ABX}; // ADC
      8'h7E: k = {A_ROR,  RM_M_ABX}; // ROR
      8'h7F: k = {A_RRA,  RM_M_ABX}; // RRA
      8'h80: k = {A_NPR,  RM_M_IMM}; // NOP
      8'h81: k = {A_STA,  RM_M_IZX}; // STA
      8'h82: k = {A_NPR,  RM_M_IMM}; // NOP
      8'h83: k = {A_SAX,  RM_M_IZX}; // SAX
      8'h84: k = {A_STY,  RM_M_ZP}; // STY
      8'h85: k = {A_STA,  RM_M_ZP}; // STA
      8'h86: k = {A_STX,  RM_M_ZP}; // STX
      8'h87: k = {A_SAX,  RM_M_ZP}; // SAX
      8'h88: k = {A_DEY,  RM_M_IMP}; // DEY
      8'h89: k = {A_NPR,  RM_M_IMM}; // NOP
      8'h8A: k = {A_TXA,  RM_M_IMP}; // TXA
      8'h8B: k = {A_ANE,  RM_M_IMM}; // ANE
      8'h8C: k = {A_STY,  RM_M_ABS}; // STY
      8'h8D: k = {A_STA,  RM_M_ABS}; // STA
      8'h8E: k = {A_STX,  RM_M_ABS}; // STX
      8'h8F: k = {A_SAX,  RM_M_ABS}; // SAX
      8'h90: k = {A_BRX,  RM_M_REL}; // BCC
      8'h91: k = {A_STA,  RM_M_IZY}; // STA
      8'h92: k = {A_JAM,  RM_M_JAM}; // JAM
      8'h93: k = {A_SHA,  RM_M_IZY}; // SHA
      8'h94: k = {A_STY,  RM_M_ZPX}; // STY
      8'h95: k = {A_STA,  RM_M_ZPX}; // STA
      8'h96: k = {A_STX,  RM_M_ZPY}; // STX
      8'h97: k = {A_SAX,  RM_M_ZPY}; // SAX
      8'h98: k = {A_TYA,  RM_M_IMP}; // TYA
      8'h99: k = {A_STA,  RM_M_ABY}; // STA
      8'h9A: k = {A_TXS,  RM_M_IMP}; // TXS
      8'h9B: k = {A_SHS,  RM_M_ABY}; // SHS
      8'h9C: k = {A_SHY,  RM_M_ABX}; // SHY
      8'h9D: k = {A_STA,  RM_M_ABX}; // STA
      8'h9E: k = {A_SHX,  RM_M_ABY}; // SHX
      8'h9F: k = {A_SHA,  RM_M_ABY}; // SHA
      8'hA0: k = {A_LDY,  RM_M_IMM}; // LDY
      8'hA1: k = {A_LDA,  RM_M_IZX}; // LDA
      8'hA2: k = {A_LDX,  RM_M_IMM}; // LDX
      8'hA3: k = {A_LAX,  RM_M_IZX}; // LAX
      8'hA4: k = {A_LDY,  RM_M_ZP}; // LDY
      8'hA5: k = {A_LDA,  RM_M_ZP}; // LDA
      8'hA6: k = {A_LDX,  RM_M_ZP}; // LDX
      8'hA7: k = {A_LAX,  RM_M_ZP}; // LAX
      8'hA8: k = {A_TAY,  RM_M_IMP}; // TAY
      8'hA9: k = {A_LDA,  RM_M_IMM}; // LDA
      8'hAA: k = {A_TAX,  RM_M_IMP}; // TAX
      8'hAB: k = {A_LXA,  RM_M_IMM}; // LXA
      8'hAC: k = {A_LDY,  RM_M_ABS}; // LDY
      8'hAD: k = {A_LDA,  RM_M_ABS}; // LDA
      8'hAE: k = {A_LDX,  RM_M_ABS}; // LDX
      8'hAF: k = {A_LAX,  RM_M_ABS}; // LAX
      8'hB0: k = {A_BRX,  RM_M_REL}; // BCS
      8'hB1: k = {A_LDA,  RM_M_IZY}; // LDA
      8'hB2: k = {A_JAM,  RM_M_JAM}; // JAM
      8'hB3: k = {A_LAX,  RM_M_IZY}; // LAX
      8'hB4: k = {A_LDY,  RM_M_ZPX}; // LDY
      8'hB5: k = {A_LDA,  RM_M_ZPX}; // LDA
      8'hB6: k = {A_LDX,  RM_M_ZPY}; // LDX
      8'hB7: k = {A_LAX,  RM_M_ZPY}; // LAX
      8'hB8: k = {A_CLV,  RM_M_IMP}; // CLV
      8'hB9: k = {A_LDA,  RM_M_ABY}; // LDA
      8'hBA: k = {A_TSX,  RM_M_IMP}; // TSX
      8'hBB: k = {A_LAS,  RM_M_ABY}; // LAS
      8'hBC: k = {A_LDY,  RM_M_ABX}; // LDY
      8'hBD: k = {A_LDA,  RM_M_ABX}; // LDA
      8'hBE: k = {A_LDX,  RM_M_ABY}; // LDX
      8'hBF: k = {A_LAX,  RM_M_ABY}; // LAX
      8'hC0: k = {A_CPY,  RM_M_IMM}; // CPY
      8'hC1: k = {A_CMP,  RM_M_IZX}; // CMP
      8'hC2: k = {A_NPR,  RM_M_IMM}; // NOP
      8'hC3: k = {A_DCP,  RM_M_IZX}; // DCP
      8'hC4: k = {A_CPY,  RM_M_ZP}; // CPY
      8'hC5: k = {A_CMP,  RM_M_ZP}; // CMP
      8'hC6: k = {A_DEC,  RM_M_ZP}; // DEC
      8'hC7: k = {A_DCP,  RM_M_ZP}; // DCP
      8'hC8: k = {A_INY,  RM_M_IMP}; // INY
      8'hC9: k = {A_CMP,  RM_M_IMM}; // CMP
      8'hCA: k = {A_DEX,  RM_M_IMP}; // DEX
      8'hCB: k = {A_SBX,  RM_M_IMM}; // SBX
      8'hCC: k = {A_CPY,  RM_M_ABS}; // CPY
      8'hCD: k = {A_CMP,  RM_M_ABS}; // CMP
      8'hCE: k = {A_DEC,  RM_M_ABS}; // DEC
      8'hCF: k = {A_DCP,  RM_M_ABS}; // DCP
      8'hD0: k = {A_BRX,  RM_M_REL}; // BNE
      8'hD1: k = {A_CMP,  RM_M_IZY}; // CMP
      8'hD2: k = {A_JAM,  RM_M_JAM}; // JAM
      8'hD3: k = {A_DCP,  RM_M_IZY}; // DCP
      8'hD4: k = {A_NPR,  RM_M_ZPX}; // NOP
      8'hD5: k = {A_CMP,  RM_M_ZPX}; // CMP
      8'hD6: k = {A_DEC,  RM_M_ZPX}; // DEC
      8'hD7: k = {A_DCP,  RM_M_ZPX}; // DCP
      8'hD8: k = {A_CLD,  RM_M_IMP}; // CLD
      8'hD9: k = {A_CMP,  RM_M_ABY}; // CMP
      8'hDA: k = {A_NPI,  RM_M_IMP}; // NOP
      8'hDB: k = {A_DCP,  RM_M_ABY}; // DCP
      8'hDC: k = {A_NPR,  RM_M_ABX}; // NOP
      8'hDD: k = {A_CMP,  RM_M_ABX}; // CMP
      8'hDE: k = {A_DEC,  RM_M_ABX}; // DEC
      8'hDF: k = {A_DCP,  RM_M_ABX}; // DCP
      8'hE0: k = {A_CPX,  RM_M_IMM}; // CPX
      8'hE1: k = {A_SBC,  RM_M_IZX}; // SBC
      8'hE2: k = {A_NPR,  RM_M_IMM}; // NOP
      8'hE3: k = {A_ISB,  RM_M_IZX}; // ISB
      8'hE4: k = {A_CPX,  RM_M_ZP}; // CPX
      8'hE5: k = {A_SBC,  RM_M_ZP}; // SBC
      8'hE6: k = {A_INC,  RM_M_ZP}; // INC
      8'hE7: k = {A_ISB,  RM_M_ZP}; // ISB
      8'hE8: k = {A_INX,  RM_M_IMP}; // INX
      8'hE9: k = {A_SBC,  RM_M_IMM}; // SBC
      8'hEA: k = {A_NOP,  RM_M_IMP}; // NOP
      8'hEB: k = {A_SBI,  RM_M_IMM}; // SBC
      8'hEC: k = {A_CPX,  RM_M_ABS}; // CPX
      8'hED: k = {A_SBC,  RM_M_ABS}; // SBC
      8'hEE: k = {A_INC,  RM_M_ABS}; // INC
      8'hEF: k = {A_ISB,  RM_M_ABS}; // ISB
      8'hF0: k = {A_BRX,  RM_M_REL}; // BEQ
      8'hF1: k = {A_SBC,  RM_M_IZY}; // SBC
      8'hF2: k = {A_JAM,  RM_M_JAM}; // JAM
      8'hF3: k = {A_ISB,  RM_M_IZY}; // ISB
      8'hF4: k = {A_NPR,  RM_M_ZPX}; // NOP
      8'hF5: k = {A_SBC,  RM_M_ZPX}; // SBC
      8'hF6: k = {A_INC,  RM_M_ZPX}; // INC
      8'hF7: k = {A_ISB,  RM_M_ZPX}; // ISB
      8'hF8: k = {A_SED,  RM_M_IMP}; // SED
      8'hF9: k = {A_SBC,  RM_M_ABY}; // SBC
      8'hFA: k = {A_NPI,  RM_M_IMP}; // NOP
      8'hFB: k = {A_ISB,  RM_M_ABY}; // ISB
      8'hFC: k = {A_NPR,  RM_M_ABX}; // NOP
      8'hFD: k = {A_SBC,  RM_M_ABX}; // SBC
      8'hFE: k = {A_INC,  RM_M_ABX}; // INC
      8'hFF: k = {A_ISB,  RM_M_ABX}; // ISB
    endcase
  end

  // 65C02
  generate
    if (CMOS) begin : g_cmos
      always_comb begin
        unique case (opcode)
          8'h00: kc = {A_BRKC, RM_M_IMP}; // BRK
          8'h01: kc = {A_ORA,  RM_M_IZX}; // ORA
          8'h02: kc = {A_NPR,  RM_M_IMM}; // NOP
          8'h03: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h04: kc = {A_TSB,  RM_M_ZP}; // TSB
          8'h05: kc = {A_ORA,  RM_M_ZP}; // ORA
          8'h06: kc = {A_ASL,  RM_M_ZP}; // ASL
          8'h07: kc = K_RMB; // RMB0
          8'h08: kc = {A_PHP,  RM_M_IMP}; // PHP
          8'h09: kc = {A_ORA,  RM_M_IMM}; // ORA
          8'h0A: kc = {A_ASLA, RM_M_ACC}; // ASL
          8'h0B: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h0C: kc = {A_TSB,  RM_M_ABS}; // TSB
          8'h0D: kc = {A_ORA,  RM_M_ABS}; // ORA
          8'h0E: kc = {A_ASL,  RM_M_ABS}; // ASL
          8'h0F: kc = K_BBX; // BBR0
          8'h10: kc = {A_BRX,  RM_M_REL}; // BPL
          8'h11: kc = {A_ORA,  RM_M_IZY}; // ORA
          8'h12: kc = {A_ORA,  RM_M_ZPI}; // ORA
          8'h13: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h14: kc = {A_TRB,  RM_M_ZP}; // TRB
          8'h15: kc = {A_ORA,  RM_M_ZPX}; // ORA
          8'h16: kc = {A_ASL,  RM_M_ZPX}; // ASL
          8'h17: kc = K_RMB; // RMB1
          8'h18: kc = {A_CLC,  RM_M_IMP}; // CLC
          8'h19: kc = {A_ORA,  RM_M_ABY}; // ORA
          8'h1A: kc = {A_INCA, RM_M_ACC}; // INC
          8'h1B: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h1C: kc = {A_TRB,  RM_M_ABS}; // TRB
          8'h1D: kc = {A_ORA,  RM_M_ABX}; // ORA
          8'h1E: kc = {A_ASL,  RM_M_ABX}; // ASL
          8'h1F: kc = K_BBX; // BBR1
          8'h20: kc = {A_JSR,  RM_M_ABS}; // JSR
          8'h21: kc = {A_AND,  RM_M_IZX}; // AND
          8'h22: kc = {A_NPR,  RM_M_IMM}; // NOP
          8'h23: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h24: kc = {A_BIT,  RM_M_ZP}; // BIT
          8'h25: kc = {A_AND,  RM_M_ZP}; // AND
          8'h26: kc = {A_ROL,  RM_M_ZP}; // ROL
          8'h27: kc = K_RMB; // RMB2
          8'h28: kc = {A_PLP,  RM_M_IMP}; // PLP
          8'h29: kc = {A_AND,  RM_M_IMM}; // AND
          8'h2A: kc = {A_ROLA, RM_M_ACC}; // ROL
          8'h2B: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h2C: kc = {A_BIT,  RM_M_ABS}; // BIT
          8'h2D: kc = {A_AND,  RM_M_ABS}; // AND
          8'h2E: kc = {A_ROL,  RM_M_ABS}; // ROL
          8'h2F: kc = K_BBX; // BBR2
          8'h30: kc = {A_BRX,  RM_M_REL}; // BMI
          8'h31: kc = {A_AND,  RM_M_IZY}; // AND
          8'h32: kc = {A_AND,  RM_M_ZPI}; // AND
          8'h33: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h34: kc = {A_BIT,  RM_M_ZPX}; // BIT
          8'h35: kc = {A_AND,  RM_M_ZPX}; // AND
          8'h36: kc = {A_ROL,  RM_M_ZPX}; // ROL
          8'h37: kc = K_RMB; // RMB3
          8'h38: kc = {A_SEC,  RM_M_IMP}; // SEC
          8'h39: kc = {A_AND,  RM_M_ABY}; // AND
          8'h3A: kc = {A_DECA, RM_M_ACC}; // DEC
          8'h3B: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h3C: kc = {A_BIT,  RM_M_ABX}; // BIT
          8'h3D: kc = {A_AND,  RM_M_ABX}; // AND
          8'h3E: kc = {A_ROL,  RM_M_ABX}; // ROL
          8'h3F: kc = K_BBX; // BBR3
          8'h40: kc = {A_RTI,  RM_M_IMP}; // RTI
          8'h41: kc = {A_EOR,  RM_M_IZX}; // EOR
          8'h42: kc = {A_NPR,  RM_M_IMM}; // NOP
          8'h43: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h44: kc = {A_NPR,  RM_M_ZP}; // NOP
          8'h45: kc = {A_EOR,  RM_M_ZP}; // EOR
          8'h46: kc = {A_LSR,  RM_M_ZP}; // LSR
          8'h47: kc = K_RMB; // RMB4
          8'h48: kc = {A_PHA,  RM_M_IMP}; // PHA
          8'h49: kc = {A_EOR,  RM_M_IMM}; // EOR
          8'h4A: kc = {A_LSRA, RM_M_ACC}; // LSR
          8'h4B: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h4C: kc = {A_JMP,  RM_M_ABS}; // JMP
          8'h4D: kc = {A_EOR,  RM_M_ABS}; // EOR
          8'h4E: kc = {A_LSR,  RM_M_ABS}; // LSR
          8'h4F: kc = K_BBX; // BBR4
          8'h50: kc = {A_BRX,  RM_M_REL}; // BVC
          8'h51: kc = {A_EOR,  RM_M_IZY}; // EOR
          8'h52: kc = {A_EOR,  RM_M_ZPI}; // EOR
          8'h53: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h54: kc = {A_NPR,  RM_M_ZPX}; // NOP
          8'h55: kc = {A_EOR,  RM_M_ZPX}; // EOR
          8'h56: kc = {A_LSR,  RM_M_ZPX}; // LSR
          8'h57: kc = K_RMB; // RMB5
          8'h58: kc = {A_CLI,  RM_M_IMP}; // CLI
          8'h59: kc = {A_EOR,  RM_M_ABY}; // EOR
          8'h5A: kc = {A_PHY,  RM_M_IMP}; // PHY
          8'h5B: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h5C: kc = {A_NPX,  RM_M_ABS}; // NOP
          8'h5D: kc = {A_EOR,  RM_M_ABX}; // EOR
          8'h5E: kc = {A_LSR,  RM_M_ABX}; // LSR
          8'h5F: kc = K_BBX; // BBR5
          8'h60: kc = {A_RTS,  RM_M_IMP}; // RTS
          8'h61: kc = {A_ADC,  RM_M_IZX}; // ADC
          8'h62: kc = {A_NPR,  RM_M_IMM}; // NOP
          8'h63: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h64: kc = {A_STZ,  RM_M_ZP}; // STZ
          8'h65: kc = {A_ADC,  RM_M_ZP}; // ADC
          8'h66: kc = {A_ROR,  RM_M_ZP}; // ROR
          8'h67: kc = K_RMB; // RMB6
          8'h68: kc = {A_PLA,  RM_M_IMP}; // PLA
          8'h69: kc = {A_ADC,  RM_M_IMM}; // ADC
          8'h6A: kc = {A_RORA, RM_M_ACC}; // ROR
          8'h6B: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h6C: kc = {A_JMP,  RM_M_IND}; // JMP
          8'h6D: kc = {A_ADC,  RM_M_ABS}; // ADC
          8'h6E: kc = {A_ROR,  RM_M_ABS}; // ROR
          8'h6F: kc = K_BBX; // BBR6
          8'h70: kc = {A_BRX,  RM_M_REL}; // BVS
          8'h71: kc = {A_ADC,  RM_M_IZY}; // ADC
          8'h72: kc = {A_ADC,  RM_M_ZPI}; // ADC
          8'h73: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h74: kc = {A_STZ,  RM_M_ZPX}; // STZ
          8'h75: kc = {A_ADC,  RM_M_ZPX}; // ADC
          8'h76: kc = {A_ROR,  RM_M_ZPX}; // ROR
          8'h77: kc = K_RMB; // RMB7
          8'h78: kc = {A_SEI,  RM_M_IMP}; // SEI
          8'h79: kc = {A_ADC,  RM_M_ABY}; // ADC
          8'h7A: kc = {A_PLY,  RM_M_IMP}; // PLY
          8'h7B: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h7C: kc = {A_JMP,  RM_M_ABX}; // JMP
          8'h7D: kc = {A_ADC,  RM_M_ABX}; // ADC
          8'h7E: kc = {A_ROR,  RM_M_ABX}; // ROR
          8'h7F: kc = K_BBX; // BBR7
          8'h80: kc = {A_BRX,  RM_M_REL}; // BRA
          8'h81: kc = {A_STA,  RM_M_IZX}; // STA
          8'h82: kc = {A_NPR,  RM_M_IMM}; // NOP
          8'h83: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h84: kc = {A_STY,  RM_M_ZP}; // STY
          8'h85: kc = {A_STA,  RM_M_ZP}; // STA
          8'h86: kc = {A_STX,  RM_M_ZP}; // STX
          8'h87: kc = K_SMB; // SMB0
          8'h88: kc = {A_DEY,  RM_M_IMP}; // DEY
          8'h89: kc = {A_BTI,  RM_M_IMM}; // BIT
          8'h8A: kc = {A_TXA,  RM_M_IMP}; // TXA
          8'h8B: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h8C: kc = {A_STY,  RM_M_ABS}; // STY
          8'h8D: kc = {A_STA,  RM_M_ABS}; // STA
          8'h8E: kc = {A_STX,  RM_M_ABS}; // STX
          8'h8F: kc = K_BBX; // BBS0
          8'h90: kc = {A_BRX,  RM_M_REL}; // BCC
          8'h91: kc = {A_STA,  RM_M_IZY}; // STA
          8'h92: kc = {A_STA,  RM_M_ZPI}; // STA
          8'h93: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h94: kc = {A_STY,  RM_M_ZPX}; // STY
          8'h95: kc = {A_STA,  RM_M_ZPX}; // STA
          8'h96: kc = {A_STX,  RM_M_ZPY}; // STX
          8'h97: kc = K_SMB; // SMB1
          8'h98: kc = {A_TYA,  RM_M_IMP}; // TYA
          8'h99: kc = {A_STA,  RM_M_ABY}; // STA
          8'h9A: kc = {A_TXS,  RM_M_IMP}; // TXS
          8'h9B: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'h9C: kc = {A_STZ,  RM_M_ABS}; // STZ
          8'h9D: kc = {A_STA,  RM_M_ABX}; // STA
          8'h9E: kc = {A_STZ,  RM_M_ABX}; // STZ
          8'h9F: kc = K_BBX; // BBS1
          8'hA0: kc = {A_LDY,  RM_M_IMM}; // LDY
          8'hA1: kc = {A_LDA,  RM_M_IZX}; // LDA
          8'hA2: kc = {A_LDX,  RM_M_IMM}; // LDX
          8'hA3: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'hA4: kc = {A_LDY,  RM_M_ZP}; // LDY
          8'hA5: kc = {A_LDA,  RM_M_ZP}; // LDA
          8'hA6: kc = {A_LDX,  RM_M_ZP}; // LDX
          8'hA7: kc = K_SMB; // SMB2
          8'hA8: kc = {A_TAY,  RM_M_IMP}; // TAY
          8'hA9: kc = {A_LDA,  RM_M_IMM}; // LDA
          8'hAA: kc = {A_TAX,  RM_M_IMP}; // TAX
          8'hAB: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'hAC: kc = {A_LDY,  RM_M_ABS}; // LDY
          8'hAD: kc = {A_LDA,  RM_M_ABS}; // LDA
          8'hAE: kc = {A_LDX,  RM_M_ABS}; // LDX
          8'hAF: kc = K_BBX; // BBS2
          8'hB0: kc = {A_BRX,  RM_M_REL}; // BCS
          8'hB1: kc = {A_LDA,  RM_M_IZY}; // LDA
          8'hB2: kc = {A_LDA,  RM_M_ZPI}; // LDA
          8'hB3: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'hB4: kc = {A_LDY,  RM_M_ZPX}; // LDY
          8'hB5: kc = {A_LDA,  RM_M_ZPX}; // LDA
          8'hB6: kc = {A_LDX,  RM_M_ZPY}; // LDX
          8'hB7: kc = K_SMB; // SMB3
          8'hB8: kc = {A_CLV,  RM_M_IMP}; // CLV
          8'hB9: kc = {A_LDA,  RM_M_ABY}; // LDA
          8'hBA: kc = {A_TSX,  RM_M_IMP}; // TSX
          8'hBB: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'hBC: kc = {A_LDY,  RM_M_ABX}; // LDY
          8'hBD: kc = {A_LDA,  RM_M_ABX}; // LDA
          8'hBE: kc = {A_LDX,  RM_M_ABY}; // LDX
          8'hBF: kc = K_BBX; // BBS3
          8'hC0: kc = {A_CPY,  RM_M_IMM}; // CPY
          8'hC1: kc = {A_CMP,  RM_M_IZX}; // CMP
          8'hC2: kc = {A_NPR,  RM_M_IMM}; // NOP
          8'hC3: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'hC4: kc = {A_CPY,  RM_M_ZP}; // CPY
          8'hC5: kc = {A_CMP,  RM_M_ZP}; // CMP
          8'hC6: kc = {A_DEC,  RM_M_ZP}; // DEC
          8'hC7: kc = K_SMB; // SMB4
          8'hC8: kc = {A_INY,  RM_M_IMP}; // INY
          8'hC9: kc = {A_CMP,  RM_M_IMM}; // CMP
          8'hCA: kc = {A_DEX,  RM_M_IMP}; // DEX
          8'hCB: kc = K_WAI; // WAI
          8'hCC: kc = {A_CPY,  RM_M_ABS}; // CPY
          8'hCD: kc = {A_CMP,  RM_M_ABS}; // CMP
          8'hCE: kc = {A_DEC,  RM_M_ABS}; // DEC
          8'hCF: kc = K_BBX; // BBS4
          8'hD0: kc = {A_BRX,  RM_M_REL}; // BNE
          8'hD1: kc = {A_CMP,  RM_M_IZY}; // CMP
          8'hD2: kc = {A_CMP,  RM_M_ZPI}; // CMP
          8'hD3: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'hD4: kc = {A_NPR,  RM_M_ZPX}; // NOP
          8'hD5: kc = {A_CMP,  RM_M_ZPX}; // CMP
          8'hD6: kc = {A_DEC,  RM_M_ZPX}; // DEC
          8'hD7: kc = K_SMB; // SMB5
          8'hD8: kc = {A_CLD,  RM_M_IMP}; // CLD
          8'hD9: kc = {A_CMP,  RM_M_ABY}; // CMP
          8'hDA: kc = {A_PHX,  RM_M_IMP}; // PHX
          8'hDB: kc = K_WAI; // STP
          8'hDC: kc = {A_NP4,  RM_M_ABS}; // NOP
          8'hDD: kc = {A_CMP,  RM_M_ABX}; // CMP
          8'hDE: kc = {A_DEC,  RM_M_ABX}; // DEC
          8'hDF: kc = K_BBX; // BBS5
          8'hE0: kc = {A_CPX,  RM_M_IMM}; // CPX
          8'hE1: kc = {A_SBC,  RM_M_IZX}; // SBC
          8'hE2: kc = {A_NPR,  RM_M_IMM}; // NOP
          8'hE3: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'hE4: kc = {A_CPX,  RM_M_ZP}; // CPX
          8'hE5: kc = {A_SBC,  RM_M_ZP}; // SBC
          8'hE6: kc = {A_INC,  RM_M_ZP}; // INC
          8'hE7: kc = K_SMB; // SMB6
          8'hE8: kc = {A_INX,  RM_M_IMP}; // INX
          8'hE9: kc = {A_SBC,  RM_M_IMM}; // SBC
          8'hEA: kc = {A_NOP,  RM_M_IMP}; // NOP
          8'hEB: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'hEC: kc = {A_CPX,  RM_M_ABS}; // CPX
          8'hED: kc = {A_SBC,  RM_M_ABS}; // SBC
          8'hEE: kc = {A_INC,  RM_M_ABS}; // INC
          8'hEF: kc = K_BBX; // BBS6
          8'hF0: kc = {A_BRX,  RM_M_REL}; // BEQ
          8'hF1: kc = {A_SBC,  RM_M_IZY}; // SBC
          8'hF2: kc = {A_SBC,  RM_M_ZPI}; // SBC
          8'hF3: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'hF4: kc = {A_NPR,  RM_M_ZPX}; // NOP
          8'hF5: kc = {A_SBC,  RM_M_ZPX}; // SBC
          8'hF6: kc = {A_INC,  RM_M_ZPX}; // INC
          8'hF7: kc = K_SMB; // SMB7
          8'hF8: kc = {A_SED,  RM_M_IMP}; // SED
          8'hF9: kc = {A_SBC,  RM_M_ABY}; // SBC
          8'hFA: kc = {A_PLX,  RM_M_IMP}; // PLX
          8'hFB: kc = {A_NPX,  RM_M_IMP}; // NOP
          8'hFC: kc = {A_NP4,  RM_M_ABS}; // NOP
          8'hFD: kc = {A_SBC,  RM_M_ABX}; // SBC
          8'hFE: kc = {A_INC,  RM_M_ABX}; // INC
          8'hFF: kc = K_BBX; // BBS7
        endcase
      end
    end
    else begin : g_nmos
      assign kc = '0;
    end
  endgenerate

  // HuC6280
  generate
    if (HUC) begin : g_huc
      always_comb begin
        unique case (opcode)
          8'h00: kh = {A_BRKC, RM_M_IMP}; // BRK
          8'h01: kh = {A_ORA,  RM_M_IZX}; // ORA
          8'h02: kh = {A_HSXY, RM_M_IMP}; // SXY
          8'h03: kh = {A_ST,   RM_M_IMM}; // ST0
          8'h04: kh = {A_TSBH, RM_M_ZP}; // TSB
          8'h05: kh = {A_ORA,  RM_M_ZP}; // ORA
          8'h06: kh = {A_ASL,  RM_M_ZP}; // ASL
          8'h07: kh = {A_RMB,  RM_M_ZP}; // RMB0
          8'h08: kh = {A_PHP,  RM_M_IMP}; // PHP
          8'h09: kh = {A_ORA,  RM_M_IMM}; // ORA
          8'h0A: kh = {A_ASLA, RM_M_ACC}; // ASL
          8'h0B: kh = {A_NDF, RM_M_IMP}; // -
          8'h0C: kh = {A_TSBH, RM_M_ABS}; // TSB
          8'h0D: kh = {A_ORA,  RM_M_ABS}; // ORA
          8'h0E: kh = {A_ASL,  RM_M_ABS}; // ASL
          8'h0F: kh = {A_BBX,  RM_M_BB}; // BBR0
          8'h10: kh = {A_BRXP, RM_M_REL}; // BPL
          8'h11: kh = {A_ORAP, RM_M_IZY}; // ORA
          8'h12: kh = {A_ORA,  RM_M_ZPI}; // ORA
          8'h13: kh = {A_ST,   RM_M_IMM}; // ST1
          8'h14: kh = {A_TRBH, RM_M_ZP}; // TRB
          8'h15: kh = {A_ORA,  RM_M_ZPX}; // ORA
          8'h16: kh = {A_ASL,  RM_M_ZPX}; // ASL
          8'h17: kh = {A_RMB,  RM_M_ZP}; // RMB1
          8'h18: kh = {A_CLC,  RM_M_IMP}; // CLC
          8'h19: kh = {A_ORA,  RM_M_ABY}; // ORA
          8'h1A: kh = {A_INCA, RM_M_ACC}; // INC
          8'h1B: kh = {A_NDF, RM_M_IMP}; // -
          8'h1C: kh = {A_TRBH, RM_M_ABS}; // TRB
          8'h1D: kh = {A_ORA,  RM_M_ABX}; // ORA
          8'h1E: kh = {A_ASL,  RM_M_ABX}; // ASL
          8'h1F: kh = {A_BBX,  RM_M_BB}; // BBR1
          8'h20: kh = {A_JSR,  RM_M_ABS}; // JSR
          8'h21: kh = {A_AND,  RM_M_IZX}; // AND
          8'h22: kh = {A_HSAX, RM_M_IMP}; // SAX
          8'h23: kh = {A_ST,   RM_M_IMM}; // ST2
          8'h24: kh = {A_BIT,  RM_M_ZP}; // BIT
          8'h25: kh = {A_AND,  RM_M_ZP}; // AND
          8'h26: kh = {A_ROL,  RM_M_ZP}; // ROL
          8'h27: kh = {A_RMB,  RM_M_ZP}; // RMB2
          8'h28: kh = {A_PLP,  RM_M_IMP}; // PLP
          8'h29: kh = {A_AND,  RM_M_IMM}; // AND
          8'h2A: kh = {A_ROLA, RM_M_ACC}; // ROL
          8'h2B: kh = {A_NDF, RM_M_IMP}; // -
          8'h2C: kh = {A_BIT,  RM_M_ABS}; // BIT
          8'h2D: kh = {A_AND,  RM_M_ABS}; // AND
          8'h2E: kh = {A_ROL,  RM_M_ABS}; // ROL
          8'h2F: kh = {A_BBX,  RM_M_BB}; // BBR2
          8'h30: kh = {A_BRXP, RM_M_REL}; // BMI
          8'h31: kh = {A_AND,  RM_M_IZY}; // AND
          8'h32: kh = {A_AND,  RM_M_ZPI}; // AND
          8'h33: kh = {A_NDF, RM_M_IMP}; // -
          8'h34: kh = {A_BIT,  RM_M_ZPX}; // BIT
          8'h35: kh = {A_AND,  RM_M_ZPX}; // AND
          8'h36: kh = {A_ROL,  RM_M_ZPX}; // ROL
          8'h37: kh = {A_RMB,  RM_M_ZP}; // RMB3
          8'h38: kh = {A_SEC,  RM_M_IMP}; // SEC
          8'h39: kh = {A_AND,  RM_M_ABY}; // AND
          8'h3A: kh = {A_DECA, RM_M_ACC}; // DEC
          8'h3B: kh = {A_NDF, RM_M_IMP}; // -
          8'h3C: kh = {A_BIT,  RM_M_ABX}; // BIT
          8'h3D: kh = {A_AND,  RM_M_ABX}; // AND
          8'h3E: kh = {A_ROL,  RM_M_ABX}; // ROL
          8'h3F: kh = {A_BBX,  RM_M_BB}; // BBR3
          8'h40: kh = {A_RTI,  RM_M_IMP}; // RTI
          8'h41: kh = {A_EOR,  RM_M_IZX}; // EOR
          8'h42: kh = {A_HSAY, RM_M_IMP}; // SAY
          8'h43: kh = {A_TMA,  RM_M_IMM}; // TMA
          8'h44: kh = {A_BSR,  RM_M_REL}; // BSR
          8'h45: kh = {A_EOR,  RM_M_ZP}; // EOR
          8'h46: kh = {A_LSR,  RM_M_ZP}; // LSR
          8'h47: kh = {A_RMB,  RM_M_ZP}; // RMB4
          8'h48: kh = {A_PHA,  RM_M_IMP}; // PHA
          8'h49: kh = {A_EOR,  RM_M_IMM}; // EOR
          8'h4A: kh = {A_LSRA, RM_M_ACC}; // LSR
          8'h4B: kh = {A_NDF, RM_M_IMP}; // -
          8'h4C: kh = {A_JMP,  RM_M_ABS}; // JMP
          8'h4D: kh = {A_EOR,  RM_M_ABS}; // EOR
          8'h4E: kh = {A_LSR,  RM_M_ABS}; // LSR
          8'h4F: kh = {A_BBX,  RM_M_BB}; // BBR4
          8'h50: kh = {A_BRXP, RM_M_REL}; // BVC
          8'h51: kh = {A_EOR,  RM_M_IZY}; // EOR
          8'h52: kh = {A_EOR,  RM_M_ZPI}; // EOR
          8'h53: kh = {A_TAM,  RM_M_IMM}; // TAM
          8'h54: kh = {A_CS,   RM_M_IMP}; // CSL
          8'h55: kh = {A_EOR,  RM_M_ZPX}; // EOR
          8'h56: kh = {A_LSR,  RM_M_ZPX}; // LSR
          8'h57: kh = {A_RMB,  RM_M_ZP}; // RMB5
          8'h58: kh = {A_CLI,  RM_M_IMP}; // CLI
          8'h59: kh = {A_EOR,  RM_M_ABY}; // EOR
          8'h5A: kh = {A_PHY,  RM_M_IMP}; // PHY
          8'h5B: kh = {A_NDF, RM_M_IMP}; // -
          8'h5C: kh = {A_NDF, RM_M_IMP}; // -
          8'h5D: kh = {A_EOR,  RM_M_ABX}; // EOR
          8'h5E: kh = {A_LSR,  RM_M_ABX}; // LSR
          8'h5F: kh = {A_BBX,  RM_M_BB}; // BBR5
          8'h60: kh = {A_RTS,  RM_M_IMP}; // RTS
          8'h61: kh = {A_ADCP, RM_M_IZX}; // ADC
          8'h62: kh = {A_CLA,  RM_M_IMP}; // CLA
          8'h63: kh = {A_NDF, RM_M_IMP}; // -
          8'h64: kh = {A_STZ,  RM_M_ZP}; // STZ
          8'h65: kh = {A_ADC,  RM_M_ZP}; // ADC
          8'h66: kh = {A_ROR,  RM_M_ZP}; // ROR
          8'h67: kh = {A_RMB,  RM_M_ZP}; // RMB6
          8'h68: kh = {A_PLA,  RM_M_IMP}; // PLA
          8'h69: kh = {A_ADC,  RM_M_IMM}; // ADC
          8'h6A: kh = {A_RORA, RM_M_ACC}; // ROR
          8'h6B: kh = {A_NDF, RM_M_IMP}; // -
          8'h6C: kh = {A_JMP,  RM_M_IND}; // JMP
          8'h6D: kh = {A_ADC,  RM_M_ABS}; // ADC
          8'h6E: kh = {A_ROR,  RM_M_ABS}; // ROR
          8'h6F: kh = {A_BBX,  RM_M_BB}; // BBR6
          8'h70: kh = {A_BRXP, RM_M_REL}; // BVS
          8'h71: kh = {A_ADC,  RM_M_IZY}; // ADC
          8'h72: kh = {A_ADC,  RM_M_ZPI}; // ADC
          8'h73: kh = {A_BLK,  RM_M_IMP}; // TII
          8'h74: kh = {A_STZ,  RM_M_ZPX}; // STZ
          8'h75: kh = {A_ADC,  RM_M_ZPX}; // ADC
          8'h76: kh = {A_ROR,  RM_M_ZPX}; // ROR
          8'h77: kh = {A_RMB,  RM_M_ZP}; // RMB7
          8'h78: kh = {A_SEI,  RM_M_IMP}; // SEI
          8'h79: kh = {A_ADC,  RM_M_ABY}; // ADC
          8'h7A: kh = {A_PLY,  RM_M_IMP}; // PLY
          8'h7B: kh = {A_NDF, RM_M_IMP}; // -
          8'h7C: kh = {A_JMP,  RM_M_ABX}; // JMP
          8'h7D: kh = {A_ADC,  RM_M_ABX}; // ADC
          8'h7E: kh = {A_ROR,  RM_M_ABX}; // ROR
          8'h7F: kh = {A_BBX,  RM_M_BB}; // BBR7
          8'h80: kh = {A_BRX,  RM_M_REL}; // BRA
          8'h81: kh = {A_STA,  RM_M_IZX}; // STA
          8'h82: kh = {A_CLX,  RM_M_IMP}; // CLX
          8'h83: kh = {A_TST,  RM_M_ZP}; // TST
          8'h84: kh = {A_STY,  RM_M_ZP}; // STY
          8'h85: kh = {A_STA,  RM_M_ZP}; // STA
          8'h86: kh = {A_STX,  RM_M_ZP}; // STX
          8'h87: kh = {A_SMB,  RM_M_ZP}; // SMB0
          8'h88: kh = {A_DEY,  RM_M_IMP}; // DEY
          8'h89: kh = {A_BIT,  RM_M_IMM}; // BIT
          8'h8A: kh = {A_TXA,  RM_M_IMP}; // TXA
          8'h8B: kh = {A_NDF, RM_M_IMP}; // -
          8'h8C: kh = {A_STY,  RM_M_ABS}; // STY
          8'h8D: kh = {A_STA,  RM_M_ABS}; // STA
          8'h8E: kh = {A_STX,  RM_M_ABS}; // STX
          8'h8F: kh = {A_BBX,  RM_M_BB}; // BBS0
          8'h90: kh = {A_BRXP, RM_M_REL}; // BCC
          8'h91: kh = {A_STA,  RM_M_IZY}; // STA
          8'h92: kh = {A_STA,  RM_M_ZPI}; // STA
          8'h93: kh = {A_TST,  RM_M_ABS}; // TST
          8'h94: kh = {A_STY,  RM_M_ZPX}; // STY
          8'h95: kh = {A_STA,  RM_M_ZPX}; // STA
          8'h96: kh = {A_STX,  RM_M_ZPY}; // STX
          8'h97: kh = {A_SMB,  RM_M_ZP}; // SMB1
          8'h98: kh = {A_TYA,  RM_M_IMP}; // TYA
          8'h99: kh = {A_STA,  RM_M_ABY}; // STA
          8'h9A: kh = {A_TXS,  RM_M_IMP}; // TXS
          8'h9B: kh = {A_NDF, RM_M_IMP}; // -
          8'h9C: kh = {A_STZ,  RM_M_ABS}; // STZ
          8'h9D: kh = {A_STA,  RM_M_ABX}; // STA
          8'h9E: kh = {A_STZ,  RM_M_ABX}; // STZ
          8'h9F: kh = {A_BBX,  RM_M_BB}; // BBS1
          8'hA0: kh = {A_LDY,  RM_M_IMM}; // LDY
          8'hA1: kh = {A_LDA,  RM_M_IZX}; // LDA
          8'hA2: kh = {A_LDX,  RM_M_IMM}; // LDX
          8'hA3: kh = {A_TST,  RM_M_ZPX}; // TST
          8'hA4: kh = {A_LDY,  RM_M_ZP}; // LDY
          8'hA5: kh = {A_LDA,  RM_M_ZP}; // LDA
          8'hA6: kh = {A_LDX,  RM_M_ZP}; // LDX
          8'hA7: kh = {A_SMB,  RM_M_ZP}; // SMB2
          8'hA8: kh = {A_TAY,  RM_M_IMP}; // TAY
          8'hA9: kh = {A_LDA,  RM_M_IMM}; // LDA
          8'hAA: kh = {A_TAX,  RM_M_IMP}; // TAX
          8'hAB: kh = {A_NDF, RM_M_IMP}; // -
          8'hAC: kh = {A_LDY,  RM_M_ABS}; // LDY
          8'hAD: kh = {A_LDA,  RM_M_ABS}; // LDA
          8'hAE: kh = {A_LDX,  RM_M_ABS}; // LDX
          8'hAF: kh = {A_BBX,  RM_M_BB}; // BBS2
          8'hB0: kh = {A_BRXP, RM_M_REL}; // BCS
          8'hB1: kh = {A_LDA,  RM_M_IZY}; // LDA
          8'hB2: kh = {A_LDA,  RM_M_ZPI}; // LDA
          8'hB3: kh = {A_TST,  RM_M_ABX}; // TST
          8'hB4: kh = {A_LDY,  RM_M_ZPX}; // LDY
          8'hB5: kh = {A_LDA,  RM_M_ZPX}; // LDA
          8'hB6: kh = {A_LDX,  RM_M_ZPY}; // LDX
          8'hB7: kh = {A_SMB,  RM_M_ZP}; // SMB3
          8'hB8: kh = {A_CLV,  RM_M_IMP}; // CLV
          8'hB9: kh = {A_LDA,  RM_M_ABY}; // LDA
          8'hBA: kh = {A_TSX,  RM_M_IMP}; // TSX
          8'hBB: kh = {A_NDF, RM_M_IMP}; // -
          8'hBC: kh = {A_LDY,  RM_M_ABX}; // LDY
          8'hBD: kh = {A_LDA,  RM_M_ABX}; // LDA
          8'hBE: kh = {A_LDX,  RM_M_ABY}; // LDX
          8'hBF: kh = {A_BBX,  RM_M_BB}; // BBS3
          8'hC0: kh = {A_CPY,  RM_M_IMM}; // CPY
          8'hC1: kh = {A_CMP,  RM_M_IZX}; // CMP
          8'hC2: kh = {A_CLY,  RM_M_IMP}; // CLY
          8'hC3: kh = {A_BLK,  RM_M_IMP}; // TDD
          8'hC4: kh = {A_CPY,  RM_M_ZP}; // CPY
          8'hC5: kh = {A_CMP,  RM_M_ZP}; // CMP
          8'hC6: kh = {A_DEC,  RM_M_ZP}; // DEC
          8'hC7: kh = {A_SMB,  RM_M_ZP}; // SMB4
          8'hC8: kh = {A_INY,  RM_M_IMP}; // INY
          8'hC9: kh = {A_CMP,  RM_M_IMM}; // CMP
          8'hCA: kh = {A_DEX,  RM_M_IMP}; // DEX
          8'hCB: kh = {A_NDF, RM_M_IMP}; // -
          8'hCC: kh = {A_CPY,  RM_M_ABS}; // CPY
          8'hCD: kh = {A_CMP,  RM_M_ABS}; // CMP
          8'hCE: kh = {A_DEC,  RM_M_ABS}; // DEC
          8'hCF: kh = {A_BBX,  RM_M_BB}; // BBS4
          8'hD0: kh = {A_BRX,  RM_M_REL}; // BNE
          8'hD1: kh = {A_CMP,  RM_M_IZY}; // CMP
          8'hD2: kh = {A_CMP,  RM_M_ZPI}; // CMP
          8'hD3: kh = {A_BLK,  RM_M_IMP}; // TIN
          8'hD4: kh = {A_CS,   RM_M_IMP}; // CSH
          8'hD5: kh = {A_CMP,  RM_M_ZPX}; // CMP
          8'hD6: kh = {A_DEC,  RM_M_ZPX}; // DEC
          8'hD7: kh = {A_SMB,  RM_M_ZP}; // SMB5
          8'hD8: kh = {A_CLD,  RM_M_IMP}; // CLD
          8'hD9: kh = {A_CMP,  RM_M_ABY}; // CMP
          8'hDA: kh = {A_PHX,  RM_M_IMP}; // PHX
          8'hDB: kh = {A_NDF, RM_M_IMP}; // -
          8'hDC: kh = {A_NDF, RM_M_IMP}; // -
          8'hDD: kh = {A_CMP,  RM_M_ABX}; // CMP
          8'hDE: kh = {A_DEC,  RM_M_ABX}; // DEC
          8'hDF: kh = {A_BBX,  RM_M_BB}; // BBS5
          8'hE0: kh = {A_CPX,  RM_M_IMM}; // CPX
          8'hE1: kh = {A_SBC,  RM_M_IZX}; // SBC
          8'hE2: kh = {A_NDF, RM_M_IMP}; // -
          8'hE3: kh = {A_BLK,  RM_M_IMP}; // TIA
          8'hE4: kh = {A_CPX,  RM_M_ZP}; // CPX
          8'hE5: kh = {A_SBC,  RM_M_ZP}; // SBC
          8'hE6: kh = {A_INC,  RM_M_ZP}; // INC
          8'hE7: kh = {A_SMB,  RM_M_ZP}; // SMB6
          8'hE8: kh = {A_INX,  RM_M_IMP}; // INX
          8'hE9: kh = {A_SBC,  RM_M_IMM}; // SBC
          8'hEA: kh = {A_NOP,  RM_M_IMP}; // NOP
          8'hEB: kh = {A_NDF, RM_M_IMP}; // -
          8'hEC: kh = {A_CPX,  RM_M_ABS}; // CPX
          8'hED: kh = {A_SBC,  RM_M_ABS}; // SBC
          8'hEE: kh = {A_INC,  RM_M_ABS}; // INC
          8'hEF: kh = {A_BBX,  RM_M_BB}; // BBS6
          8'hF0: kh = {A_BRXP, RM_M_REL}; // BEQ
          8'hF1: kh = {A_SBC,  RM_M_IZY}; // SBC
          8'hF2: kh = {A_SBC,  RM_M_ZPI}; // SBC
          8'hF3: kh = {A_BLK,  RM_M_IMP}; // TAI
          8'hF4: kh = {A_SET,  RM_M_IMP}; // SET
          8'hF5: kh = {A_SBC,  RM_M_ZPX}; // SBC
          8'hF6: kh = {A_INC,  RM_M_ZPX}; // INC
          8'hF7: kh = {A_SMB,  RM_M_ZP}; // SMB7
          8'hF8: kh = {A_SED,  RM_M_IMP}; // SED
          8'hF9: kh = {A_SBC,  RM_M_ABY}; // SBC
          8'hFA: kh = {A_PLX,  RM_M_IMP}; // PLX
          8'hFB: kh = {A_NDF, RM_M_IMP}; // -
          8'hFC: kh = {A_NDF, RM_M_IMP}; // -
          8'hFD: kh = {A_SBC,  RM_M_ABX}; // SBC
          8'hFE: kh = {A_INC,  RM_M_ABX}; // INC
          8'hFF: kh = {A_BBX,  RM_M_BB}; // BBS7
        endcase
      end
    end
  endgenerate

  always_comb begin
    d         = dec_t'(k);
    if (CMOS) d = dec_t'(kc);
    if (HUC) d = dec_t'(kh);
    row.grp   = d.a.grp;
    row.cls   = d.a.cls;
    row.mode  = d.mode;
    row.bytes = rm6502_bytes(d.mode);
    if (CMOS) row.bytes = rm6502_bytes_cmos(d.mode);
    row.alu   = d.a.alu;
    row.rmw   = d.a.rmw;
    row.rd    = d.a.rd;
    row.wr    = d.a.wr;
    row.fl    = d.a.fl;
    row.fk    = d.a.fk;
    // the eight branches sit at 10, 30 ... F0: the identity is in the top three bits
    row.br    = rm6502_br_e'(opcode[7:5]);
  end

endmodule
