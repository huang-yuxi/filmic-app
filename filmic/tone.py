"""Scene-referred RAW decoding, EXIF EV100, face-aware auto-exposure, halo-free shadow lift, and B&W emulsion."""

from __future__ import annotations

import math
import sys
from pathlib import Path
import cv2
import exiv2
import lensfunpy
import numpy as np
import rawpy
from scipy.ndimage import map_coordinates

_SPEKTRA_SRC = Path(__file__).resolve().parent.parent / "vendor" / "spektrafilm" / "src"
if str(_SPEKTRA_SRC) not in sys.path:
    sys.path.insert(0, str(_SPEKTRA_SRC))

from spektrafilm.utils import raw_file_processor as _rfp  # noqa: E402


# ACES2065-1 (AP0) relative luminance weights (Y row of AP0->XYZ matrix)
_AP0_LUMA = np.array([0.34396645, 0.72816610, -0.07213255], dtype=np.float32)

# AP0 (ACES2065-1) -> linear sRGB matrix (Bradford D60 -> D65)
_AP0_TO_SRGB = np.array(
    [
        [2.52168619, -1.13413099, -0.38755520],
        [-0.27647991, 1.37271909, -0.09623917],
        [-0.01537806, -0.15297534, 1.16835340],
    ],
    dtype=np.float32,
)


def _parse_rational(s: str) -> float | None:
    s = s.strip().split()[0]
    if "/" in s:
        a, b = s.split("/", 1)
        try:
            bf = float(b)
            return float(a) / bf if bf != 0 else None
        except Exception:
            return None
    try:
        return float(s)
    except Exception:
        return None


def read_exif_ev100(raw_path: str | Path) -> dict:
    """Read ISO, shutter speed, aperture from RAW EXIF and compute true scene EV100."""
    info = {"iso": None, "shutter": None, "fnumber": None, "ev100": None}
    try:
        im = exiv2.ImageFactory.open(str(raw_path))
        im.readMetadata()
        ed = im.exifData()
        iso = _parse_rational(str(ed["Exif.Photo.ISOSpeedRatings"].value())) if "Exif.Photo.ISOSpeedRatings" in ed else None
        exp = _parse_rational(str(ed["Exif.Photo.ExposureTime"].value())) if "Exif.Photo.ExposureTime" in ed else None
        fnum = _parse_rational(str(ed["Exif.Photo.FNumber"].value())) if "Exif.Photo.FNumber" in ed else None
        info["iso"] = iso
        info["shutter"] = exp
        info["fnumber"] = fnum
        if iso and exp and fnum and iso > 0 and exp > 0 and fnum > 0:
            info["ev100"] = round(math.log2((fnum * fnum) / exp) - math.log2(iso / 100.0), 2)
    except Exception:
        pass
    return info


def decode_raw_linear_aces(raw_path: str | Path, max_long_edge: int = 1000) -> tuple[np.ndarray, dict]:
    """Decode a camera RAW file into linear float32 ACES2065-1 RGB."""
    raw_path = Path(raw_path)
    with rawpy.imread(str(raw_path)) as raw:
        rgb16 = raw.postprocess(
            use_camera_wb=True,
            output_color=rawpy.ColorSpace.ACES,
            output_bps=16,
            no_auto_bright=True,
            gamma=(1, 1),
            demosaic_algorithm=rawpy.DemosaicAlgorithm.AHD,
            highlight_mode=rawpy.HighlightMode.Blend,
            half_size=False,
        )
        orig_h, orig_w = rgb16.shape[:2]

    rgb = rgb16.astype(np.float32) / 65535.0
    if max_long_edge and max(orig_h, orig_w) > max_long_edge:
        scale = max_long_edge / float(max(orig_h, orig_w))
        new_w = max(1, int(round(orig_w * scale)))
        new_h = max(1, int(round(orig_h * scale)))
        rgb = cv2.resize(rgb, (new_w, new_h), interpolation=cv2.INTER_AREA)

    rgb = np.maximum(rgb, 0.0)
    return rgb, {"orig_w": orig_w, "orig_h": orig_h, "work_w": rgb.shape[1], "work_h": rgb.shape[0]}


def apply_lens_correction(rgb_aces: np.ndarray, raw_path: str | Path) -> tuple[np.ndarray, str]:
    """Apply automatic lensfun distortion, vignetting, and chromatic aberration correction.

    Supports interchangeable lenses (Sony FE/E, Sigma, Tamron, Leica M) AND fixed-lens
    cameras like Leica Q2 (where lensfun registers a single camera-bound lens profile).
    Skips smartphones (iPhone ProRAW is already geometry-corrected in-camera).
    """
    try:
        exif_meta = _rfp._read_exif_metadata(raw_path)
    except Exception:
        return rgb_aces, ""

    if not exif_meta.make and not exif_meta.model:
        return rgb_aces, ""
    if "apple" in (exif_meta.make or "").lower() or "iphone" in (exif_meta.model or "").lower():
        return rgb_aces, ""

    db = lensfunpy.Database()
    cameras = db.find_cameras(exif_meta.make, exif_meta.model, loose_search=True)
    if not cameras:
        return rgb_aces, ""
    camera = cameras[0]

    # Try normal lens match first; if empty, check if this is a fixed-lens camera (e.g., Leica Q2)
    lens = None
    if exif_meta.lens_model and exif_meta.lens_model.strip().lower() not in {"", "not selected", "uncoded lens"}:
        candidates = _rfp._find_lens_candidates(db, camera, exif_meta)
        if candidates:
            lens = _rfp._select_lens_candidate(candidates, exif_meta)

    if lens is None:
        cam_lenses = db.find_lenses(camera)
        if len(cam_lenses) == 1:
            lens = cam_lenses[0]

    if lens is None:
        return rgb_aces, ""

    focal = exif_meta.focal_length or getattr(lens, "min_focal", 0.0) or 28.0
    aperture = exif_meta.f_number or getattr(lens, "min_aperture", 0.0) or 2.8
    height, width = rgb_aces.shape[:2]

    try:
        mod = lensfunpy.Modifier(lens, camera.crop_factor, width, height)
        mod.initialize(
            float(focal),
            float(aperture),
            distance=1000.0,
            pixel_format=np.float32,
            flags=lensfunpy.ModifyFlags.ALL,
        )
        rgb = np.ascontiguousarray(rgb_aces, dtype=np.float32).copy()
        mod.apply_color_modification(rgb)
        undist_coords = mod.apply_subpixel_geometry_distortion()
        if undist_coords is not None:
            corrected = np.empty_like(rgb)
            for c in range(3):
                corrected[:, :, c] = map_coordinates(
                    rgb[:, :, c],
                    [undist_coords[:, :, c, 1], undist_coords[:, :, c, 0]],
                    order=1,
                    mode="nearest",
                )
            rgb = corrected
        rgb = np.maximum(rgb, 0.0)
        label = f"{getattr(lens, 'model', exif_meta.lens_model)} @ {focal:.0f}mm"
        return rgb, label
    except Exception:
        return rgb_aces, ""


def luminance_aces(rgb: np.ndarray) -> np.ndarray:
    """Compute positive linear luminance Y from ACES2065-1 RGB."""
    y = rgb[..., 0] * _AP0_LUMA[0] + rgb[..., 1] * _AP0_LUMA[1] + rgb[..., 2] * _AP0_LUMA[2]
    return np.maximum(y, 1e-6)


def detect_faces_fallback(rgb_aces: np.ndarray) -> list[dict]:
    """Standalone OpenCV Haar face detector fallback when no precomputed face boxes exist."""
    if not hasattr(cv2, "CascadeClassifier") or not hasattr(cv2, "data"):
        return []
    preview = render_clean_baseline_srgb(rgb_aces)
    gray = cv2.cvtColor((preview * 255).astype(np.uint8), cv2.COLOR_RGB2GRAY)
    h, w = gray.shape
    cascade = cv2.CascadeClassifier(str(Path(cv2.data.haarcascades) / "haarcascade_frontalface_default.xml"))
    rects = cascade.detectMultiScale(gray, scaleFactor=1.12, minNeighbors=6, minSize=(max(24, w // 25), max(24, h // 25)))
    faces = []
    for x, y, fw, fh in rects:
        faces.append({"x": float(x) / w, "y": float(y) / h, "w": float(fw) / w, "h": float(fh) / h, "score": 0.7})
    return faces


def guided_filter_gray(guide: np.ndarray, src: np.ndarray, radius: int, eps: float) -> np.ndarray:
    """Exact O(N) He-Sun-Tang edge-preserving guided filter on 2D float32 arrays."""
    ksize = (2 * radius + 1, 2 * radius + 1)
    mean_i = cv2.boxFilter(guide, cv2.CV_32F, ksize, borderType=cv2.BORDER_REFLECT)
    mean_p = cv2.boxFilter(src, cv2.CV_32F, ksize, borderType=cv2.BORDER_REFLECT)
    corr_i = cv2.boxFilter(guide * guide, cv2.CV_32F, ksize, borderType=cv2.BORDER_REFLECT)
    corr_ip = cv2.boxFilter(guide * src, cv2.CV_32F, ksize, borderType=cv2.BORDER_REFLECT)

    var_i = np.maximum(corr_i - mean_i * mean_i, 0.0)
    cov_ip = corr_ip - mean_i * mean_p

    a = cov_ip / (var_i + eps)
    b = mean_p - a * mean_i

    mean_a = cv2.boxFilter(a, cv2.CV_32F, ksize, borderType=cv2.BORDER_REFLECT)
    mean_b = cv2.boxFilter(b, cv2.CV_32F, ksize, borderType=cv2.BORDER_REFLECT)
    return mean_a * guide + mean_b


def compute_auto_exposure_ev(
    rgb_aces: np.ndarray,
    exif_ev100: float | None = None,
    faces: list[dict] | None = None,
    face_priority: bool = False,
) -> tuple[float, dict]:
    """Estimate mood-preserving exposure shift (EV), with EXIF EV100 & optional Face-Priority metering."""
    y = luminance_aces(rgb_aces)
    h, w = y.shape
    cy0, cy1 = int(h * 0.1), int(h * 0.9)
    cx0, cx1 = int(w * 0.1), int(w * 0.9)
    y_roi = y[cy0:cy1, cx0:cx1]

    p10, p25, p50, p85, p95, p99 = np.percentile(y_roi, [10, 25, 50, 85, 95, 99])
    dark_frac = float(np.mean(y_roi < 0.015))
    bright_frac = float(np.mean(y_roi > 0.45))

    # EXIF-anchored night detection: sunlit high-contrast portraits (EV100 >= 8.5) are NEVER night!
    hist_looks_night = (p50 < 0.025 and dark_frac > 0.35) or (p85 < 0.06)
    if exif_ev100 is not None:
        is_night = (exif_ev100 <= 6.8 and hist_looks_night) or (exif_ev100 <= 4.2 and p50 < 0.05)
    else:
        is_night = hist_looks_night

    is_high_key = (p50 > 0.28 and bright_frac > 0.25)

    if is_night:
        if p99 > 0.05:
            target_ev = float(np.log2(0.75 / max(p99, 1e-4)))
            ev_mid = float(np.log2(0.11 / max(p85, 1e-4)))
            scene_ev = 0.45 * target_ev + 0.55 * ev_mid
        else:
            scene_ev = float(np.log2(0.08 / max(p85, 1e-4)))
        scene_ev = float(np.clip(scene_ev, -0.4, 1.55))
        scene_key = "night"
    elif is_high_key:
        scene_ev = float(np.log2(0.26 / max(p50, 1e-4)))
        scene_ev = float(np.clip(scene_ev, -0.7, 0.9))
        scene_key = "high_key"
    else:
        log_mean = float(np.exp(np.mean(np.log(np.clip(y_roi, 1e-4, 4.0)))))
        ev_mid = float(np.log2(0.185 / max(log_mean, 1e-4)))
        ev_hi_cap = float(np.log2(1.85 / max(p99, 1e-4)))
        scene_ev = min(ev_mid, max(ev_hi_cap, -0.4))
        scene_ev = float(np.clip(scene_ev, -0.75, 1.65))
        scene_key = "normal"

    # Optional Face-Priority Metering: measure skin luminance inside detected face boxes
    ev = scene_ev
    face_delta_ev = 0.0
    face_shadow_extra = 0.0
    face_luma_anchored = None

    if face_priority and faces:
        weighted_y = 0.0
        total_w = 0.0
        for f in faces:
            x0 = max(0, int(f["x"] * w))
            y0 = max(0, int(f["y"] * h))
            x1 = min(w, int((f["x"] + f["w"]) * w))
            y1 = min(h, int((f["y"] + f["h"]) * h))
            if x1 - x0 < 6 or y1 - y0 < 6:
                continue
            # Use inner 70% of box and 65th percentile to focus on skin rather than hair/eyes
            dx = int((x1 - x0) * 0.15)
            dy = int((y1 - y0) * 0.15)
            patch = y[y0 + dy : max(y0 + dy + 2, y1 - dy), x0 + dx : max(x0 + dx + 2, x1 - dx)]
            if patch.size == 0:
                continue
            skin_y = float(np.percentile(patch, 65))
            weight = float((x1 - x0) * (y1 - y0)) * max(0.3, float(f.get("score", 0.8)))
            weighted_y += skin_y * weight
            total_w += weight

        if total_w > 0:
            raw_face_y = weighted_y / total_w
            # Where does the face currently land after scene_ev?
            face_y_after_scene = raw_face_y * (2.0 ** scene_ev)
            face_luma_anchored = round(face_y_after_scene, 4)

            # Ideal luminous Zone VI skin target in linear ACES (~0.27)
            target_skin_y = 0.27 if scene_key != "night" else 0.17
            desired_delta = float(np.log2(target_skin_y / max(face_y_after_scene, 1e-4)))

            # If face is darker than target (backlit portrait!), split the rescue cleanly:
            # 55% via global exposure nudge (clamped so sky stays creamy) + 45% via targeted shadow lift!
            if desired_delta > 0.15:
                # Don't push p99 past ~2.8 linear (film negative still holds 2.8 cleanly!)
                max_safe_delta = float(np.log2(2.8 / max(p99 * (2.0 ** scene_ev), 1e-4)))
                face_delta_ev = float(np.clip(desired_delta * 0.55, 0.0, min(0.85, max(0.0, max_safe_delta))))
                face_shadow_extra = float(np.clip(desired_delta * 0.45, 0.0, 0.75))
            elif desired_delta < -0.25:
                # Face is slightly hot (direct harsh sun on pale skin): gently pull down exposure
                face_delta_ev = float(np.clip(desired_delta * 0.5, -0.55, 0.0))

            ev = float(np.clip(scene_ev + face_delta_ev, -0.85, 2.0))

    stats = {
        "scene_key": scene_key,
        "exif_ev100": exif_ev100,
        "ev": round(ev, 3),
        "scene_ev": round(scene_ev, 3),
        "face_delta_ev": round(face_delta_ev, 3),
        "face_shadow_extra": round(face_shadow_extra, 3),
        "face_luma": face_luma_anchored,
        "p50": round(float(p50), 4),
        "p99": round(float(p99), 4),
    }
    return ev, stats


def apply_subtle_shadow_lift(
    rgb_aces: np.ndarray,
    strength: float = 1.0,
    scene_key: str = "normal",
    extra_ev: float = 0.0,
) -> tuple[np.ndarray, float]:
    """Lift shadows gently without HDR haloing using an edge-preserving guided filter."""
    if strength <= 0.0 and extra_ev <= 0.0:
        return rgb_aces, 0.0

    y = luminance_aces(rgb_aces)
    log_y = np.log2(np.clip(y, 1e-5, 16.0)).astype(np.float32)

    p05_ev, p98_ev = np.percentile(log_y, [5, 98])
    dr_stops = float(p98_ev - p05_ev)

    if scene_key == "night":
        base_lift_ev = 0.65
    else:
        base_lift_ev = float(np.clip(0.55 + 0.24 * max(dr_stops - 3.0, 0.0), 0.55, 1.55))

    max_lift_ev = float(np.clip(base_lift_ev * strength + extra_ev, 0.0, 2.05))

    long_edge = max(y.shape)
    radius = max(18, int(round(long_edge * 0.05)))
    log_base = guided_filter_gray(log_y, log_y, radius=radius, eps=0.45)

    rel_ev = log_base - (-2.47)
    t_hi = np.clip((0.6 - rel_ev) / 2.4, 0.0, 1.0)
    w_hi = t_hi * t_hi * (3.0 - 2.0 * t_hi)

    t_lo = np.clip((rel_ev - (-7.5)) / 2.2, 0.0, 1.0)
    w_lo = 0.30 + 0.70 * (t_lo * t_lo * (3.0 - 2.0 * t_lo))

    gain_ev = max_lift_ev * w_hi * w_lo
    gain = np.power(2.0, gain_ev, dtype=np.float32)
    return rgb_aces * gain[..., None], round(float(max_lift_ev), 3)


def render_clean_baseline_srgb(rgb_aces: np.ndarray) -> np.ndarray:
    """Render a clean, neutral filmic-shoulder sRGB baseline (no film emulation)."""
    lin = np.tensordot(rgb_aces, _AP0_TO_SRGB.T, axes=([-1], [0]))
    lin = np.maximum(lin, 0.0)
    mapped = lin / (1.0 + 0.45 * lin) * 1.18
    mapped = np.clip(mapped, 0.0, 1.0)
    srgb = np.where(mapped <= 0.0031308, 12.92 * mapped, 1.055 * np.power(mapped, 1.0 / 2.4) - 0.055)
    return np.clip(srgb, 0.0, 1.0).astype(np.float32)


def render_ilford_hp5_bw(rgb_aces: np.ndarray, blur_mode: str = "subtle", seed: int = 42) -> np.ndarray:
    """Classic Ilford HP5+ 400 monochrome film emulation in linear light.

    Panchromatic spectral channel mix (slightly warm skin separation & rich skies),
    optional optical highlight bloom/halation based on blur_mode, classic filmic H-D S-curve,
    and luminance-dependent clumped silver-halide grain.
    """
    lin = np.tensordot(rgb_aces, _AP0_TO_SRGB.T, axes=([-1], [0]))
    lin = np.maximum(lin, 0.0)
    # Panchromatic HP5 weighting (mild yellow-filter sky separation, luminous skin)
    y = 0.34 * lin[..., 0] + 0.54 * lin[..., 1] + 0.12 * lin[..., 2]

    # Optical highlight bloom/scatter depending on blur_mode
    long_edge = max(y.shape)
    if blur_mode == "dreamy":
        hi = np.maximum(y - 0.45, 0.0)
        s1 = max(3, int(round(long_edge * 0.008))) | 1
        s2 = max(9, int(round(long_edge * 0.032))) | 1
        glow = 0.24 * cv2.GaussianBlur(hi, (s1, s1), 0) + 0.16 * cv2.GaussianBlur(hi, (s2, s2), 0)
        y = y + glow
    elif blur_mode == "subtle":
        hi = np.maximum(y - 0.65, 0.0)
        s1 = max(3, int(round(long_edge * 0.006))) | 1
        y = y + 0.10 * cv2.GaussianBlur(hi, (s1, s1), 0)

    # Classic HP5 H-D filmic shoulder & toe curve in log exposure
    log_e = np.log2(np.clip(y * 1.15, 1e-5, 16.0))
    # Smooth sigmoid around mid-gray (-2.3 EV) with open shadows and creamy highlight shoulder
    z = (log_e - (-2.30)) * 0.58
    tone = 1.0 / (1.0 + np.exp(-z))
    # Anchor blacks around 0.015 and whites cleanly up to 0.985
    tone = np.clip((tone - 0.04) / 0.92, 0.0, 1.0)

    # Luminance-dependent clumped silver-halide grain (peaks in midtones, fades in blacks/whites)
    rng = np.random.default_rng(seed)
    grain_amt = 0.032 if blur_mode == "crisp" else (0.048 if blur_mode == "subtle" else 0.056)
    noise = rng.standard_normal(y.shape).astype(np.float32)
    # Clump slightly so grain has realistic silver-crystal texture instead of digital pixel noise
    noise = cv2.GaussianBlur(noise, (3, 3), 0.65)
    envelope = 4.0 * tone * (1.0 - tone)
    out = np.clip(tone + noise * grain_amt * (0.25 + 0.75 * envelope), 0.0, 1.0)

    # Slight warm silver-gelatin paper tint (barely perceptible archival warmth)
    rgb_bw = np.stack([out * 1.005, out * 1.000, out * 0.988], axis=-1)
    return np.clip(rgb_bw, 0.0, 1.0).astype(np.float32)
