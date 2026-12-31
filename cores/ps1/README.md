# RomRunner PS1

RomRunner's own PlayStation emulator. It is written in C from public hardware documentation (the R3000A manual, nocash's PSX-SPX) and contains no code from other emulators. Like the N64 core, it plugs into the app through the libretro API.

```
make          # build/romrunner_ps1_libretro.so (.dylib on macOS)
make test     # CPU, CD drive, sound, memory card and controller checks
make tools    # build/exerun: run a PS-EXE and print what it outputs
```

## Status

| Stage | Scope | State |
|---|---|---|
| 1 | R3000A CPU (load and branch delay slots, COP0 exceptions and interrupts, multiply/divide timing), memory map, DMA (all sync modes, linked lists, OTC), timers, GPU command framework, VRAM transfers, display output, PS-EXE loading | **done** |
| 2 | GPU rasteriser: polygons (flat, Gouraud, textured 4/8/15-bit, raw or modulated), the four semi-transparency modes, dithering, mask bit, texture window, CLUT cache, lines and poly-lines, rectangles with texture flip, 16-pixel VRAM copy buffer | **done**: all 11 drawing tests match the console's VRAM pixel for pixel |
| 3 | GTE, the geometry coprocessor: all 22 commands with their flags and overflow behaviour | **done**: all 1,150 samples recorded on a console match |
| 4 | CD-ROM (`.cue`/`.bin` and `.iso` images, the drive's commands, XA and CD audio), SPU (24 ADPCM voices, envelopes, noise, pitch modulation, reverb), memory card, DualShock sticks, MDEC video | **first pass**: register-level checks pass; no commercial game has been tried yet |
| 5 | Speed: a recompiler for ARM64 and x86-64 | |

The machine is one plain struct (`src/ps1.h`), so save states are a single copy.

## BIOS

Games need a BIOS. The core looks in the system folder for a console BIOS dump (`scph5501.bin`, `scph1001.bin`, `scph7001.bin` and others) or `openbios.bin`, the free BIOS written from scratch by the pcsx-redux project (MIT); release builds of the app carry OpenBIOS (`tool/build_openbios.sh`). Without either, it answers the BIOS console-output calls itself, which is enough for test programs but not for games.

Not supported yet: `.chd`, `.pbp` and `.m3u` images, changing discs, a second memory card, and rumble.

## Test programs

CI runs JaCzekanski's [ps1-tests](https://github.com/JaCzekanski/ps1-tests) (MIT) twice on every push: without a BIOS and booted through OpenBIOS (built in CI from [pcsx-redux/nugget](https://github.com/pcsx-redux/nugget)). CI also makes a small disc image and boots it through OpenBIOS: CD drive, file system, SYSTEM.CNF and program. Each program prints `pass` / `fail` per check; any check listed in `test/suite_baseline.txt` or `test/suite_baseline_openbios.txt` that stops passing fails CI.

| | Checks passing |
|---|---|
| No BIOS | 53 of 60 |
| OpenBIOS | 68 of 75 |

Drawing tests are judged by their reference VRAM picture (from the test sources, `--refs`): the displayed area must match exactly. Rules worked out against those references are noted in `src/raster.c` (fill rule, interpolation rounding, line stepping, the X-flip offset, CLUT cache reloads). One test has a known unmatched area: `gpu/lines` never sets one vertex colour, so that segment shows the console's stack contents (skipped, see `IGNORE` in `test/suites.py`). The video decoder's pictures are compared within one step of 31 per channel: its transform is a step or two in 255 away from the console's on some pixels.

```
python3 test/suites.py --exerun build/exerun --tests <unzipped tests.zip> --refs <ps1-tests checkout> [--bios openbios.bin] --baseline test/suite_baseline.txt
```
