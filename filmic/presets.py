"""Curated physical film recipes built on spektrafilm's spectral engine + optical blur/glow controls."""

from __future__ import annotations

import sys
from dataclasses import dataclass
from pathlib import Path

_SPEKTRA_SRC = Path(__file__).resolve().parent.parent / "vendor" / "spektrafilm" / "src"
if str(_SPEKTRA_SRC) not in sys.path:
    sys.path.insert(0, str(_SPEKTRA_SRC))

from spektrafilm import init_params, digest_params, RuntimePhotoParams  # noqa: E402


@dataclass(frozen=True)
class FilmPresetSpec:
    id: str
    name: str
    short: str
    tagline: str
    category: str
    film_profile: str               # "ilford_hp5_bw" for custom B&W
    print_profile: str
    is_bw: bool = False
    scan_film: bool = False         # True for positive reversal slide stocks
    shadow_lift: float = 0.90       # Multiplier on guided-filter shadow lift
    exposure_ev_bias: float = 0.75  # Negative overexposure bias (e.g. +0.85 EV Portra)
    print_exposure: float = 0.76    # Enlarger RA-4 print exposure (<1.0 = brighter print)
    y_filter_shift: float = 0.0     # Enlarger yellow shift (<0 = warmer, >0 = cooler)
    m_filter_shift: float = 0.0     # Enlarger magenta shift (<0 = greener, >0 = magenta)
    halation_amount: float = 1.0
    halation_override_strength: tuple[float, float, float] | None = None
    grain_active: bool = True
    grain_particle_area_um2: float = 0.18
    film_format_mm: float = 35.0
    diffusion_strength: float = 0.0 # Default Black Pro-Mist bloom strength in 'subtle' mode
    density_curve_gamma: float = 0.96


PRESETS: list[FilmPresetSpec] = [
    FilmPresetSpec(
        id="portra_400",
        name="Kodak Portra 400",
        short="Portra 400",
        tagline="Airy daily signature: +0.85 EV overexposed, soft pastel saturation, creamy highlights & natural skin tones",
        category="Subtle / Portrait",
        film_profile="kodak_portra_400",
        print_profile="kodak_portra_endura",
        shadow_lift=1.05,
        exposure_ev_bias=0.85,
        print_exposure=0.76,
        y_filter_shift=-2.5,
        m_filter_shift=0.0,
        halation_amount=1.15,
        grain_particle_area_um2=0.18,
        film_format_mm=35.0,
        diffusion_strength=0.0,
        density_curve_gamma=0.94,
    ),
    FilmPresetSpec(
        id="portra_160",
        name="Kodak Portra 160",
        short="Portra 160",
        tagline="Ultra-fine medium-format feel: even softer pastel contrast, delicate highlights & silky studio skin",
        category="Subtle / Portrait",
        film_profile="kodak_portra_160",
        print_profile="kodak_portra_endura",
        shadow_lift=1.0,
        exposure_ev_bias=0.80,
        print_exposure=0.76,
        y_filter_shift=-1.5,
        m_filter_shift=0.0,
        halation_amount=0.95,
        grain_particle_area_um2=0.10,
        film_format_mm=56.0,
        diffusion_strength=0.0,
        density_curve_gamma=0.92,
    ),
    FilmPresetSpec(
        id="portra_800",
        name="Kodak Portra 800",
        short="Portra 800",
        tagline="Richer low-light wedding & dusk portrait stock: warmer shadows, lively color & tactile 800-speed grain",
        category="Subtle / Portrait",
        film_profile="kodak_portra_800",
        print_profile="kodak_portra_endura",
        shadow_lift=1.0,
        exposure_ev_bias=0.75,
        print_exposure=0.76,
        y_filter_shift=-3.0,
        m_filter_shift=0.0,
        halation_amount=1.25,
        grain_particle_area_um2=0.28,
        film_format_mm=35.0,
        diffusion_strength=0.06,
        density_curve_gamma=0.95,
    ),
    FilmPresetSpec(
        id="fuji_400h",
        name="Fuji Pro 400H",
        short="Fuji 400H",
        tagline="Cool airy Japanese pastel: luminous mint-cyan highlights, soft greens & ethereal daylight portraits",
        category="Subtle / Portrait",
        film_profile="fujifilm_pro_400h",
        print_profile="fujifilm_crystal_archive_typeii",
        shadow_lift=1.05,
        exposure_ev_bias=0.90,
        print_exposure=0.76,
        y_filter_shift=3.5,
        m_filter_shift=-2.0,
        halation_amount=1.0,
        grain_particle_area_um2=0.17,
        film_format_mm=35.0,
        diffusion_strength=0.08,
        density_curve_gamma=0.93,
    ),
    FilmPresetSpec(
        id="gold_200",
        name="Kodak Gold 200",
        short="Gold 200",
        tagline="Warm golden nostalgia: sunlit amber midtones, cheerful everyday punch & gentle highlight bloom",
        category="Warm / Everyday",
        film_profile="kodak_gold_200",
        print_profile="kodak_endura_premier",
        shadow_lift=0.95,
        exposure_ev_bias=0.75,
        print_exposure=0.76,
        y_filter_shift=-4.5,
        m_filter_shift=-1.0,
        halation_amount=1.3,
        grain_particle_area_um2=0.22,
        film_format_mm=35.0,
        diffusion_strength=0.10,
        density_curve_gamma=0.96,
    ),
    FilmPresetSpec(
        id="ultramax_400",
        name="Kodak Ultramax 400",
        short="Ultramax 400",
        tagline="Lively everyday consumer color: punchy blues & warm skin, versatile point-and-shoot energy",
        category="Warm / Everyday",
        film_profile="kodak_ultramax_400",
        print_profile="kodak_endura_premier",
        shadow_lift=0.90,
        exposure_ev_bias=0.70,
        print_exposure=0.76,
        y_filter_shift=-3.0,
        m_filter_shift=0.0,
        halation_amount=1.25,
        grain_particle_area_um2=0.26,
        film_format_mm=35.0,
        diffusion_strength=0.05,
        density_curve_gamma=0.97,
    ),
    FilmPresetSpec(
        id="superia_400",
        name="Fuji Superia X-TRA 400",
        short="Superia 400",
        tagline="Classic Japanese 35mm snapshot vibe: signature vibrant greens, cool shadows & subtle magenta pop",
        category="Warm / Everyday",
        film_profile="fujifilm_xtra_400",
        print_profile="fujifilm_crystal_archive_typeii",
        shadow_lift=0.90,
        exposure_ev_bias=0.75,
        print_exposure=0.76,
        y_filter_shift=2.0,
        m_filter_shift=-1.5,
        halation_amount=1.20,
        grain_particle_area_um2=0.26,
        film_format_mm=35.0,
        diffusion_strength=0.05,
        density_curve_gamma=0.96,
    ),
    FilmPresetSpec(
        id="ektar_100",
        name="Kodak Ektar 100",
        short="Ektar 100",
        tagline="Vivid high-saturation color negative: deep blues, rich reds & crisp fine grain with wide latitude",
        category="Vivid / Travel",
        film_profile="kodak_ektar_100",
        print_profile="kodak_portra_endura",
        shadow_lift=0.90,
        exposure_ev_bias=0.75,
        print_exposure=0.74,
        y_filter_shift=-2.0,
        m_filter_shift=0.0,
        halation_amount=1.0,
        grain_particle_area_um2=0.10,
        film_format_mm=35.0,
        diffusion_strength=0.0,
        density_curve_gamma=0.98,
    ),
    FilmPresetSpec(
        id="velvia_100",
        name="Fuji Velvia 100",
        short="Velvia 100",
        tagline="Ultra-vivid landscape reversal slide: rich saturated foliage, deep dramatic shadows & luminous skies",
        category="Vivid / Slide",
        film_profile="fujifilm_velvia_100",
        print_profile="kodak_portra_endura",
        scan_film=True,
        shadow_lift=0.85,
        exposure_ev_bias=0.45,
        print_exposure=1.0,
        halation_amount=0.95,
        grain_particle_area_um2=0.11,
        film_format_mm=35.0,
        diffusion_strength=0.0,
        density_curve_gamma=0.94,
    ),
    FilmPresetSpec(
        id="provia_100f",
        name="Fuji Provia 100F",
        short="Provia 100F",
        tagline="Clean neutral-vivid reversal slide: crisp modern transparency punch without Velvia's extreme shift",
        category="Vivid / Slide",
        film_profile="fujifilm_provia_100f",
        print_profile="kodak_portra_endura",
        scan_film=True,
        shadow_lift=0.85,
        exposure_ev_bias=0.45,
        print_exposure=1.0,
        halation_amount=0.9,
        grain_particle_area_um2=0.10,
        film_format_mm=35.0,
        diffusion_strength=0.0,
        density_curve_gamma=0.94,
    ),
    FilmPresetSpec(
        id="ektachrome_100",
        name="Kodak Ektachrome E100",
        short="Ektachrome 100",
        tagline="Clean crisp modern Kodak slide: bright neutral whites, cool clear blues & ultra-fine sharpness",
        category="Vivid / Slide",
        film_profile="kodak_ektachrome_100",
        print_profile="kodak_portra_endura",
        scan_film=True,
        shadow_lift=0.85,
        exposure_ev_bias=0.45,
        print_exposure=1.0,
        halation_amount=0.85,
        grain_particle_area_um2=0.10,
        film_format_mm=35.0,
        diffusion_strength=0.0,
        density_curve_gamma=0.94,
    ),
    FilmPresetSpec(
        id="kodachrome_64",
        name="Kodak Kodachrome 64",
        short="Kodachrome 64",
        tagline="Iconic archival travel slide: warm earthy reds, rich deep shadows & classic National Geographic look",
        category="Vivid / Slide",
        film_profile="kodak_kodachrome_64",
        print_profile="kodak_portra_endura",
        scan_film=True,
        shadow_lift=0.85,
        exposure_ev_bias=0.45,
        print_exposure=1.0,
        halation_amount=1.0,
        grain_particle_area_um2=0.12,
        film_format_mm=35.0,
        diffusion_strength=0.0,
        density_curve_gamma=0.94,
    ),
    FilmPresetSpec(
        id="vision3_50d",
        name="Vision3 50D (Daylight Cinema)",
        short="Vision3 50D",
        tagline="Ultra-fine daylight motion picture stock on Kodak 2383: clean cinematic color & huge highlight latitude",
        category="Cinema / Optical",
        film_profile="kodak_vision3_50d",
        print_profile="kodak_2383",
        shadow_lift=0.90,
        exposure_ev_bias=0.75,
        print_exposure=0.74,
        y_filter_shift=-1.0,
        m_filter_shift=0.0,
        halation_amount=1.05,
        grain_particle_area_um2=0.09,
        film_format_mm=35.0,
        diffusion_strength=0.08,
        density_curve_gamma=0.95,
    ),
    FilmPresetSpec(
        id="vision3_250d",
        name="Vision3 250D (Cinema 2383)",
        short="Vision3 250D",
        tagline="Hollywood motion-picture stock printed on Kodak 2383: silky dynamic range, subtle teal shadows & warm skin",
        category="Cinema / Optical",
        film_profile="kodak_vision3_250d",
        print_profile="kodak_2383",
        shadow_lift=0.90,
        exposure_ev_bias=0.75,
        print_exposure=0.74,
        y_filter_shift=-1.5,
        m_filter_shift=0.5,
        halation_amount=1.15,
        grain_particle_area_um2=0.18,
        film_format_mm=35.0,
        diffusion_strength=0.12,
        density_curve_gamma=0.95,
    ),
    FilmPresetSpec(
        id="vision3_200t",
        name="Vision3 200T (Tungsten Cinema)",
        short="Vision3 200T",
        tagline="Tungsten-balanced cinema stock on Kodak 2383: cool moody shadows, balanced indoor lamps & smooth film grain",
        category="Cinema / Optical",
        film_profile="kodak_vision3_200t",
        print_profile="kodak_2383",
        shadow_lift=0.85,
        exposure_ev_bias=0.70,
        print_exposure=0.75,
        y_filter_shift=4.5,
        m_filter_shift=-0.5,
        halation_amount=1.20,
        grain_particle_area_um2=0.16,
        film_format_mm=35.0,
        diffusion_strength=0.12,
        density_curve_gamma=0.95,
    ),
    FilmPresetSpec(
        id="cinestill_800t",
        name="CineStill 800T (Halation)",
        short="CineStill 800T",
        tagline="Vision3 500T remjet-removed: cool cinematic tungsten balance & glowing red-orange highlight bleed",
        category="Cinema / Optical",
        film_profile="kodak_vision3_500t",
        print_profile="kodak_portra_endura",
        shadow_lift=0.80,
        exposure_ev_bias=0.65,
        print_exposure=0.76,
        y_filter_shift=6.0,
        m_filter_shift=-1.0,
        halation_amount=1.0,
        halation_override_strength=(0.30, 0.095, 0.015),
        grain_particle_area_um2=0.26,
        film_format_mm=35.0,
        diffusion_strength=0.16,
        density_curve_gamma=0.96,
    ),
    FilmPresetSpec(
        id="ilford_hp5",
        name="Ilford HP5+ 400 (B&W)",
        short="Ilford HP5 B&W",
        tagline="Classic documentary monochrome: panchromatic skin/sky weighting, rich blacks & tactile silver grain",
        category="Monochrome",
        film_profile="ilford_hp5_bw",
        print_profile="silver_gelatin",
        is_bw=True,
        shadow_lift=0.85,
        exposure_ev_bias=0.0,
        print_exposure=1.0,
        halation_amount=0.8,
        grain_particle_area_um2=0.30,
        film_format_mm=35.0,
        diffusion_strength=0.0,
        density_curve_gamma=1.0,
    ),
    FilmPresetSpec(
        id="leica_m9_ccd",
        name="Leica M9 (Kodak CCD)",
        short="Leica M9 CCD",
        tagline="Kodak KAF-18500 full-frame CCD character: deep Prussian blues, dense terracotta reds, crisp micro-contrast & velvety blacks",
        category="Digital / CCD",
        film_profile="leica_m9_ccd",
        print_profile="digital_ccd",
        is_bw=False,
        shadow_lift=0.72,
        exposure_ev_bias=0.0,
        print_exposure=1.0,
        halation_amount=0.35,
        halation_override_strength=(0.014, 0.012, 0.011),
        grain_active=True,
        grain_particle_area_um2=0.055,
        film_format_mm=36.0,
        diffusion_strength=0.0,
        density_curve_gamma=1.0,
    ),
    FilmPresetSpec(
        id="ccd_digicam",
        name="CCD Digicam '04 (P&S)",
        short="CCD Digicam",
        tagline="Early-2000s compact 1/1.8\" CCD point-and-shoot: nostalgic cyan-cool shadows, punchy flash-ready midtones & crisp highlight bloom",
        category="Digital / CCD",
        film_profile="ccd_digicam",
        print_profile="digital_ccd",
        is_bw=False,
        shadow_lift=0.78,
        exposure_ev_bias=0.0,
        print_exposure=1.0,
        halation_amount=0.90,
        halation_override_strength=(0.042, 0.048, 0.056),
        grain_active=True,
        grain_particle_area_um2=0.22,
        film_format_mm=24.0,
        diffusion_strength=0.14,
        density_curve_gamma=1.0,
    ),
]

PRESETS_BY_ID: dict[str, FilmPresetSpec] = {p.id: p for p in PRESETS}

# Stocks that also pre-render Crisp + Dreamy optical blur/halation toggle variants across all 36 photos
BLUR_TOGGLE_STOCKS = ["portra_400", "fuji_400h", "gold_200", "vision3_250d", "cinestill_800t", "ilford_hp5"]

# Stocks that also pre-render Face Metering OFF vs ON on face-containing photos
FACE_TOGGLE_STOCKS = ["portra_400", "fuji_400h", "gold_200", "vision3_250d", "cinestill_800t", "ilford_hp5"]


def build_runtime_params(spec: FilmPresetSpec, blur_mode: str = "subtle") -> RuntimePhotoParams:
    """Build and digest spektrafilm RuntimePhotoParams for a preset and optical blur/glow level.

    blur_mode:
      - 'crisp':  minimal scatter/halation, Pro-Mist OFF, crisp scanner detail (pure film color)
      - 'subtle': natural 35mm optical halation & subtle glow (default)
      - 'dreamy': boosted halation + Black Pro-Mist 1/2 optical bloom
    """
    params = init_params(film_profile=spec.film_profile, print_profile=spec.print_profile)

    params.io.input_color_space = "ACES2065-1"
    params.io.input_cctf_decoding = False
    params.io.output_color_space = "sRGB"
    params.io.output_cctf_encoding = True
    params.io.scan_film = spec.scan_film

    params.camera.auto_exposure = False
    params.camera.exposure_compensation_ev = spec.exposure_ev_bias
    params.camera.film_format_mm = spec.film_format_mm

    # Enlarger settings
    params.enlarger.print_exposure = spec.print_exposure
    params.enlarger.print_exposure_compensation = True
    params.enlarger.y_filter_shift = spec.y_filter_shift
    params.enlarger.m_filter_shift = spec.m_filter_shift

    # Film rendering physics
    params.film_render.density_curve_gamma = spec.density_curve_gamma
    params.film_render.grain.active = spec.grain_active
    params.film_render.grain.sublayers_active = True
    params.film_render.grain.particle_area_um2 = spec.grain_particle_area_um2

    # Fast LUT acceleration for enlarger & scanner
    params.settings.use_enlarger_lut = True
    params.settings.use_scanner_lut = True

    # Optical Blur / Halation / Diffusion mode calibration
    if blur_mode == "crisp":
        params.film_render.halation.active = True
        params.film_render.halation.scatter_amount = 0.20
        params.film_render.halation.halation_amount = 0.20
        params.camera.diffusion_filter.active = False
        params.scanner.unsharp_mask = (0.75, 0.75)
        params.film_render.grain.particle_area_um2 = spec.grain_particle_area_um2 * 0.75
    elif blur_mode == "dreamy":
        params.film_render.halation.active = True
        params.film_render.halation.scatter_amount = 1.45
        params.film_render.halation.halation_amount = spec.halation_amount * 1.85
        params.camera.diffusion_filter.active = True
        params.camera.diffusion_filter.filter_family = "black_pro_mist"
        params.camera.diffusion_filter.strength = max(0.38, spec.diffusion_strength + 0.28)
        params.scanner.unsharp_mask = (0.25, 0.35)
    else:
        # 'subtle' (default natural 35mm film optics)
        params.film_render.halation.active = True
        params.film_render.halation.scatter_amount = 0.85
        params.film_render.halation.halation_amount = spec.halation_amount
        if spec.diffusion_strength > 0.0:
            params.camera.diffusion_filter.active = True
            params.camera.diffusion_filter.filter_family = "black_pro_mist"
            params.camera.diffusion_filter.strength = spec.diffusion_strength
        else:
            params.camera.diffusion_filter.active = False
        params.scanner.unsharp_mask = (0.55, 0.55)

    params = digest_params(params, apply_stocks_specifics=True)

    # Apply remjet-removed halation override AFTER digest_params, respecting blur_mode!
    if spec.halation_override_strength is not None:
        scale = 0.25 if blur_mode == "crisp" else (1.55 if blur_mode == "dreamy" else 1.0)
        s0, s1, s2 = spec.halation_override_strength
        params.film_render.halation.halation_strength = (s0 * scale, s1 * scale, s2 * scale)
        params.film_render.halation.halation_first_sigma_um = (65.0, 65.0, 65.0)
        params.film_render.halation.boost_ev = 0.15 if blur_mode == "crisp" else (1.2 if blur_mode == "dreamy" else 0.75)
    elif blur_mode == "dreamy":
        params.film_render.halation.boost_ev = 0.65

    return params
