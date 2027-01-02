# PSFPGA for MiSTer

PlayStation FPGA core for [MiSTer](https://github.com/MiSTer-devel), based on the original
[PS-FPGA project](https://github.com/PS-FPGA/ps-fpga).

PS-FPGA was an independent attempt to recreate the Sony PlayStation in FPGA hardware. It was developed
for the Xilinx Artix-7, but the project was never finished.

This project continues that work: it completes the missing parts and adapts the design to the MiSTer
platform, for historical, educational and preservation purposes. The aim is to keep the original
architecture while improving hardware accuracy, game compatibility, performance and FPGA resource usage.

## Project origins

| Source | Parts used in this core |
|---|---|
| [PS-FPGA](https://github.com/PS-FPGA/ps-fpga) / ultraembedded | CPU, system architecture, caches, DMA controller, timers, interrupts, SIO and controller port |
| [Laxer3a](https://github.com/Laxer3a) / Laxer3a (Romain Piquois) | GPU, GTE, SPU and MDEC |
| [PSX_MiSTer](https://github.com/MiSTer-devel/PSX_MiSTer) / Robert Peip | Reference for the external bus timing, memory cards and pads; HPS interface |
| This project | MiSTer integration: SDRAM / DDR3 controllers, CD-ROM, video output, device adapters, pad emulation, memory cards, top level |

## Features

MiSTer options (OSD):
- CD images in `.cue` / `.chd` format
- System type: Auto, NTSC-U, NTSC-J, PAL
- Two controller ports: DualShock, Digital or Analog
- Two memory cards (`.mcd`), with optional autosave
- Video: aspect ratio, integer scaling, Weave / Bob deinterlacing, 480i sync for HDMI
- Audio: stereo mix, reverb on/off
- CD lid open/close, CD fast seek
- VRAM viewer

## Hardware requirements

- **One or two SDRAM modules** (32 MB or larger)

DualSDRAM runs slightly faster than single SDRAM (about 4 % on average in RAM tests, depending on
how often the game accesses main RAM). In the DualSDRAM build the CPU and the SPU each have their
own SDRAM module, so they never compete for memory. With single SDRAM they share one module.

## Usage

- The core uses its own name, `PSFPGA`, and requires a modified version of Main_MiSTer (`MiSTer_PSFPGA`).
- Copy `MiSTer_PSFPGA` to the root of your MiSTer SD card alongside the original `MiSTer` executable.
- Add the following section to `MiSTer.ini`:

  ```ini
  [PSFPGA]
  main=MiSTer_PSFPGA
  ```

- Games, BIOS files and memory cards are shared with the official PlayStation core using the existing `games/PSX` and `saves/PSX` directories. No additional copies are required.
- Core settings and controller mappings are stored separately, allowing PSFPGA and the official PSX core to coexist independently.
- A PlayStation BIOS is required and is not included. BIOS filenames and locations are the same as for the official [PSX core](https://github.com/MiSTer-devel/PSX_MiSTer).
- Supported CD image formats: `.cue` / `.chd`.

## License

GNU General Public License v2 or later. See the headers of the source files; original license headers
of the PS-FPGA and PSX_MiSTer files are kept.
