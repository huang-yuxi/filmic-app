# Filmic App — Capture vs. Edit Product Design & Recipe System

## 1. Two Modes, One Shared Recipe Engine

```mermaid
flowchart LR
    subgraph Shared Recipe & GPU Core ["Shared Film Recipe + Metal / wgpu Core"]
        R["Recipe JSON (Stock + Paper + Optics + Metering)"]
        GPU["Real-Time GPU Shaders (< 4ms on iPhone / RTX)"]
    end

    subgraph Capture ["Mode 1: iPhone Capture (Live Viewfinder)"]
        CAM["AVCaptureSession (10-bit Linear / ProRAW)"]
        VF["60 FPS Live Film Preview + HUD Controls"]
        DUAL["Non-Destructive Save: RAW/HEIC + Recipe Sidecar"]
        CAM --> VF --> DUAL
    end

    subgraph Edit ["Mode 2: Edit & Batch Lab (PC / Mac / iPhone)"]
        RAW["Camera RAW (.ARW / .DNG / ProRAW) or JPEG/HEIC"]
        LENS["Auto Lens Correction (Lensfun / DNG Opcodes)"]
        AUTO["EXIF EV100 + Face-Priority Metering + Guided Shadow Lift"]
        EXP["One-Click Export or 10k-Photo Batch Queue"]
        RAW --> LENS --> AUTO --> EXP
    end

    Shared Recipe & GPU Core --- Capture
    Shared Recipe & GPU Core --- Edit
```

### Mode 1: Capture Mode (iPhone Live Camera)
When you shoot on iPhone, you want to compose **through the film look** and make creative metering choices *before* pressing the shutter:
- **Live Recipe Dial:** Swipe between your saved film recipes at **60 FPS** (`Portra 400`, `Fuji 400H`, `Gold 200`, `Vision3 250D`, `CineStill 800T`, `Ilford HP5+`, etc.).
- **Face-Priority Metering Toggle (`ON` / `OFF`):**
  - `ON`: Tracks faces via Apple Vision and exposes/lifts shadows so faces stay luminous even when backlit.
  - `OFF`: Scene metering (or tap-to-meter highlights) when you intentionally want a dramatic silhouette or moody shadows.
- **Optical Glow / Blur Quick Toggle (`Crisp` / `Subtle` / `Dreamy`):** Choose live whether bright lamps/windows stay tack-sharp or bloom with halation + Black Pro-Mist diffusion.
- **Exposure Bias / Push-Pull Wheel (`-2.0` to `+2.0 EV`):** E.g., overexpose `Portra 400` by `+0.7 EV` for airy daylight, or dial `-0.7 EV` on `CineStill 800T` at night so neon signs stay rich and trigger glowing red halation.
- **White Balance Mode (`Auto` vs. `Daylight Lock 5500K` vs. `Tungsten 3200K`):** Real daylight film doesn't auto-white-balance indoor lamps—locking `5500K` lets warm tungsten cafes glow naturally orange.
- **Non-Destructive Dual Capture:** Saves the underlying **ProRAW DNG (or 10-bit HEIC + HDR Gain Map)** alongside the tiny **Recipe JSON**, so you can always change the stock, flip `Face Metering`, or reduce `Optical Blur` later with zero quality loss.

### Mode 2: Edit & Batch Lab Mode (PC, Mac, iPhone Library)
Designed for your existing Sony / Leica / iPhone RAW library (single photo or thousands in batch):
- **Automatic Lens Correction (`Lensfun` + DNG Opcodes):** Automatically fixes barrel distortion, corner vignetting (e.g., Leica Q2 28mm Summilux dark corners, Sony FE/Tamron/Sigma zooms), and chromatic aberration—with a toggle if you want vintage vignette character.
- **EXIF `EV100` Scene Intelligence:** Reads `ISO`, shutter speed, and aperture directly from the RAW so sunlit high-contrast portraits with dark backgrounds are never mistaken for night shots.
- **One-Click Consistency + Gentle Overrides:** Pick a recipe and batch-process whole folders—or open any shot to adjust just the **5 recipe dials** without getting lost in 40 Lightroom sliders.

---

## 2. Full Recipe Setup Schema (Beyond Stock Selection)

Every recipe is a small, shareable JSON config with **four clean groups**:

| Group | Controls | Why It Matters |
| :--- | :--- | :--- |
| **1. Film & Paper** | `Film Emulsion` (10+ stocks), `Print Paper` (`Portra Endura`, `Endura Premier`, `Fuji Crystal Archive`, `Kodak 2383`, `Direct Slide`), `Look Intensity (0–100%)` | Separates negative color chemistry from print contrast/paper warmth |
| **2. Metering & Tone** | `Face-Priority Metering (ON/OFF)`, `Shadow Lift Ceiling (0–150%)`, `Push/Pull Overexposure (-1 to +1.5 EV)`, `Warmth (Y) & Tint (M)` | Keeps backlit portraits glowing and shadows open without HDR haloing |
| **3. Optical Character** | `Optical Glow / Blur (Crisp / Subtle / Dreamy)` → controls `Halation Strength`, `Black Pro-Mist Bloom`, and `In-Emulsion Scatter`; `Grain Format (Off / 120 Medium Format / 35mm / Pushed)` | Lets you dial exact halation & softness per scene—crisp for landscapes, dreamy for night/backlit |
| **4. Lens & Geometry** | `Auto Lens Correction (ON/OFF)` — Distortion, Vignetting, Chromatic Aberration | Removes dark mechanical corners on Leica Q2 and distortion on wide zooms |

---

## 3. Complete Film Recipe Catalog (18 Stocks Built In)

| Category | Recipe | Emulsion + Paper | Signature Character |
| :--- | :--- | :--- | :--- |
| **Subtle / Portrait** | **Kodak Portra 400** | `kodak_portra_400` + `Portra Endura` | Airy daily all-rounder: +0.85 EV, gentle pastel saturation, creamy skin |
| **Subtle / Portrait** | **Kodak Portra 160** | `kodak_portra_160` + `Portra Endura` | Medium-format `56mm` fine grain, even softer studio contrast |
| **Subtle / Portrait** | **Kodak Portra 800** | `kodak_portra_800` + `Portra Endura` | Richer low-light wedding & dusk portrait stock, warmer shadows & lively color |
| **Subtle / Portrait** | **Kodak Portra 800 (+1 Push)** | `kodak_portra_800_push1` + `Portra Endura` | Pushed 1 stop: punchier contrast, deeper moody shadows & expressive grain |
| **Subtle / Portrait** | **Fuji Pro 400H** | `fujifilm_pro_400h` + `Crystal Archive II` | Cool airy Japanese pastel: mint-cyan highlights, luminous daylight skin |
| **Warm / Everyday** | **Kodak Gold 200** | `kodak_gold_200` + `Endura Premier` | Warm golden nostalgia, cheerful everyday punch, soft sunlit glow |
| **Warm / Everyday** | **Kodak Ultramax 400** | `kodak_ultramax_400` + `Endura Premier` | Lively everyday consumer color, punchy blues & versatile point-and-shoot feel |
| **Warm / Everyday** | **Fuji Superia X-TRA 400** | `fujifilm_xtra_400` + `Crystal Archive II` | Classic Japanese 35mm snapshot vibe: vibrant greens, cool shadows & subtle magenta pop |
| **Vivid / Travel** | **Kodak Ektar 100** | `kodak_ektar_100` + `Portra Endura` | High-saturation color negative: bold reds/blues/greens with wide latitude |
| **Vivid / Slide** | **Fuji Velvia 100** | `fujifilm_velvia_100` (Slide Scan) | Ultra-vivid landscape reversal slide: rich foliage, deep shadows & luminous skies |
| **Vivid / Slide** | **Fuji Provia 100F** | `fujifilm_provia_100f` (Slide Scan) | Clean neutral-vivid slide: crisp contrast without extreme color shift |
| **Vivid / Slide** | **Kodak Ektachrome E100** | `kodak_ektachrome_100` (Slide Scan) | Clean crisp modern Kodak slide: bright neutral whites & cool clear blues |
| **Vivid / Slide** | **Kodak Kodachrome 64** | `kodak_kodachrome_64` (Slide Scan) | Iconic archival travel look: warm earthy reds & deep rich shadows |
| **Cinema / Optical** | **Vision3 50D (Cinema)** | `kodak_vision3_50d` + `Kodak 2383` | Ultra-fine daylight cinema stock: clean color & huge highlight latitude |
| **Cinema / Optical** | **Vision3 250D (Cinema)** | `kodak_vision3_250d` + `Kodak 2383` | Hollywood daylight print: subtle teal shadows, warm skin, silky highlights |
| **Cinema / Optical** | **Vision3 200T (Tungsten)** | `kodak_vision3_200t` + `Kodak 2383` | Tungsten-balanced cinema stock: cool moody shadows & balanced indoor lamps |
| **Cinema / Optical** | **CineStill 800T (Halation)** | `kodak_vision3_500t` (Remjet Off) + `Portra Endura` | Cool tungsten tint & dramatic glowing red-orange highlight halation |
| **Monochrome** | **Ilford HP5+ 400** | Panchromatic B&W + Silver Gelatin | Classic documentary monochrome, rich Zone II blacks & tactile clumped grain |

---

## 4. Camera Auto-Ingest (Sony & Leica → iPhone)

To go from pressing the shutter on a dedicated camera straight to a film-graded image on iPhone, wire **three lightweight ingest adapters** into the same Metal film pipeline:

```mermaid
flowchart LR
    SONY["Sony A7 IV / A6700 (Built-in FTP Client)"] -- "Wi-Fi / iPhone Hotspot (.ARW)" --> FTP["iOS Embedded FTP Server (NWListener)"]
    LEICAW["Leica M11 / Q2 (Leica FOTOS Wireless)"] -- "Auto-Save .DNG to Album" --> PK["iOS Album Watcher (PhotoKit)"]
    WIRED["Leica M11 (USB-C PTP) / Sony USB-C / SD Reader"] -- "High-Speed Cable (.DNG / .ARW)" --> ICC["Apple ImageCaptureCore (ICDeviceBrowser)"]

    FTP --> ENG["Shared Metal Film Engine + Auto Lens/Face/Recipe"]
    PK --> ENG
    ICC --> ENG
    ENG --> PHOTOS["Save Styled Export to Apple Photos (Keep RAW Non-Destructive)"]
```

### A. Sony Wireless Live RAW Stream (`A7 IV`, `A6700`)
- **Camera Setup:** `Menu → Network → Transfer/Remote → FTP Transfer Func.` → enable **Auto FTP Transfer** (`RAW` or `RAW+J`), connect camera Wi-Fi to your iPhone's **Personal Hotspot**, and point the FTP host/port to your iPhone's local IP (`172.20.10.1` on iOS hotspot).
- **iOS Implementation:** Embed a minimal passive-mode FTP server (~200 lines of Swift) using Apple's `Network.framework` (`NWListener`). As each `.ARW` finishes writing to a temp folder, immediately hand it to the Metal film pipeline and save the styled output to Photos.
- **iOS Lifecycle Note:** iOS suspends idle background sockets after ~30s, so include an **"Active Shoot Mode"** screen (dims display + disables idle timer via `UIApplication.shared.isIdleTimerDisabled = true`) while streaming in your pocket.

### B. Leica Wireless Auto-Develop (`M11`, `Q2`)
- **Camera Setup:** Pair camera with **Leica FOTOS**, enable background/auto transfer of `.DNG` files into a dedicated Apple Photos album (e.g., `Leica FOTOS`).
- **iOS Implementation:** Register a `PHPhotoLibraryChangeObserver` (`PhotoKit`) watching that album. Whenever a new `.DNG` appears (live while foregrounded, or on next app launch / via an iOS Shortcuts automation), read its original `.DNG` resource via `PHAssetResourceManager`, run automatic lens correction (`Q2` / `M11`) + active film recipe, and save the graded copy cleanly alongside the untouched `.DNG`.

### C. Direct USB-C / SD Card High-Speed Ingest (`M11`, `A7 IV`, `A6700`, `Q2` SD, `Sigma`)
- **Leica M11 Setup:** `Menu → Camera Settings → USB Mode → PTP` and `USB Power Supply → Off`, using a certified USB-C 3.1/3.2 data cable.
- **Sony Setup:** Connect USB-C data cable directly to iPhone (PTP / Mass Storage).
- **iOS Implementation:** Use Apple's native **`ImageCaptureCore`** (`ICDeviceBrowser` + `ICCameraDevice`) to list new `.DNG`/`.ARW`/`.RW2` files on the camera or pocket SD card reader and batch-develop selected or all new shots at ~200–400 ms per RAW on Metal.

### D. Multi-Brand Support Matrix (Lumix, Sigma, Canon, Nikon, Fujifilm)

| Brand & Bodies | Wireless Auto-Stream | Wired / Card to iPhone | Bonus Capability |
| :--- | :--- | :--- | :--- |
| **Sony** (`A7 IV`, `A6700`, `A7R V`) | **Built-in FTP → iOS `NWListener`** (full `.ARW` RAWs in 1–3s) | USB-C `ImageCaptureCore` | Fastest true wireless RAW stream into custom iOS app |
| **Panasonic LUMIX** (`G9 II`, `S5 II`, `S9`) | **Built-in FTP** (`G9 II`, `S5 II` — same iOS FTP server as Sony!) or **LUMIX Lab** → `PhotoKit` (`S9`) | USB-C Mass Storage / LUMIX Lab | **In-Camera Real-Time LUTs:** `spektrafilm-lut` natively exports Lumix `#LUMIXPHOTOSTYLE` `.cube` files to load straight into camera! |
| **Leica** (`M11`, `Q2`) | **Leica FOTOS** auto-save `.DNG` → `PhotoKit` watcher | **M11:** USB-C `PTP` (`ImageCaptureCore`); **Q2:** USB-C SD reader | Native `.DNG` + automatic `lensfun` Q2/M11 lens correction |
| **Sigma** (`fp`, `fp L`, `BF`) | None (no Wi-Fi/BLE hardware) | **SD card reader** (`fp`/`fp L`) or **USB-C SSD / Mass Storage** (`BF`) → iOS Files / `ImageCaptureCore` | Standard uncompressed `.DNG` RAWs decode cleanly |
| **Canon / Nikon / Fuji** (`R5`, `Z8`, `X-T5`, `X-H2`) | Canon/Nikon pro bodies: **Built-in FTP**; Fuji: **XApp** → `PhotoKit` | USB-C `ImageCaptureCore` / SD card reader | All decode uniformly into linear ACES2065-1 via `LibRaw` |


