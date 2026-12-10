# Filmic App

Automated one-click RAW film emulation engine and cross-platform architecture (Windows, macOS, and iOS), built on Andrea Volpato's physically-based spectral simulator [**spektrafilm**](https://github.com/andreavolpato/agx-emulsion) (`GPLv3`).

## Features

- **Scene-Referred RAW Pipeline (`filmic/tone.py`):**
  - Linear 16-bit ACES2065-1 RAW decoding via `rawpy` (LibRaw) so Sony (`.ARW`), Leica (`.DNG`), Canon, Nikon, Fuji, and Apple ProRAW files react identically to every recipe.
  - **Automatic Lens Correction (`lensfunpy`):** Fixes barrel distortion, vignetting (including fixed-lens cameras like Leica Q2), and chromatic aberration.
  - **EXIF `EV100` + Mood-Preserving Auto-Exposure:** Reads ISO, shutter speed, and aperture directly from EXIF so sunlit portraits with dark backgrounds are never misclassified as night scenes.
  - **Face-Priority Metering Toggle (`ON` / `OFF`):** Gently anchors backlit portrait skin tones without blowing skies—or toggle off for silhouettes and scene-metered contrast.
  - **Halo-Free Shadow Lift:** O(N) edge-preserving Guided Filter in log2-luminance (Darktable Tone Equalizer principle) opens deep shadows without HDR haloing while keeping rich blacks anchored.
- **18 Curated Physical Film Recipes (`filmic/presets.py`):**
  - *Subtle / Portrait:* `portra_400`, `portra_160`, `portra_800`, `portra_800_p1`, `fuji_400h`
  - *Warm / Everyday:* `gold_200`, `ultramax_400`, `superia_400`
  - *Vivid / Travel & Slide:* `ektar_100`, `velvia_100`, `provia_100f`, `ektachrome_100`, `kodachrome_64`
  - *Cinema / Optical:* `vision3_50d`, `vision3_250d`, `vision3_200t`, `cinestill_800t`
  - *Monochrome:* `ilford_hp5`
- **3-Step Optical Glow / Blur Control (`crisp` | `subtle` | `dreamy`):** Controls physical back-reflection halation, in-emulsion scatter, and Black Pro-Mist bloom.
- **Interactive Darkroom Comparison Gallery (`filmic/gallery.py`):** Standalone HTML/JS viewer with global preset switching, Optical Glow & Face Metering toggles, camera/condition filters, recipe inspector, and draggable before/after split-slider lightbox.

## Quickstart (macOS / Windows)

Requires Python 3.13 and [uv](https://docs.astral.sh/uv/).

```bash
# 1. Clone this repository
git clone https://github.com/huang-yuxi/filmic-app.git
cd filmic-app

# 2. Fetch upstream spektrafilm spectral runtime
git clone --depth 1 https://github.com/andreavolpato/agx-emulsion.git vendor/spektrafilm

# 3. Install Python dependencies
uv sync

# 4. List all 18 recipes
uv run python -m filmic.cli --list-stocks

# 5. Process a single RAW or a folder of RAWs
uv run python -m filmic.cli path/to/photo.dng --stock portra_400 --blur subtle --face-metering -o out/
```

## Architecture & iOS Roadmap

See the design docs under `docs/`:
- [docs/feasibility_and_plan.md](docs/feasibility_and_plan.md) — Cross-platform GPU architecture (`Rust + wgpu` / Metal / DX12), optical physics, and 4-phase build plan.
- [docs/product_and_recipes_design.md](docs/product_and_recipes_design.md) — **Capture Mode** (iPhone 60 FPS live Metal viewfinder with non-destructive dual RAW+Recipe capture) vs. **Edit & Batch Lab Mode** (PC, Mac, iPhone), plus complete recipe schema.

## License

GNU General Public License v3.0 (`GPLv3`), aligned with `spektrafilm`.
