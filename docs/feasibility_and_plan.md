# Automated RAW Film Emulation App — Feasibility & Architecture Plan

## 1. Feasibility Verdict

**Verdict: Highly Feasible.** Building a fast, one-click RAW editor that delivers consistent, subtle film aesthetics across **Windows, macOS, and iOS** is very achievable today—especially by centering the app on a **single shared GPU image-processing core** written in **Rust + `wgpu`** (which natively compiles to DirectX 12/Vulkan on PC and Metal on Mac/iOS).

Key reasons this works well right now:
- **Exact cross-platform parity:** Running the same WGSL compute shaders on PC, Mac, and iOS guarantees that a RAW photo edited on your phone looks pixel-identical to one batch-processed on desktop.
- **Mature open-source foundations:** RAW decoding (`LibRaw` / `rawler`) and physical film-chemistry models (`spektrafilm` / `agx-emulsion`, `spektrafilm-rs`, `filmr`, Darktable's `AgX`) already prove out the math.
- **Batch scale (10,000–20,000 RAWs):** A GPU compute pipeline can process a 24–45MP RAW in **~150–400 ms** on a modern desktop GPU, meaning a 10,000-photo backlog can be batch-rendered in under an hour, with real-time 60 FPS preview for interactive tweaking.

---

## 2. Scene-Referred Image Pipeline

To avoid the "fake filter / over-cooked HDR" look, all optical and tonal math **must happen in linear, scene-referred light** before tone compression and display gamma encoding:

```mermaid
flowchart TD
    A["Camera RAW (.ARW / .CR3 / .NEF / .RAF / .DNG)"] --> B["RAW Decode & Demosaic (LibRaw / rawler)"]
    B --> C["Normalize to Linear Wide Gamut (ACEScg / Linear Rec.2020)"]
    C --> D["Auto White Balance & Robust Mid-Gray Anchoring"]
    D --> E["Subtle Shadow Lift (Edge-Aware Tone Equalizer / Diffusion)"]
    E --> F["Pre-Curve Optical Physics (Halation + Subtle Veiling Glare)"]
    F --> G["Film Emulsion Engine (H-D Curve + Dye Couplers / Color Matrix)"]
    G --> H["Luminance-Dependent Stochastic Film Grain"]
    H --> I["Display Transform (sRGB / Display P3) + JPEG/HEIF/TIFF Export"]
```

Why **wide-gamut normalization (Step C)** matters: decoding every camera's sensor color matrix into a single canonical linear space (like ACEScg or Linear Rec.2020) ensures that Sony, Canon, Nikon, Fuji, and iPhone ProRAW files all react identically to your film presets.

---

## 3. Open-Source Starting Points & Licensing

| Category | Project | Language / Stack | Strengths | License & Caveats |
| :--- | :--- | :--- | :--- | :--- |
| **RAW Decoding** | [**LibRaw**](https://github.com/LibRaw/LibRaw) | C / C++ (Rust bindings available) | Gold standard for camera support (ARW, CR2/CR3, NEF, RAF, DNG) | **LGPL-2.1 / CDDL-1.0** (CDDL is App Store–friendly for static linking) |
| **RAW Decoding** | [**rawler**](https://github.com/dnglab/dnglab) | Pure Rust | Zero C++ cross-compile pain for iOS/macOS/Windows | **LGPL-2.1** (smaller camera list than LibRaw, growing fast) |
| **Physical Film Sim** | [**spektrafilm** (`agx-emulsion`)](https://github.com/andreavolpato/agx-emulsion) | Python + NumPy | True spectral simulation from Kodak/Fuji datasheets (H-D curves, DIR couplers, halation, grain) | **GPLv3** (code) / **CC BY-SA 4.0** (profiles & LUTs) |
| **GPU Film Engine** | [**spektrafilm-rs**](https://github.com/turbasvin/spektrafilm-rs) | Rust + `wgpu` (WGSL) | GPU compute-shader port of `spektrafilm` — runs on Metal/Vulkan/DX12 | Check upstream GPLv3 inheritance |
| **Physics Film Engine** | [**filmr**](https://github.com/W-Mai/filmr) | Pure Rust | H-D curves, Gaussian halation/bloom, RMS-based silver halide grain | Open source (check repo license before commercial use) |
| **Tone Mapping / Auto** | [**Darktable**](https://github.com/darktable-org/darktable) (`AgX` & `Tone Equalizer`) | C / OpenCL | Best-in-class highlight roll-off (`AgX`) and halo-free shadow lifting | **GPLv3** (great reference for algorithms) |
| **Auto Dynamic Range** | [**Filmulator**](https://github.com/CarVac/filmulator-gui) | C++ | Simulates stand-development chemical diffusion—lifts shadows organically without halos | **GPLv3** (excellent algorithmic reference) |
| **Film Reference LUTs** | [**RawTherapee Film Simulation Collection**](https://github.com/cedeber/hald-clut) | HaldCLUT PNGs | Huge library of classic stocks (Portra, Velvia, Kodachrome, HP5) to analyze & benchmark | **GPLv3** |

> [!IMPORTANT]
> **Licensing Decision:**
> - If this app is for **personal use** or **open-source (GPLv3)**, you can directly build on `spektrafilm-rs` / `agx-emulsion` and RawTherapee's datasets.
> - If you plan to **sell a closed-source app** on the iOS App Store / Mac / Windows, keep the core clean-room (MIT/Apache Rust + WGSL shaders implementing published film-science math, paired with **LibRaw under CDDL-1.0**).

---

## 4. Solving the Core Image-Quality Problems

### A. One-Click Shadow Lifting Without the "Fake HDR" Look
Traditional "Shadows +80" sliders look artificial because large-radius blurring bleeds bright halos across high-contrast edges (like trees against sky) and crushes global contrast so the photo looks flat.

To get **consistent, natural shadow lift** automatically:
1. **Robust Auto-Exposure Anchoring:** Compute a trimmed luminance histogram (ignoring specular spikes and black borders; optionally face-weighted via lightweight detection) to place mid-gray consistently across lighting scenes.
2. **Soft Highlight Roll-Off (Shoulder):** Use a filmic S-curve / AgX-style shoulder so bright skies desaturate smoothly toward white instead of clipping harshly or turning neon.
3. **Halo-Free Shadow Lift (Two Proven Options):**
   - **Guided-Filter Zone Lift (Darktable Tone Equalizer style):** Uses an edge-aware guided filter on log-luminance to smoothly lift only the `-4 EV` to `-2 EV` shadow zones by a capped amount (e.g., `+0.5` to `+1.2 EV`), preserving a rich black point (`D-min`) so images never turn gray/muddy.
   - **Developer Diffusion (Filmulator style):** Simulates local developer exhaustion so large bright/dark regions compress smoothly while micro-contrast actually improves.
4. **Personal Taste Calibration (Optional Phase 2):** Once you edit 50–100 sample photos from your library to your exact liking, a tiny on-device model (ONNX / CoreML, <5 MB) can predict per-photo exposure, WB nudge, and shadow lift amount automatically.

### B. Simulating Optical Film Artifacts Accurately
1. **Halation (Highlight Bleed):**
   - **Physics:** Intense light passes completely through the film emulsion, hits the film base, and scatters back primarily into the bottom **red-sensitive layer** (and slightly into green).
   - **Implementation:** Must run in **linear scene-referred light before tone mapping**. Extract pixels above a linear threshold (e.g., `> 0.8–1.0`), apply a separable multi-scale Gaussian/exponential blur (tight inner glow + wider soft scatter), weight channels strongly red-orange (e.g., `R: 1.0, G: 0.25, B: 0.02`), and additively blend back into linear RGB.
   - **Subtlety control:** Tunable per preset—barely perceptible warm edge bloom on Portra, bold red-orange halo on remjet-free CineStill 800T.
2. **Optical Bloom / Veiling Glare:**
   - A very subtle, wide-radius, color-neutral highlight scatter that takes the "clinical digital sharpness" edge off modern lenses.
3. **Organic Film Grain:**
   - Digital noise looks harsh because it's pixel-sized and uniform. Real silver halide grain is **luminance-dependent** (peaks in midtones, fades in deep shadows and blown highlights), **spatially clumped** (slightly softer than 1 pixel on 45MP sensors, scaled to virtual 35mm/120 format), and slightly stronger in the blue/yellow dye layer.

### C. Parameterized Film Stock Presets
Instead of black-box LUTs (which break on under/over-exposed RAWs), represent every stock as a transparent **JSON recipe** driving the physical pipeline:

| Preset Archetype | Saturation & Palette | Contrast / Roll-Off | Halation | Grain |
| :--- | :--- | :--- | :--- | :--- |
| **Portra 400 (Subtle Daily)** | Low-moderate saturation, pastel greens, warm natural skin tones | Soft shoulder, lifted soft shadows | Very subtle warm glow | Fine, smooth |
| **Kodak Gold 200 (Warm Nostalgic)** | Moderate-warm saturation, rich golden yellows & warm reds | Medium punch, gentle blacks | Subtle | Medium-fine |
| **Fuji Velvia 50 / Ektar 100 (Vivid)** | High saturation, deep blues/greens/reds, crisp separation | Higher micro-contrast, deep blacks | Minimal | Very fine |
| **CineStill 800T (Night / Tungsten)** | Cool cyan shadows, warm tungsten highlights | Filmic mid-contrast | Strong red-orange bleed | Medium-coarse |
| **Ilford HP5+ (Monochrome)** | Panchromatic B&W channel mix | Classic gritty midtones | None | Distinct clumped grain |

---

## 5. Cross-Platform Architecture (Windows, macOS, iOS)

```mermaid
flowchart LR
    subgraph Shared Core ["Shared Rust Engine (filmic-core)"]
        RAW["RAW Loader (LibRaw / rawler)"]
        AUTO["Auto-Expose & Shadow Lift"]
        GPU["wgpu Compute Pipeline (WGSL Shaders)"]
        PRESET["JSON Film Stock Engine"]
    end

    Shared Core --> WIN["Windows App (Tauri or egui + DX12/Vulkan)"]
    Shared Core --> MAC["macOS App (Tauri or SwiftUI + Metal)"]
    Shared Core --> IOS["iOS App (SwiftUI + UniFFI + Metal wgpu)"]
    Shared Core --> CLI["Batch CLI (10k-20k RAW Processor)"]
```

**Important iOS-Specific Engineering Notes:**
- **Memory Caps:** iOS aggressively terminates apps exceeding ~1.5–2 GB RAM. Decoding a 48–60MP RAW in full 32-bit float (`f32` RGBA ≈ 960 MB!) needs careful management: use **16-bit half-float (`f16`) GPU textures** (~480 MB) and **tiled export** for full resolution, plus a downscaled (~2K) GPU proxy for instant interactive preview.
- **Photos Library Integration:** SwiftUI natively connects via `PhotoKit` (`PHAsset`) to read RAW/ProRAW directly from Apple Photos and save non-destructive edits or new exports cleanly.

---

## 6. Recommended Phased Build Plan

1. **Phase 1 — Look Lab & Math Prototype (1–2 weeks):**
   - Build a small Python/Rust CLI prototype on **20–50 diverse RAWs** from your own library (bright daylight, backlit portraits, night street, high-contrast landscapes).
   - Benchmark `spektrafilm` (`agx-emulsion`) + guided-filter shadow lift + linear halation against reference film scans.
   - Lock down 4–6 core presets (e.g., subtle Portra, warm Gold, vivid Velvia/Ektar, CineStill 800T, B&W) and tune the auto-exposure/shadow heuristics until one-click output looks great on >90% of test shots.
2. **Phase 2 — Shared Rust + `wgpu` Engine & Batch CLI (2–3 weeks):**
   - Port the finalized pipeline into WGSL compute shaders (`filmic-core`) with `LibRaw`/`rawler` decoding.
   - Add a multi-threaded batch CLI so you can immediately run one-click film edits across folders of your 10k–20k RAW library.
3. **Phase 3 — Desktop App (Windows & macOS) (2–3 weeks):**
   - Wrap `filmic-core` in a lightweight desktop UI (**Tauri** or **egui**) with folder browsing, before/after split view, one-click preset strip, subtle intensity/shadow override sliders, and batch export.
4. **Phase 4 — iOS App (3–4 weeks):**
   - Compile `filmic-core` as an XCFramework via `UniFFI`, wrap with a clean SwiftUI + PhotoKit interface, and add tiled full-resolution Metal export.
