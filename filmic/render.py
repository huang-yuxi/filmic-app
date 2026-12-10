"""Batch renderer for the 36-photo RAW film emulation suite (10 recipes + blur & face-metering toggles)."""

from __future__ import annotations

import argparse
from concurrent.futures import ProcessPoolExecutor, as_completed
import json
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

_SPEKTRA_SRC = Path(__file__).resolve().parent.parent / "vendor" / "spektrafilm" / "src"
if str(_SPEKTRA_SRC) not in sys.path:
    sys.path.insert(0, str(_SPEKTRA_SRC))

from spektrafilm import Simulator  # noqa: E402

from filmic.presets import (
    BLUR_TOGGLE_STOCKS,
    FACE_TOGGLE_STOCKS,
    PRESETS,
    PRESETS_BY_ID,
    FilmPresetSpec,
    build_runtime_params,
)
from filmic.tone import (
    apply_lens_correction,
    apply_subtle_shadow_lift,
    compute_auto_exposure_ev,
    decode_raw_linear_aces,
    detect_faces_fallback,
    read_exif_ev100,
    render_clean_baseline_srgb,
    render_ilford_hp5_bw,
)


_WORKER_SIMULATORS: dict[tuple[str, str], Simulator] = {}
_WORKER_SPECS: list[FilmPresetSpec] = []


def _init_worker(preset_ids: list[str], skip_existing: bool) -> None:
    global _WORKER_SIMULATORS, _WORKER_SPECS
    _WORKER_SPECS = [PRESETS_BY_ID[pid] for pid in preset_ids]
    _WORKER_SIMULATORS = {}
    # Lazy-create simulators inside worker only when a missing output actually needs it!


def _get_simulator(spec: FilmPresetSpec, blur_mode: str) -> Simulator:
    key = (spec.id, blur_mode)
    sim = _WORKER_SIMULATORS.get(key)
    if sim is None:
        sim = Simulator(build_runtime_params(spec, blur_mode=blur_mode))
        _WORKER_SIMULATORS[key] = sim
    return sim


def save_srgb_jpg(rgb_float: np.ndarray, out_path: Path, quality: int = 91) -> None:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    arr = np.clip(rgb_float * 255.0 + 0.5, 0, 255).astype(np.uint8)
    Image.fromarray(arr, mode="RGB").save(out_path, format="JPEG", quality=quality, subsampling=0)


def copy_resized_ref(ref_path: Path, out_path: Path, max_long_edge: int) -> bool:
    if not ref_path or not ref_path.exists():
        return False
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with Image.open(ref_path) as im:
        im = ImageOps.exif_transpose(im).convert("RGB")
        im.thumbnail((max_long_edge, max_long_edge), Image.Resampling.LANCZOS)
        im.save(out_path, format="JPEG", quality=90)
    return True


def _render_stock(spec: FilmPresetSpec, rgb_in: np.ndarray, blur_mode: str, seed: int) -> np.ndarray:
    if spec.is_bw:
        return render_ilford_hp5_bw(rgb_in, blur_mode=blur_mode, seed=seed)
    return _get_simulator(spec, blur_mode).process(rgb_in)


def _process_one(item: dict, out_dir_str: str, max_edge: int, skip_existing: bool = True) -> tuple[dict, str]:
    t_img = time.perf_counter()
    out_dir = Path(out_dir_str)
    slug = item["slug"]
    raw_path = Path(item["local_raw"])

    # 1. Read EXIF EV100 & decode RAW -> linear ACES2065-1 + automatic lens correction (distortion/vignette/CA)
    exif_info = read_exif_ev100(raw_path)
    rgb_raw, dims = decode_raw_linear_aces(raw_path, max_long_edge=max_edge)
    rgb_raw, lens_corr_label = apply_lens_correction(rgb_raw, raw_path)

    # Use precomputed InsightFace boxes from manifest if available; fallback to OpenCV Haar
    faces = item.get("faces") or []
    if not faces and item.get("people_count", 0) > 0:
        faces = detect_faces_fallback(rgb_raw)
    has_faces = len(faces) > 0

    # 2. Compute Scene Metering (face_priority=False) AND Face-Priority Metering (face_priority=True)
    ev_scene, stats_scene = compute_auto_exposure_ev(
        rgb_raw, exif_ev100=exif_info["ev100"], faces=faces, face_priority=False
    )
    if has_faces:
        ev_face, stats_face = compute_auto_exposure_ev(
            rgb_raw, exif_ev100=exif_info["ev100"], faces=faces, face_priority=True
        )
    else:
        ev_face, stats_face = ev_scene, stats_scene

    face_differs = has_faces and (
        abs(stats_face["face_delta_ev"]) >= 0.05 or stats_face["face_shadow_extra"] >= 0.05
    )

    rgb_scene_anc = rgb_raw * np.float32(2.0 ** ev_scene)
    rgb_face_anc = rgb_raw * np.float32(2.0 ** ev_face) if face_differs else rgb_scene_anc

    # Structure: variants[preset_id][blur_mode][face_key] -> relative jpg path
    variants: dict[str, dict[str, dict[str, str]]] = {}

    # 3. Clean baselines (face_off + face_on if face differs)
    base_off_rel = f"images_v2/{slug}/baseline_off.jpg"
    if not (skip_existing and (out_dir / base_off_rel).exists()):
        rgb_b_off, _ = apply_subtle_shadow_lift(rgb_scene_anc, strength=0.85, scene_key=stats_scene["scene_key"])
        save_srgb_jpg(render_clean_baseline_srgb(rgb_b_off), out_dir / base_off_rel)
    variants["baseline"] = {"subtle": {"off": base_off_rel, "on": base_off_rel}}

    if face_differs:
        base_on_rel = f"images_v2/{slug}/baseline_on.jpg"
        if not (skip_existing and (out_dir / base_on_rel).exists()):
            rgb_b_on, _ = apply_subtle_shadow_lift(
                rgb_face_anc,
                strength=0.85,
                scene_key=stats_face["scene_key"],
                extra_ev=stats_face["face_shadow_extra"],
            )
            save_srgb_jpg(render_clean_baseline_srgb(rgb_b_on), out_dir / base_on_rel)
        variants["baseline"]["subtle"]["on"] = base_on_rel

    # Optional resized Lightroom reference
    if item.get("local_ref_jpg"):
        ref_rel = f"images_v2/{slug}/ref_lr.jpg"
        if (skip_existing and (out_dir / ref_rel).exists()) or copy_resized_ref(Path(item["local_ref_jpg"]), out_dir / ref_rel, max_edge):
            variants["ref_lr"] = {"subtle": {"off": ref_rel, "on": ref_rel}}

    # 4. Render film recipes (skipping already-rendered files when skip_existing=True)
    rendered_new = 0
    for spec in _WORKER_SPECS:
        variants[spec.id] = {}
        blur_modes = ("crisp", "subtle", "dreamy") if spec.id in BLUR_TOGGLE_STOCKS else ("subtle",)

        rgb_in_on = None
        rgb_in_off = None

        for bm in blur_modes:
            rel_on = f"images_v2/{slug}/{spec.id}_{bm}_on.jpg"
            if not (skip_existing and (out_dir / rel_on).exists()):
                if rgb_in_on is None:
                    rgb_in_on, _ = apply_subtle_shadow_lift(
                        rgb_face_anc,
                        strength=spec.shadow_lift,
                        scene_key=stats_face["scene_key"],
                        extra_ev=stats_face["face_shadow_extra"] if face_differs else 0.0,
                    )
                out_on = _render_stock(spec, rgb_in_on, blur_mode=bm, seed=item["idx"] * 17)
                save_srgb_jpg(out_on, out_dir / rel_on)
                rendered_new += 1
            variants[spec.id][bm] = {"on": rel_on, "off": rel_on}

            if face_differs and spec.id in FACE_TOGGLE_STOCKS and bm == "subtle":
                rel_off = f"images_v2/{slug}/{spec.id}_{bm}_off.jpg"
                if not (skip_existing and (out_dir / rel_off).exists()):
                    if rgb_in_off is None:
                        rgb_in_off, _ = apply_subtle_shadow_lift(
                            rgb_scene_anc,
                            strength=spec.shadow_lift,
                            scene_key=stats_scene["scene_key"],
                            extra_ev=0.0,
                        )
                    out_off = _render_stock(spec, rgb_in_off, blur_mode=bm, seed=item["idx"] * 17)
                    save_srgb_jpg(out_off, out_dir / rel_off)
                    rendered_new += 1
                variants[spec.id][bm]["off"] = rel_off

    elapsed = time.perf_counter() - t_img
    face_tag = (
        f"FACE({len(faces)}): dEV={stats_face['face_delta_ev']:+.2f} dSh={stats_face['face_shadow_extra']:+.2f}"
        if face_differs
        else (f"face({len(faces)}:ok)" if has_faces else "no-face")
    )
    ev100_str = f"{exif_info['ev100']:.1f}" if exif_info["ev100"] is not None else "n/a"
    lc_tag = "LC:Y" if lens_corr_label else "LC:N"
    log_line = (
        f"#{item['idx']:02d} {slug} | EV100={ev100_str:4s} {lc_tag} key={stats_scene['scene_key']:6s} "
        f"EV={ev_scene:+.2f} | {face_tag:28s} | {elapsed:.1f}s"
    )

    record = {
        "idx": item["idx"],
        "slug": slug,
        "bucket": item["bucket"],
        "model": item["model"],
        "make": item["make"],
        "lens": item.get("lens") or "",
        "lens_corrected": lens_corr_label,
        "raw_ext": item["raw_ext"],
        "taken_at": item.get("taken_at") or "",
        "keeper": item["keeper"],
        "caption_en": item.get("caption_en") or "",
        "dims": dims,
        "exif": exif_info,
        "faces": faces,
        "face_differs": face_differs,
        "stats_scene": stats_scene,
        "stats_face": stats_face,
        "variants": variants,
    }
    return record, log_line


def main() -> None:
    parser = argparse.ArgumentParser(description="Render 36 RAW samples across 10 recipes + blur/face toggles")
    parser.add_argument("--manifest", type=Path, default=Path(r"j:\filmic-app\samples\manifest.json"))
    parser.add_argument("--out", type=Path, default=Path(r"j:\filmic-app\samples_preview"))
    parser.add_argument("--max-edge", type=int, default=1000)
    parser.add_argument("--indices", type=str, default="")
    parser.add_argument("--workers", type=int, default=10)
    parser.add_argument("--overwrite", action="store_true", help="Force re-render even if file exists")
    args = parser.parse_args()

    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    if args.indices:
        wanted = {int(x.strip()) for x in args.indices.split(",") if x.strip()}
        items = [m for m in manifest if m["idx"] in wanted]
    else:
        items = manifest

    preset_ids = [p.id for p in PRESETS]
    n_workers = max(1, min(args.workers, len(items)))
    print(
        f"Rendering {len(items)} RAWs x {len(PRESETS)} recipes (+ Crisp/Dreamy blur & Face-Priority toggles) "
        f"using {n_workers} workers...",
        flush=True,
    )

    t_all = time.perf_counter()
    results = []
    with ProcessPoolExecutor(
        max_workers=n_workers,
        initializer=_init_worker,
        initargs=(preset_ids, not args.overwrite),
    ) as ex:
        futs = [ex.submit(_process_one, item, str(args.out), args.max_edge, not args.overwrite) for item in items]
        done = 0
        for fut in as_completed(futs):
            rec, msg = fut.result()
            results.append(rec)
            done += 1
            print(f"[{done:02d}/{len(items):02d}] {msg}", flush=True)

    results.sort(key=lambda r: r["idx"])
    meta = {
        "blur_toggle_stocks": BLUR_TOGGLE_STOCKS,
        "face_toggle_stocks": FACE_TOGGLE_STOCKS,
        "presets": [
            {
                "id": p.id,
                "name": p.name,
                "short": p.short,
                "tagline": p.tagline,
                "category": p.category,
                "film_profile": p.film_profile,
                "print_profile": p.print_profile,
                "scan_film": p.scan_film,
                "is_bw": p.is_bw,
                "shadow_lift": p.shadow_lift,
                "exposure_ev_bias": p.exposure_ev_bias,
                "print_exposure": p.print_exposure,
                "y_filter_shift": p.y_filter_shift,
                "m_filter_shift": p.m_filter_shift,
                "halation_amount": p.halation_amount,
                "grain_particle_area_um2": p.grain_particle_area_um2,
                "film_format_mm": p.film_format_mm,
                "diffusion_strength": p.diffusion_strength,
            }
            for p in PRESETS
        ],
        "items": results,
    }
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / "render_meta_v2.json").write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")

    from filmic.gallery import write_gallery_html

    html_path = write_gallery_html(args.out, meta)
    print(f"\nDone! Rendered {len(results)} photos in {time.perf_counter() - t_all:.1f}s.", flush=True)
    print(f"Gallery updated: {html_path}", flush=True)


if __name__ == "__main__":
    main()
