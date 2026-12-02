<div align="center">

<img src="docs/readme/icon.png" width="128" alt="FilmLab icon">

# FilmLab

**A film darkroom for the Mac.**<br>
Open a RAW, pick a film, get a print.

[![Latest release](https://img.shields.io/github/v/release/xiaoxu777/FilmLab?display_name=release&label=latest&color=e8a040)](https://github.com/xiaoxu777/FilmLab/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-555)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-only-555)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-555)](license/LICENSE)

**English** · [简体中文](README.zh-CN.md)

<br>

<a href="https://github.com/xiaoxu777/FilmLab/releases/latest"><img src="https://img.shields.io/badge/Download-for%20macOS-e8a040?style=for-the-badge&logo=apple&logoColor=white" height="44" alt="Download FilmLab for macOS"></a>

<br><br>

<img src="docs/readme/hero.jpg" width="100%" alt="FilmLab with a CineStill 800T film edge and a date back">

</div>

## Four steps

<p align="center">
<img src="docs/readme/steps.webp" width="100%" alt="Import, pick a film, add the film look, export">
</p>

1. **Import** from a card or a folder.
2. **Pick a film.** Hold Space to see the original.
3. **Add the film look:** film edge, date back, signature.
4. **Export** for where it's going. The size is set for you.

## One photo, three films

<table>
<tr>
<td width="33%"><img src="docs/readme/film-portra-400vc.jpg" alt="Portra 400VC"></td>
<td width="33%"><img src="docs/readme/film-velvia-50.jpg" alt="Velvia 50"></td>
<td width="33%"><img src="docs/readme/film-delta-400.jpg" alt="Delta 400"></td>
</tr>
<tr>
<td align="center">Portra 400VC</td>
<td align="center">Velvia 50</td>
<td align="center">Delta 400</td>
</tr>
</table>

Not a LUT. Light goes through the film's dye layers and then the paper's, with grain and halation,
at full resolution in about a second.

## A closer look

<table>
<tr>
<td width="50%"><img src="docs/readme/develop.jpg" alt="Develop: film and paper"></td>
<td width="50%"><img src="docs/readme/black-and-white.jpg" alt="Black and white film"></td>
</tr>
<tr>
<td align="center"><b>Develop</b><br>Pick a film and a paper</td>
<td align="center"><b>Black and white</b><br>Ilford, Kodak and more</td>
</tr>
<tr>
<td width="50%"><img src="docs/readme/export.jpg" alt="Export by platform"></td>
<td width="50%"><img src="docs/readme/phone-preview.jpg" alt="Phone preview of the post"></td>
</tr>
<tr>
<td align="center"><b>Export</b><br>WeChat, Instagram, Weibo, RED…</td>
<td align="center"><b>Phone preview</b><br>See the post before you send it</td>
</tr>
</table>

- **Five modes:** Library · Develop · Grade · Personalize · Export.
- **Simple | Pro:** a few choices, or every control.
- **Film edges:** 135, half frame, XPan, Super 8, 645 to 6×17.
- **Watermarks:** text, handwriting, PNG, or your signature.
- **Your photos stay on your Mac.**
- **简体中文, 繁體中文, 日本語, English.**

## Download

Get the latest `.dmg` from **[Releases](https://github.com/xiaoxu777/FilmLab/releases/latest)**.
Needs macOS 14 or later on Apple silicon. FilmLab updates itself from there on.

## Build

Xcode 27 or later with its Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`).

```bash
# the engine and its resources: once, and after any change under engine/
app/SpektraLab/tools/build_engine_mac.sh
cd app/SpektraLab
# the Xcode project, generated from the source tree
python3 gen_project.py
# the Release app
zsh tools/filmlab_build.sh
# copies it to /Applications (quits a running FilmLab)
zsh tools/install_filmlab.sh
# optional: a DMG
zsh tools/filmlab_dmg.sh
```

## Credits

FilmLab stands on two projects, with thanks:

- **[SpektraLab](https://github.com/JamesQiu2005/SpektraLab)** by JamesQiu2005 (Hanze Qiu),
  GPL-3.0-or-later. FilmLab began as a modified version of SpektraLab; its engine, its
  catalog and much of its app are SpektraLab's work.
- **[spektrafilm](https://github.com/andreavolpato/spektrafilm)** by Andrea Volpato,
  GPL-3.0-or-later. The film simulation, the measured film and paper profiles and the print and
  scan model are spektrafilm's. The profiles and the LUTs baked from them are CC BY-SA 4.0.

FilmLab is not affiliated with or endorsed by either project.

## Licence

GPL-3.0-or-later (`license/LICENSE`). The spektrafilm profiles, the LUTs and their direct
derivatives are CC BY-SA 4.0 (`license/SPEKTRAFILM_LICENSE.txt`). What FilmLab is derived from and
what it changed: `license/NOTICE.md`. Other components (metal-cpp, spklib, LibRaw) are listed there
with their licences.
