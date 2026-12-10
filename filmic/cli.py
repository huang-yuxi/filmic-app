"""Standalone one-click CLI to process any camera RAW (or folder of RAWs) with Filmic Lab recipes."""

from __future__ import annotations

import argparse
import sys
import time
from pathlib import Path

import numpy as np

_SPEKTRA_SRC = Path(__file__).resolve().parent.parent / "vendor" / "spektrafilm" / "src"
if str(_SPEKTRA_SRC) not in sys.path:
    sys.path.insert(0, str(_SPEKTRA_SRC))

from spektrafilm import Simulator  # noqa: E402

from filmic.presets import PRESETS, PRESETS_BY_ID, build_runtime_params
from filmic.render import save_srgb_jpg
from filmic.tone import (
    apply_lens_correction,
    apply_subtle_shadow_lift,
    compute_auto_exposure_ev,
    decode_raw_linear_aces,
    detect_faces_fallback,
    read_exif_ev100,
    render_ilford_hp5_bw,
)

RAW_EXTENSIONS = {".arw", ".dng", ".cr2", ".cr3", ".nef", ".raf", ".orf", ".rw2"}


def collect_raws(target: Path) -> list[Path]:
    if target.is_file():
        return [target]
    return sorted(p for p in target.rglob("*") if p.is_file() and p.suffix.lower() in RAW_EXTENSIONS)


def main() -> None:
    parser = argparse.ArgumentParser(description="One-click automated RAW film emulation CLI")
    parser.add_argument("input", nargs="?", type=Path, help="Path to a RAW file or directory of RAW files")
    parser.add_argument("-o", "--out", type=Path, default=Path("out"), help="Output directory (default: ./out)")
    parser.add_argument(
        "-s",
        "--stock",
        type=str,
        default="portra_400",
        help=f"Film recipe ID (default: portra_400). Use --list-stocks to see all {len(PRESETS)} recipes.",
    )
    parser.add_argument(
        "--blur",
        choices=["crisp", "subtle", "dreamy"],
        default="subtle",
        help="Optical halation / Pro-Mist bloom level (default: subtle)",
    )
    parser.add_argument(
        "--face-metering",
        action=argparse.BooleanOptionalAction,
        default=True,
        help="Enable or disable face-priority exposure metering (default: on)",
    )
    parser.add_argument(
        "--lens-correction",
        action=argparse.BooleanOptionalAction,
        default=True,
        help="Enable or disable automatic lensfun distortion/vignetting correction (default: on)",
    )
    parser.add_argument("--max-edge", type=int, default=0, help="Resize long edge px (0 = full sensor resolution)")
    parser.add_argument("--quality", type=int, default=93, help="JPEG output quality (default: 93)")
    parser.add_argument("--list-stocks", action="store_true", help="List all available film recipes and exit")
    args = parser.parse_args()

    if args.list_stocks:
        for p in PRESETS:
            print(f"  {p.id:16s} | {p.category:18s} | {p.name} — {p.tagline}")
        return

    if not args.input:
        parser.error("Provide an input RAW file or directory (or use --list-stocks).")
    if args.stock not in PRESETS_BY_ID:
        parser.error(f"Unknown stock '{args.stock}'. Run with --list-stocks to see valid IDs.")

    raws = collect_raws(args.input)
    if not raws:
        print(f"No RAW files found in {args.input}")
        return

    spec = PRESETS_BY_ID[args.stock]
    sim = None if spec.is_bw else Simulator(build_runtime_params(spec, blur_mode=args.blur))
    args.out.mkdir(parents=True, exist_ok=True)

    print(
        f"Processing {len(raws)} RAW file(s) with {spec.name} "
        f"[blur={args.blur}, face={args.face_metering}, lens={args.lens_correction}]..."
    )
    for idx, raw_path in enumerate(raws, 1):
        t0 = time.perf_counter()
        exif = read_exif_ev100(raw_path)
        rgb, _ = decode_raw_linear_aces(raw_path, max_long_edge=args.max_edge)
        lens_label = ""
        if args.lens_correction:
            rgb, lens_label = apply_lens_correction(rgb, raw_path)

        faces = detect_faces_fallback(rgb) if args.face_metering else []
        ev, stats = compute_auto_exposure_ev(
            rgb, exif_ev100=exif["ev100"], faces=faces, face_priority=args.face_metering
        )
        rgb_anc = rgb * np.float32(2.0 ** ev)
        rgb_in, lift_ev = apply_subtle_shadow_lift(
            rgb_anc,
            strength=spec.shadow_lift,
            scene_key=stats["scene_key"],
            extra_ev=stats["face_shadow_extra"],
        )

        if spec.is_bw:
            out_srgb = render_ilford_hp5_bw(rgb_in, blur_mode=args.blur, seed=idx * 17)
        else:
            out_srgb = sim.process(rgb_in)

        out_file = args.out / f"{raw_path.stem}_{spec.id}_{args.blur}.jpg"
        save_srgb_jpg(out_srgb, out_file, quality=args.quality)
        print(
            f"[{idx:02d}/{len(raws):02d}] {raw_path.name} -> {out_file.name} "
            f"(key={stats['scene_key']}, EV={ev:+.2f}, lift={lift_ev:.2f}EV"
            f"{', ' + lens_label if lens_label else ''}) [{time.perf_counter() - t0:.2f}s]"
        )


if __name__ == "__main__":
    main()
