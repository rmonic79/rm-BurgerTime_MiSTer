# rmBurgerTime_MiSTer

FPGA core for the Data East boards of 1981-83 run by MAME's `btime` driver — Burger Time and its family — targeting
the [MiSTer FPGA](https://github.com/MiSTer-devel) platform (Terasic DE10-Nano).

One core, 25 games on 14 boards — the board is selected by the MRA:

| Game | Year | Manufacturer | Sets (MRA) |
|------|------|--------------|------------|
| **Burger Time** | 1982 | Data East | Data East set 1; alternatives: Data East set 2, Data East USA, Midway, Cook Race (bootleg) |
| **Lock'n'Chase** | 1981 | Data East | Lock'n'Chase |
| **Treasure Island** | 1981 | Data East | Treasure Island |
| **Zoar** | 1982 | Data East USA | Zoar |
| **Disco No.1** | 1982 | Data East | Disco No.1; alternative: Rev.F |
| **Pro Tennis** | 1982 | Data East | Japan; alternative: Tennis (bootleg) |
| **Burnin' Rubber / Bump 'n' Jump** | 1982 | Data East | Burnin' Rubber; alternatives: Bump 'n' Jump, Bump 'n' Jump (Midway), Car Action (bootleg, sets 1 and 2) |
| **Super Doubles Tennis** | 1983 | Data East | Super Doubles Tennis |
| **World Tennis** | 1982 | bootleg | World Tennis |
| **Minky Monkey** | 1982 | Technos Japan / Roller Tron | Minky Monkey; alternative: Japan |
| **Scrambled Egg / Eggs** | 1983 | Technos Japan | Scrambled Egg; alternative: Eggs (USA, Universal license) |
| **Dommy** | 1983 | Technos Japan | Dommy |
| **Rock Duck** | 1983 | Datel SAS | Rock Duck (prototype?) |

The hardware is reimplemented in SystemVerilog from the MAME reference (`dataeast/btime.cpp`) and from observation of
real PCB behavior.

## Status

**Version 1.0**. Every game of the driver is playable. Feedback is welcome.

## Features

### Rotation, for every kind of screen

These games are vertical. The core lets you play them upright on any screen, without giving up the 15 kHz picture.

- **CRT Rotate** — on a horizontal CRT the game comes out **already turned by 90 degrees** (CCW or CW), at 15 kHz,
  **without a frame buffer**: a second renderer draws the game column by column, one game column per CRT line, one
  line ahead. No frame of delay, no tearing, and the right 15:16 shape on the tube.
- **HDMI Rotate** (CCW, CW) through the frame buffer, which **never touches the analog output**: the HDMI picture can
  be turned while the CRT keeps the native picture, or its own CRT Rotate.
- **Flip 180**, for a cabinet with the monitor mounted upside down; it also works together with CRT Rotate.
- Integer scaling stays valid when the picture is turned: the visible area is square.

### The right shape

- **Aspect ratio from the real raster** — the pixel clock, the active pixels and the lines of the board on a 15 kHz
  tube: **16:15** for the 240×240 boards and **256:225** for Zoar and the Bump 'n' Jump family, shown at their full
  256-pixel width. Not a fixed 4:3, which makes these games about 26 % too tall when turned.

### CRT Adjust

- H-Size, H-Position, V-Shift and V-Size of the analog picture, with **PVM** and **Cabinet** modes, and the HSync
  position (**Board** or **Shifted**) for monitors that need it. HDMI is not affected.

### Accuracy

- Both CPUs on **rm6502**, the author's own 6502 core, **cycle accurate**. The encrypted opcode fetch of the Data East
  CPU boards is done in the FPGA, with the rule of each board chosen at run time: the MRAs use the **MAME sets as they
  are**.
- Sound on **rmAY38910**, the author's own AY-3-8910 of the rmYamahaSSG_PSG family, two per board, with the levels
  **matched to the output of MAME, sound by sound**.
- One core for all **25 games on 14 boards**, every ROM and RAM in block RAM: **no SDRAM module needed**.

### Treasure Island, playable

MAME marks *Treasure Island* (Data East, 1981) as **not working**: the background is wrong and the game fails as you
play. On this core it plays. Both faults were worked out from the game program itself:

- **The background.** The map has **16 pages**, not 4: one group of four per level, chosen by two bits of the
  background register, and the page follows the scroll (scroll high byte plus carry). The program keeps its own copy
  of the map and computes the page under each object this way; the picture now sits where the program expects it.
- **Four illegal opcodes.** At four places the program holds an undocumented opcode where it needs a `BIT`. MAME
  corrects one of them; all four sit in the same instruction sequence that holds `BIT` everywhere else, and without
  the fix one of them writes through a pointer to addresses that do not exist. The core reads `BIT` there, in the
  FPGA: the ROMs stay the MAME set as it is.

The dump has not been confirmed on more than one board, so a bad dump is still possible: those four bytes are the only
illegal opcodes in all the code the game runs.

### Play and pause

- **Savestates** on every game: 32 slots, Alt-F1 save, F1 restore.
- **Pause button** on the joystick; the pause overlay shows the supporters, or with **Clean Pause** only the dimmed
  picture.
- **Audio mixer** per chip, layer toggles, DIP switches from the MRA.

## Screenshots

| | |
|---|---|
| ![Burger Time](docs/btime_gameplay.png) | ![Lock'n'Chase](docs/lnc_gameplay.png) |
| Burger Time | Lock'n'Chase |
| ![Treasure Island](docs/tisland_gameplay.png) | ![Zoar](docs/zoar_gameplay.png) |
| Treasure Island | Zoar |
| ![Bump 'n' Jump](docs/bnj_gameplay.png) | ![Disco No.1](docs/disco_gameplay.png) |
| Bump 'n' Jump | Disco No.1 |
| ![Pro Tennis](docs/protenn_gameplay.png) | ![Minky Monkey](docs/mmonkey_gameplay.png) |
| Pro Tennis | Minky Monkey |
| ![Eggs](docs/eggs_gameplay.png) | ![Dommy](docs/dommy_gameplay.png) |
| Eggs | Dommy |

## Hardware emulated

| Component | |
|-----------|---|
| Main CPU | 6502 (rm6502, NMOS) at 1.5 MHz, 750 kHz on Disco No.1, Pro Tennis and the Bump 'n' Jump family; opcode-fetch rule of the board: Data East CPU-7 (Burger Time, Treasure Island, Zoar, Disco No.1, Pro Tennis), the other rule (Lock'n'Chase, World Tennis, Minky Monkey, Cook Race, the Bump 'n' Jump family, Super Doubles Tennis), none (Scrambled Egg, Eggs, Dommy, Rock Duck) |
| Sound CPU | 6502 (rm6502, NMOS) at 500 kHz; none on Scrambled Egg, Eggs, Dommy and Rock Duck |
| Sound | 2× AY-3-8910 (rmAY38910) at 1.5 MHz, 3 MHz on Zoar |
| Characters | 8×8, 3 bpp |
| Sprites | 16×16, 3 bpp |
| Background | tile maps from ROM (Burger Time, Zoar, Treasure Island), 8×8 tiles from RAM (Cook Race), scrolling bitmap (Bump 'n' Jump family) |
| Screen | vertical, 240×240; 256×240 on Zoar and the Bump 'n' Jump family |

Memory: every ROM and RAM of the boards in block RAM; DDR3 only for the savestates. No SDRAM module needed.

## OSD options

- **Savestate**: 32 slots; Alt-F1 save, F1 restore (also from the OSD)
- **Video**: aspect ratio (Original = from the raster), scaling, **Rotate** (HDMI: CCW, CW), **Flip 180**
- **CRT Adjust**: H-Size, H-Position, V-Shift, V-Size, V-Size mode (PVM / Cabinet), HSync (Board / Shifted),
  **CRT Rotate** (CCW, CW)
- **Clean Pause** and pause overlay
- **Layer toggles**: background, characters, sprites
- **Audio Mixer**: AY-3-8910 #1, AY-3-8910 #2 — *Default*, *Mute* or 25%–1000%
- **DIP switches**, Reset
- Controls: joystick, one button, Start, Coin, Pause, Start 2P, Coin 2P; two players

## Hardware requirements

- Terasic DE10-Nano
- No SDRAM module needed
- MiSTer I/O board recommended; works on HDMI and on CRTs through the analog video output

## Running on MiSTer

### With Update All (recommended)

All the `rm` cores are published in a custom database for the MiSTer
Downloader, [rmcores](https://github.com/rmonic79/rmcores). Add these two lines
at the end of `downloader.ini`, in the root of the SD card, then run Update All:

```ini
[rmonic79/rmcores]
db_url = https://raw.githubusercontent.com/rmonic79/rmcores/db/db.json.zip
```

Update All then installs this core and keeps it up to date together with the
other `rm` cores: the MRA files go to `_Arcade/_rmCores/`, the cores to
`_Arcade/cores/`. The ROMs are still yours to provide (step 3 below).

### Manually

The [releases/](releases/) folder contains the parent MRAs and a prebuilt RBF; the other sets are in
[releases/_alternatives/](releases/_alternatives/):

- `rm Burger Time (Data East set 1).mra`, `rm Lock'n'Chase.mra`, `rm Treasure Island (Data East).mra`, `rm Zoar.mra`,
  `rm Disco No.1.mra`, `rm Pro Tennis (Japan).mra`, `rm Burnin' Rubber.mra`, `rm Super Doubles Tennis.mra`,
  `rm World Tennis.mra`, `rm Minky Monkey.mra`, `rm Scrambled Egg.mra`, `rm Dommy.mra`, `rm Rock Duck (prototype).mra`
  — parent MRAs
- `rmBurgerTime_YYYYMMDD.rbf` — prebuilt bitstream
- `_alternatives/_rm Burger Time/` — Data East set 2, Data East USA, Midway, Cook Race
- `_alternatives/_rm Burnin' Rubber/` — Bump 'n' Jump, Bump 'n' Jump (Midway), Car Action (sets 1 and 2)
- `_alternatives/_rm Disco No.1/` — Rev.F
- `_alternatives/_rm Pro Tennis/` — Tennis (bootleg)
- `_alternatives/_rm Minky Monkey/` — Japan
- `_alternatives/_rm Scrambled Egg/` — Eggs (USA)

Steps:

1. Copy the `.rbf` to `_Arcade/cores/` on the MiSTer SD card, renamed to
   `rmBurgerTime.rbf` — that is the name the MRAs look for.
2. Copy the `.mra` files to a folder under `_Arcade/` on the MiSTer SD card, and
   the `_alternatives/` folder alongside them if you want the other sets.
3. Provide your legally-owned MAME zips where the MRAs expect them (usually in `games/mame/`): `btime.zip`,
   `lnc.zip`, `tisland.zip`, `zoar.zip`, `disco.zip`, `protenn.zip`, `brubber.zip`, `sdtennis.zip`, `wtennis.zip`,
   `mmonkey.zip`, `scregg.zip`, `dommy.zip`, `rockduck.zip`. The other sets also need the zip of their own set
   (`btime2.zip`, `btime3.zip`, `btimem.zip`, `cookrace.zip`, `bnj.zip`, `bnjm.zip`, `caractn.zip`, `caractn2.zip`,
   `discof.zip`, `protennb.zip`, `mmonkeyj.zip`, `eggs.zip`).

The MRAs use the standard MAME sets as they are.

**ROMs are NOT included in this repository.** You must provide them yourself.

## Building from source

Requires Quartus Prime 17.0 (free Lite Edition).

```
Open rmBurgerTime.qpf in Quartus -> Processing -> Start Compilation
```

The bitstream is generated in `output_files/rmBurgerTime.rbf`.

## Repository layout

```
rmBurgerTime_MiSTer/
├── rtl/
│   ├── btime/       core RTL: top, video, rotation, palette, audio mixer, memories
│   ├── rm6502/      rm6502 — 6502 CPU (own)
│   ├── rmssg/       rmYamahaSSG_PSG library — AY-3-8910 (own)
│   ├── ss/          savestate infrastructure
│   ├── video/       pause overlay
│   └── pll/         PLL
├── sys/             MiSTer framework (Sorgelig / MiSTer-devel)
├── logo/            pause overlay assets (font, logo, supporter list)
├── releases/        bitstream and MRAs
├── docs/            in-game screenshots
├── rmBurgerTime.qpf / .qsf   Quartus project
├── Template.sv      top-level core wrapper
├── Template.sdc     timing constraints
└── files.qip        HDL file list
```

## Acknowledgements

- **Martin Donlon** ([wickerwaka](https://github.com/wickerwaka)) for the savestate infrastructure
  (Arcade-TaitoF2_MiSTer), adapted for this core.
- **Andrea Bogazzi** ([@asturur](https://github.com/asturur)) for the work on the CRT adjust module.
- The **MAMEDev team** for the invaluable reference on the Data East boards and the memory maps.
- **Sorgelig** and the **MiSTer-devel team** for the framework and Template.

## Support this project

If you enjoy this core and want to support its development:

- [Ko-fi](https://ko-fi.com/ibecerivideoludici) — one-time support
- [Patreon](https://www.patreon.com/IBeceriVideoludici) — monthly support
- [PayPal](https://www.paypal.me/IBeceriVideoludici) — one-time donation

## Follow

- [GitHub](https://github.com/rmonic79)
- [Twitch](https://twitch.tv/ibecerivideoludici) — live streams
- [YouTube](https://www.youtube.com/c/IBeceriVideoludici) — playlists and videos
- [X / Twitter](https://x.com/rmonic79)

## License

The RTL source code is provided as-is for educational and preservation purposes under
**GNU GPL v3 or later**. Original ROM data is not included; users must provide their own
legally obtained copies.

*Burger Time*, *Lock'n'Chase*, *Treasure Island*, *Zoar*, *Disco No.1*, *Pro Tennis*, *Burnin' Rubber* /
*Bump 'n' Jump*, *Super Doubles Tennis* © Data East, 1981-83. *Minky Monkey*, *Scrambled Egg* / *Eggs*, *Dommy*
© Technos Japan, 1982-83. *Rock Duck* © Datel SAS, 1983.
