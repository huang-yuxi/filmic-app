"""Bake 33x33x33 ACEScct -> sRGB 3D LUTs and recipes.json for the iOS/macOS Metal app.

Uses spektrafilm's LUT grid/CCTF/CubeFormat exporter together with our curated
filmic.presets.build_runtime_params() chemistry (preserving each stock's negative
exposure bias, RA-4 print exposure, Y/M enlarger shifts, and density gamma while
disabling spatial halation/bloom/grain so the Metal GPU runs them in linear light).
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

import colour
import numpy as np
from scipy.interpolate import RegularGridInterpolator

_REPO_ROOT = Path(__file__).resolve().parent.parent
_SPEKTRA_SRC = _REPO_ROOT / "vendor" / "spektrafilm" / "src"
if str(_SPEKTRA_SRC) not in sys.path:
    sys.path.insert(0, str(_SPEKTRA_SRC))

from spektrafilm import Simulator  # noqa: E402
from spektrafilm_lut_creator.color_spaces import decode_cctf, encode_cctf  # noqa: E402
from spektrafilm_lut_creator.formats import Lut  # noqa: E402
from spektrafilm_lut_creator.formats.cube import CubeFormat  # noqa: E402
from spektrafilm_lut_creator.grid import cube_grid, grid_as_image, image_as_grid  # noqa: E402

from filmic.presets import PRESETS, PRESETS_BY_ID, FilmPresetSpec, build_runtime_params  # noqa: E402

PHASE1_STOCK_IDS: list[str] = [
    "portra_400",
    "portra_160",
    "portra_800",
    "fuji_400h",
    "gold_200",
    "ektar_100",
    "kodachrome_64",
    "vision3_250d",
    "cinestill_800t",
    "ilford_hp5",
]

# Exact linear AP1 (ACEScg) -> linear sRGB matrix (Bradford D60 -> D65), used for Ilford HP5 bake
_AP1_TO_SRGB = np.asarray(
    colour.matrix_RGB_to_RGB("ACEScg", "sRGB", chromatic_adaptation_transform="Bradford"),
    dtype=np.float32,
)

# Exact AP0 (ACES2065-1) -> AP1 (ACEScg) matrix for verifying parity
_AP0_TO_AP1 = np.asarray(
    colour.matrix_RGB_to_RGB("ACES2065-1", "ACEScg"),
    dtype=np.float32,
)


def _build_lut_baking_params(spec: FilmPresetSpec):
    """Build deterministic per-pixel spektrafilm RuntimePhotoParams for LUT baking.

    Keeps our curated filmic.presets exposure bias, print exposure, enlarger filter
    shifts, and density curve gamma, while turning off all spatial and stochastic
    stages (halation, scatter, Pro-Mist diffusion, DIR spatial blur, grain, USM)
    so those run dynamically in linear light on the iOS/macOS Metal GPU.
    """
    params = build_runtime_params(spec, blur_mode="subtle")

    # Input grid is decoded from ACEScct -> linear ACEScg (AP1 primaries)
    params.io.input_color_space = "ACEScg"
    params.io.input_cctf_decoding = False
    params.io.output_color_space = "sRGB"
    params.io.output_cctf_encoding = True

    # Disable spatial & stochastic stages without resetting curated exposure/enlarger params
    params.debug.deactivate_spatial_effects = True
    params.debug.deactivate_stochastic_effects = True
    params.film_render.halation.active = False
    params.film_render.halation.scatter_core_um = (0.0, 0.0, 0.0)
    params.film_render.halation.scatter_tail_um = (0.0, 0.0, 0.0)
    params.film_render.halation.halation_first_sigma_um = (0.0, 0.0, 0.0)
    params.film_render.halation.boost_ev = 0.0
    params.film_render.dir_couplers.diffusion_size_um = 0
    params.film_render.grain.active = False
    params.film_render.grain.blur = 0.0
    params.film_render.grain.blur_dye_clouds_um = 0.0
    params.print_render.glare.active = False
    params.print_render.glare.blur = 0.0
    params.camera.lens_blur_um = 0.0
    params.camera.diffusion_filter.active = False
    params.enlarger.lens_blur = 0.0
    params.enlarger.diffusion_filter.active = False
    params.scanner.lens_blur = 0.0
    params.scanner.unsharp_mask = (0.0, 0.0)
    params.scanner.white_correction = False
    params.scanner.black_correction = False

    return params


def _eval_ilford_hp5_pixel_curve(rgb_ap1_lin: np.ndarray) -> np.ndarray:
    """Deterministic per-pixel Ilford HP5+ 400 panchromatic curve matching filmic/tone.py."""
    lin_srgb = np.tensordot(rgb_ap1_lin, _AP1_TO_SRGB.T, axes=([-1], [0]))
    lin_srgb = np.maximum(lin_srgb, 0.0)

    # Panchromatic HP5 weighting (matches filmic/tone.py line 379)
    y = 0.34 * lin_srgb[..., 0] + 0.54 * lin_srgb[..., 1] + 0.12 * lin_srgb[..., 2]

    # Classic HP5 H-D filmic shoulder & toe curve in log2 exposure
    log_e = np.log2(np.clip(y * 1.15, 1e-5, 16.0))
    z = (log_e - (-2.30)) * 0.58
    tone = 1.0 / (1.0 + np.exp(-z))
    tone = np.clip((tone - 0.04) / 0.92, 0.0, 1.0)

    # Subtle warm silver-gelatin paper tint
    rgb_bw = np.stack([tone * 1.005, tone * 1.000, tone * 0.988], axis=-1)
    return np.clip(rgb_bw, 0.0, 1.0).astype(np.float32)


def _srgb_encode(lin: np.ndarray) -> np.ndarray:
    c = np.clip(lin, 0.0, 1.0)
    return np.where(c <= 0.0031308, 12.92 * c, 1.055 * np.power(c, 1.0 / 2.4) - 0.055).astype(np.float32)


def _soft_clamp_pos(x: np.ndarray, eps: float = 0.002) -> np.ndarray:
    """Smooth C-infinity positive clamp so 3D LUT cells never see sharp kinks near gamut edges."""
    return 0.5 * (x + np.sqrt(x * x + eps * eps))


def _eval_leica_m9_ccd_pixel_curve(rgb_ap1_lin: np.ndarray) -> np.ndarray:
    """Kodak KAF-18500 full-frame CCD color & tone science (Leica M9 signature).

    - Dense Kodak primary CFA matrix: deep Prussian/cobalt blues, rich earthy terracotta reds,
      restrained olive-natural greens, neutral grays (unit row sums).
    - Smooth per-channel CCD micro-contrast + tight clean neutral highlight roll-off
      (zero pastel washout, velvety blacks, crisp 3D dimensional pop).
    """
    lin = np.tensordot(rgb_ap1_lin, _AP1_TO_SRGB.T, axes=([-1], [0]))
    lin = _soft_clamp_pos(lin, eps=0.004)

    # Kodak KAF-18500 inspired CFA separation matrix (unit row sums -> neutral grays stay exact)
    m9_matrix = np.array(
        [
            [1.14, -0.09, -0.05],   # Dense, earthy Kodak reds & warm skin separation
            [-0.04, 1.06, -0.02],   # Natural restrained olive-greens (no neon CMOS cast)
            [-0.05, -0.08, 1.13],   # Deep Prussian / cobalt sky blues
        ],
        dtype=np.float32,
    )
    lin = _soft_clamp_pos(np.tensordot(lin, m9_matrix.T, axes=([-1], [0])), eps=0.004)

    # Smooth per-channel CCD response: crisp midtone contrast + tight neutral highlight roll-off
    x = lin * 1.10
    c_con = 0.18 * np.power(np.clip(x / 0.18, 1e-5, 128.0), 1.12)
    out_lin = (c_con / (1.0 + 0.58 * c_con)) * 1.11

    srgb = _srgb_encode(out_lin)
    luma = 0.2126 * srgb[..., 0] + 0.7152 * srgb[..., 1] + 0.0722 * srgb[..., 2]
    # Subtle Kodak M9 shadow slate coolness & warm ivory upper midtones
    sh_w = np.clip((0.35 - luma) / 0.35, 0.0, 1.0) ** 1.5
    hi_w = np.clip((luma - 0.50) / 0.45, 0.0, 1.0) * (1.0 - np.clip((luma - 0.88) / 0.12, 0.0, 1.0))
    srgb[..., 0] = srgb[..., 0] - 0.010 * sh_w + 0.011 * hi_w
    srgb[..., 1] = srgb[..., 1] - 0.002 * sh_w + 0.004 * hi_w
    srgb[..., 2] = srgb[..., 2] + 0.012 * sh_w - 0.008 * hi_w
    return np.clip(srgb, 0.0, 1.0).astype(np.float32)


def _eval_ccd_digicam_pixel_curve(rgb_ap1_lin: np.ndarray) -> np.ndarray:
    """Early-2000s compact 1/1.8\" CCD point-and-shoot look (Canon IXUS / Sony Cybershot / Ricoh GRD).

    - Nostalgic punchy compact-JPEG color matrix (lively cyan-blue skies, punchy warm corals/yellows)
    - Tighter compact-CCD dynamic range with crisp bright highlights and slight cool-teal shadow tint
    """
    lin = np.tensordot(rgb_ap1_lin, _AP1_TO_SRGB.T, axes=([-1], [0]))
    lin = _soft_clamp_pos(lin, eps=0.004)

    # 2004 consumer CCD JPEG engine color pop (vibrant warm-coral + cool cyan-blue skies)
    ps_matrix = np.array(
        [
            [1.15, -0.07, -0.08],
            [-0.04, 1.10, -0.06],
            [-0.07, -0.04, 1.11],
        ],
        dtype=np.float32,
    )
    lin = _soft_clamp_pos(np.tensordot(lin, ps_matrix.T, axes=([-1], [0])), eps=0.004)

    # Compact CCD tighter dynamic range: brighter midtones (+0.25 EV), crisp highlight roll-off
    x = lin * 1.20
    c_con = 0.18 * np.power(np.clip(x / 0.18, 1e-5, 128.0), 1.16)
    out_lin = (c_con / (1.0 + 0.42 * c_con)) * 1.13

    srgb = _srgb_encode(out_lin)
    luma = 0.2126 * srgb[..., 0] + 0.7152 * srgb[..., 1] + 0.0722 * srgb[..., 2]

    # Classic digicam split: cool teal-cyan shadows + subtle warm-peach skin midtones + cool-white highs
    sh_w = np.clip((0.42 - luma) / 0.42, 0.0, 1.0) ** 1.4
    mid_w = 4.0 * luma * (1.0 - luma)
    hi_w = np.clip((luma - 0.72) / 0.28, 0.0, 1.0)

    srgb[..., 0] = srgb[..., 0] - 0.022 * sh_w + 0.018 * mid_w - 0.004 * hi_w
    srgb[..., 1] = srgb[..., 1] + 0.006 * sh_w + 0.006 * mid_w + 0.002 * hi_w
    srgb[..., 2] = srgb[..., 2] + 0.024 * sh_w - 0.012 * mid_w + 0.010 * hi_w
    srgb = srgb * 0.985 + 0.012
    return np.clip(srgb, 0.0, 1.0).astype(np.float32)


def bake_single_lut(spec: FilmPresetSpec, resolution: int = 33) -> tuple[Lut, dict]:
    """Bake a single 3D LUT (ACEScct -> sRGB) and return (Lut, recipe_metadata_dict)."""
    code_grid = cube_grid(resolution)
    grid_img_enc = grid_as_image(code_grid, resolution)
    # Decode ACEScct -> linear ACEScg (AP1), clamping tiny sub-zero toe values to 0.0
    grid_img_lin = np.maximum(decode_cctf(grid_img_enc, "ACEScct"), 0.0).astype(np.float32)

    if spec.is_bw:
        out_srgb = _eval_ilford_hp5_pixel_curve(grid_img_lin)
        hal_strength = [0.06, 0.06, 0.06]
        hal_sigma_um = 35.0
    elif spec.film_profile == "leica_m9_ccd":
        out_srgb = _eval_leica_m9_ccd_pixel_curve(grid_img_lin)
        hal_strength = [round(float(x), 4) for x in (spec.halation_override_strength or (0.014, 0.012, 0.011))]
        hal_sigma_um = 24.0
    elif spec.film_profile == "ccd_digicam":
        out_srgb = _eval_ccd_digicam_pixel_curve(grid_img_lin)
        hal_strength = [round(float(x), 4) for x in (spec.halation_override_strength or (0.042, 0.048, 0.056))]
        hal_sigma_um = 40.0
    else:
        # Read digested physical halation strength from the full runtime params first
        full_params = build_runtime_params(spec, blur_mode="subtle")
        raw_hs = getattr(full_params.film_render.halation, "halation_strength", (0.12, 0.035, 0.006))
        raw_sigma = getattr(full_params.film_render.halation, "halation_first_sigma_um", (55.0, 55.0, 55.0))
        # Scale by spec.halation_amount when not overridden
        if spec.halation_override_strength is not None:
            hal_strength = [round(float(x), 4) for x in spec.halation_override_strength]
        else:
            hal_strength = [round(float(x) * spec.halation_amount, 4) for x in raw_hs]
        hal_sigma_um = round(float(raw_sigma[0]) if isinstance(raw_sigma, (tuple, list)) else float(raw_sigma), 2)

        bake_params = _build_lut_baking_params(spec)
        sim = Simulator(bake_params)
        out_srgb = sim.process(grid_img_lin)

    flat_out = np.clip(image_as_grid(out_srgb, resolution), 0.0, 1.0)
    # Lut.table shape (N, N, N, 3) indexed [b, g, r] matching Adobe .cube canonical order
    table = flat_out.reshape(resolution, resolution, resolution, 3)
    lut = Lut(
        table=table,
        domain_min=(0.0, 0.0, 0.0),
        domain_max=(1.0, 1.0, 1.0),
        title=f"Filmic {spec.name} (ACEScct to sRGB)",
    )

    recipe_entry = {
        "id": spec.id,
        "name": spec.name,
        "short": spec.short,
        "tagline": spec.tagline,
        "category": spec.category,
        "film_profile": spec.film_profile,
        "print_profile": spec.print_profile,
        "is_bw": spec.is_bw,
        "scan_film": spec.scan_film,
        "lut_file": f"{spec.id}.cube",
        "lut_size": resolution,
        "lut_input_space": "ACEScct",
        "lut_output_space": "sRGB",
        "shadow_lift": spec.shadow_lift,
        "exposure_ev_bias": spec.exposure_ev_bias,
        "halation_amount": spec.halation_amount,
        "halation_rgb_strength": hal_strength,
        "halation_sigma_um": hal_sigma_um,
        "diffusion_strength": spec.diffusion_strength,
        "grain_active": spec.grain_active,
        "grain_particle_area_um2": spec.grain_particle_area_um2,
        "film_format_mm": spec.film_format_mm,
        "accent_hex": _accent_color_for(spec.id),
    }
    return lut, recipe_entry


def _accent_color_for(preset_id: str) -> str:
    palette = {
        "portra_400": "#E6B88A",
        "portra_160": "#EED2B5",
        "portra_800": "#DF9A57",
        "portra_800_p1": "#D4843E",
        "fuji_400h": "#8ECBB8",
        "gold_200": "#EAB844",
        "ultramax_400": "#E59849",
        "superia_400": "#77BF8E",
        "ektar_100": "#E05A47",
        "velvia_100": "#55B86E",
        "provia_100f": "#68A8E0",
        "ektachrome_100": "#5D9CE6",
        "kodachrome_64": "#C9563C",
        "vision3_50d": "#C7A77C",
        "vision3_250d": "#6CB2B8",
        "vision3_200t": "#5F8FC2",
        "cinestill_800t": "#E85445",
        "ilford_hp5": "#B8BCC2",
        "leica_m9_ccd": "#D64545",
        "ccd_digicam": "#5CB8D6",
    }
    return palette.get(preset_id, "#D9A46B")


def verify_lut_parity(spec: FilmPresetSpec, lut: Lut) -> tuple[float, float]:
    """Compare direct spektrafilm output vs. 3D LUT trilinear lookup on a synthetic test chart."""
    n = lut.resolution
    axis = np.linspace(0.0, 1.0, n)
    # lut.table is indexed [b, g, r]
    interp = RegularGridInterpolator((axis, axis, axis), lut.table, method="linear", bounds_error=False, fill_value=None)

    # Synthetic Macbeth-like primaries + neutral exposure ramp from -3.5 EV to +4.5 EV in linear AP1
    rng = np.random.default_rng(123)
    stops = np.linspace(-3.5, 4.5, 17)
    neutrals = np.stack([0.18 * (2.0 ** stops)] * 3, axis=-1)
    ch_colors = rng.uniform(0.02, 1.5, size=(64, 3))
    samples_ap1 = np.concatenate([neutrals, ch_colors], axis=0).astype(np.float32)
    img_ap1 = samples_ap1.reshape(1, -1, 3)

    if spec.is_bw:
        ref = _eval_ilford_hp5_pixel_curve(img_ap1).reshape(-1, 3)
    elif spec.film_profile == "leica_m9_ccd":
        ref = _eval_leica_m9_ccd_pixel_curve(img_ap1).reshape(-1, 3)
    elif spec.film_profile == "ccd_digicam":
        ref = _eval_ccd_digicam_pixel_curve(img_ap1).reshape(-1, 3)
    else:
        sim = Simulator(_build_lut_baking_params(spec))
        ref = np.clip(sim.process(img_ap1), 0.0, 1.0).reshape(-1, 3)

    acescct = np.clip(encode_cctf(samples_ap1, "ACEScct"), 0.0, 1.0)
    # Query in [b, g, r] order matching table axes
    pts_bgr = acescct[:, [2, 1, 0]]
    pred = np.clip(interp(pts_bgr), 0.0, 1.0)

    diff = np.abs(ref - pred)
    mean_err = float(np.mean(diff))
    max_err = float(np.max(diff))
    return mean_err, max_err


def main() -> None:
    parser = argparse.ArgumentParser(description="Bake 33x33x33 ACEScct->sRGB LUTs and recipes.json for FilmicApp")
    parser.add_argument(
        "--out",
        type=Path,
        default=_REPO_ROOT / "ios" / "FilmicApp" / "Resources",
        help="Output Resources directory (writes recipes.json and LUTs/*.cube)",
    )
    parser.add_argument("--size", type=int, default=33, help="3D LUT grid resolution (default: 33)")
    parser.add_argument("--subset", action="store_true", help="Bake only the 10-stock subset instead of all 18 recipes")
    parser.add_argument("--stocks", type=str, default="", help="Comma-separated list of stock IDs to bake")
    parser.add_argument("--no-verify", action="store_true", help="Skip parity verification")
    args = parser.parse_args()

    if args.stocks:
        stock_ids = [s.strip() for s in args.stocks.split(",") if s.strip()]
    elif args.subset:
        stock_ids = PHASE1_STOCK_IDS
    else:
        stock_ids = [p.id for p in PRESETS]

    specs = [PRESETS_BY_ID[sid] for sid in stock_ids]
    luts_dir = args.out / "LUTs"
    luts_dir.mkdir(parents=True, exist_ok=True)
    cube_fmt = CubeFormat()

    recipes_manifest: list[dict] = []
    t_total = time.perf_counter()
    print(f"Baking {len(specs)} recipes at {args.size}^3 (ACEScct -> sRGB) into {args.out}...")

    for idx, spec in enumerate(specs, 1):
        t0 = time.perf_counter()
        lut, entry = bake_single_lut(spec, resolution=args.size)
        cube_path = luts_dir / entry["lut_file"]
        cube_fmt.write(
            lut,
            cube_path,
            header_lines=[
                f"FilmicApp Physical Film Recipe: {spec.name}",
                f"Film: {spec.film_profile} | Print: {spec.print_profile}",
                "Input: ACEScct (AP1 primaries, log shaper) | Output: sRGB",
                "Spatial effects (halation, Pro-Mist bloom, grain) applied in linear light on Metal GPU.",
            ],
        )
        verify_msg = ""
        if not args.no_verify:
            mean_err, max_err = verify_lut_parity(spec, lut)
            verify_msg = f" | MAE={mean_err:.4f} max={max_err:.4f}"
        recipes_manifest.append(entry)
        print(
            f"  [{idx:02d}/{len(specs):02d}] {spec.id:15s} -> {cube_path.name:22s} "
            f"({time.perf_counter() - t0:.2f}s){verify_msg}",
            flush=True,
        )

    manifest_doc = {
        "schema_version": 1,
        "lut_size": args.size,
        "lut_input_space": "ACEScct",
        "lut_output_space": "sRGB",
        "recipes": recipes_manifest,
    }
    manifest_path = args.out / "recipes.json"
    manifest_path.write_text(json.dumps(manifest_doc, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"\nDone in {time.perf_counter() - t_total:.2f}s! Wrote {manifest_path} and {len(specs)} .cube LUTs.")


if __name__ == "__main__":
    main()
