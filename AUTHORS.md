# Authors and Credits

## rmBurgerTime_MiSTer core

**Author**: Umberto Parisi ([rmonic79](https://github.com/rmonic79))

The original RTL source files for the board logic (under `rtl/btime/`: top level, video and its rotation, palette,
audio mixer, memories), the pause overlay (`rtl/video/pause_*.sv`) and the savestate glue (`rtl/ss/ss_chip_slave.sv`,
`ss_ddr_gate.sv`, `raiden_ss_manager.sv`) are copyright Umberto Parisi and distributed under GNU GPL v3 or later. The
project wrapper `Template.sv` is by Umberto Parisi, derived from the MiSTer core template by Sorgelig (MiSTer-devel).

## Own components

The processor and the sound chip are separate projects by the same author. Each one has its own repository, with its
documentation and test benches.

| Component | Folder | Repository |
|-----------|--------|------------|
| **rm6502** — 6502 core (main and sound CPU, with the opcode-fetch option of the Data East boards) | `rtl/rm6502/` | [rmonic79/rm6502](https://github.com/rmonic79/rm6502) |
| **rmAY38910** — AY-3-8910 sound generator, built on `rmYM2149` | `rtl/rmssg/` | [rmonic79/rmYamahaSSG_PSG](https://github.com/rmonic79/rmYamahaSSG_PSG) |

## Third-party components

This core builds on top of excellent open-source projects. All third-party sources retain their original
copyright and license. The core as a whole is distributed under **GNU GPL v3 or later**.

| Component | Author | Project | License |
|-----------|--------|---------|---------|
| **Savestate infrastructure** — ssbus, memory_stream, save state adaptors (`rtl/ss/savestate.sv`, `savestate_ram.sv`, `savestate_ui.sv`, `memory_stream.sv`, `raiden_ddr_if.sv`; adapted by Umberto Parisi) | Martin Donlon ([wickerwaka](https://github.com/wickerwaka)) | [wickerwaka/Arcade-TaitoF2_MiSTer](https://github.com/wickerwaka/Arcade-TaitoF2_MiSTer) | GPL-3 |
| **sys/ framework** — MiSTer HPS/IO, OSD, video scaler, audio | Sorgelig (Alexey Melnikov) / MiSTer-devel, with files by Till Harbaum, Ludvig Strigeus, TEMLIB (`ascal.vhd`), Ultra-Embedded (`spdif.v`), bellwood420, Kitrinx, Grabulosaure, Mike Simone; Intel/Altera generated PLL files | [MiSTer-devel/Main_MiSTer](https://github.com/MiSTer-devel/Main_MiSTer) | per file: GPL-2.0-or-later, GPL-3.0-or-later, LGPL-3.0-or-later (`sd_card.sv`), TEMLIB free-use notice (`ascal.vhd`), Intel license (`pll_cfg/`) |

## Contributors

- **Andrea Bogazzi** ([@asturur](https://github.com/asturur)) — help with the CRT Adjust implementation.

## Reference

- **Data East arcade hardware of 1981-83**, the boards of MAME's `btime` driver: *Burger Time*, *Lock'n'Chase*,
  *Treasure Island*, *Zoar*, *Disco No.1*, *Pro Tennis*, *Burnin' Rubber* / *Bump 'n' Jump*, *Super Doubles
  Tennis*, and the Technos Japan and Datel boards on the same hardware (*Minky Monkey*, *Scrambled Egg* / *Eggs*,
  *Dommy*, *Rock Duck*). This FPGA core is a reimplementation from hardware documentation, MAME source code and
  observation of real hardware behavior. ROMs are **not** included and must be provided by the user.
- **MAME project** — invaluable reference for memory maps, timing and driver behavior.
  [mamedev/mame](https://github.com/mamedev/mame)
