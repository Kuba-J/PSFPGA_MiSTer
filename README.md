# PSFPGA for MiSTer

A PlayStation core for [MiSTer FPGA](https://github.com/MiSTer-devel), built on the
[PS-FPGA](https://github.com/PS-FPGA/ps-fpga) project.

PS-FPGA was an independent attempt to recreate the PlayStation in an FPGA. It was written for the
Xilinx Artix-7 and never finished. This project picks it up, adds the missing parts and brings it to
MiSTer. The aim is to keep the original architecture while improving accuracy, game compatibility
and FPGA resource usage.

## Features

- **CD images** in `.cue` and `.chd` format, with automatic disc change for multi-disc games
- **PS-X EXE** loading
- **Region:** automatic, NTSC-U, NTSC-J or PAL
- **Controllers:** two ports, each set to DualShock (with rumble), Digital, Analog or SNAC
- **Memory cards:** two `.mcd` cards with autosave, or a real card through SNAC
- **Video:** original or custom aspect ratio, integer scaling, Weave / Bob deinterlacing, 480i sync for HDMI
- **Audio:** stereo mix, reverb on / off
- **Extras:** CD fast seek, VRAM viewer

Save states are not supported.

## Requirements

- MiSTer with one or two SDRAM modules, 32 MB or larger
- `MiSTer_PSFPGA`, a modified version of Main_MiSTer
- a PlayStation BIOS (not included)

### Which build to use

| Build | SDRAM modules | Main RAM and sound RAM |
|---|---|---|
| `PSFPGA` | 1 | share one module |
| `PSFPGA_DualSDRAM` | 2 | one module each |

Both builds have the same features. DualSDRAM is slightly faster, about 4 % on average in RAM tests.

## Installation

1. Copy the `.rbf` file for your setup from [`releases`](releases) to the `_Console` folder of the SD card.
2. Copy `MiSTer_PSFPGA` from the same place to the root of the SD card, next to the original `MiSTer` file.
3. Add this to `MiSTer.ini`:

   ```ini
   [PSFPGA]
   main=MiSTer_PSFPGA
   ```

4. Put your games and BIOS in `games/PSX`. BIOS file names are the same as for the official
   [PSX core](https://github.com/MiSTer-devel/PSX_MiSTer).

Both cores can be installed side by side. They share `games/PSX` and `saves/PSX`, so nothing has to be
copied twice, while settings and controller mappings are kept separately.

## Usage

**Multi-disc games:** keep all discs in one folder. When the game asks for the next disc, choose *Load CD*
and select it. The core opens and closes the lid by itself and the game continues without a reset.
Loading a game from another folder resets the console.

**Memory cards:** with autosave on, changes are written to the SD card a few seconds after the game has
saved. Otherwise use *Save Memory Cards* in the menu before switching the MiSTer off.

**SNAC:** set *Pad 1* or *Pad 2* to SNAC. To use a real memory card, also set *SNAC Memory Card* to Real.

## Building

The core is built with Quartus 17.0.2. Open `PSFPGA.qpf` for the single SDRAM build or
`PSFPGA_DualSDRAM.qpf` for the dual one. The result is written to `output_files`.

## Project origins

| Source | Parts used in this core |
|---|---|
| [PS-FPGA](https://github.com/PS-FPGA/ps-fpga) / ultraembedded | CPU, system architecture, caches, DMA controller, timers, interrupts, SIO and controller port |
| [Laxer3a](https://github.com/Laxer3a) / Romain Piquois | GPU, GTE, SPU and MDEC |
| This project | CD-ROM, video output, external bus, pads, memory cards, SDRAM / DDR3 controllers, MiSTer integration |

## License

GNU General Public License v2 or later, see [LICENSE](LICENSE). Some files have their own license and
authors, given in their headers.
