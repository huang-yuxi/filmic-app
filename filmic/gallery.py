"""Generate the interactive darkroom gallery with 10 film recipes, optical blur/glow toggle, face-priority toggle, and recipe inspector."""

from __future__ import annotations

import json
from pathlib import Path


_HTML_TEMPLATE = r"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>Filmic Lab — 10 Film Recipes, Optical Glow & Face Metering</title>
<style>
  :root {
    --bg: #0c0c0f;
    --panel: #15151a;
    --card: #1a1a21;
    --border: #2a2a36;
    --text: #eeeef2;
    --muted: #9898a8;
    --accent: #e7aa5e;
    --accent-dim: rgba(231, 170, 94, 0.15);
    --green: #6ad49b;
    --green-dim: rgba(106, 212, 155, 0.14);
    --blue: #7ab8ff;
    --blue-dim: rgba(122, 184, 255, 0.14);
  }
  * { box-sizing: border-box; margin: 0; padding: 0; }
  body {
    background: var(--bg);
    color: var(--text);
    font-family: -apple-system, BlinkMacSystemFont, "Inter", "Segoe UI", sans-serif;
    line-height: 1.45;
  }
  header {
    position: sticky;
    top: 0;
    z-index: 40;
    background: rgba(12, 12, 15, 0.94);
    backdrop-filter: blur(16px);
    border-bottom: 1px solid var(--border);
    padding: 12px 22px;
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 10px;
  }
  .row + .row { margin-top: 9px; }
  .brand { display: flex; align-items: baseline; gap: 10px; margin-right: auto; }
  .brand h1 { font-size: 17px; font-weight: 700; letter-spacing: -0.02em; }
  .brand span { font-size: 12px; color: var(--muted); }

  .pill {
    background: var(--panel);
    color: var(--muted);
    border: 1px solid var(--border);
    border-radius: 999px;
    padding: 5px 11px;
    font-size: 12px;
    cursor: pointer;
    transition: all 0.14s ease;
    user-select: none;
  }
  .pill:hover { color: var(--text); border-color: #4a4a5e; }
  .pill.active {
    background: var(--accent-dim);
    color: var(--accent);
    border-color: var(--accent);
    font-weight: 600;
  }

  .seg-group {
    display: inline-flex;
    align-items: center;
    background: var(--panel);
    border: 1px solid var(--border);
    border-radius: 9px;
    padding: 2px;
    gap: 2px;
  }
  .seg-label {
    font-size: 11.5px;
    color: var(--muted);
    padding: 0 7px 0 6px;
    white-space: nowrap;
  }
  .seg-btn {
    background: transparent;
    color: var(--muted);
    border: none;
    border-radius: 7px;
    padding: 4px 9px;
    font-size: 12px;
    cursor: pointer;
    transition: all 0.12s ease;
  }
  .seg-btn:hover { color: var(--text); }
  .seg-btn.active { background: var(--accent-dim); color: var(--accent); font-weight: 600; }
  .seg-btn.active.green { background: var(--green-dim); color: var(--green); }
  .seg-btn.active.blue { background: var(--blue-dim); color: var(--blue); }

  select {
    background: var(--panel);
    color: var(--text);
    border: 1px solid var(--border);
    border-radius: 8px;
    padding: 5px 9px;
    font-size: 12px;
  }

  .recipe-strip {
    margin-top: 9px;
    padding: 8px 12px;
    background: var(--panel);
    border: 1px solid var(--border);
    border-radius: 9px;
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 14px;
    font-size: 12px;
    color: var(--muted);
  }
  .recipe-strip strong { color: var(--accent); }
  .kv-chips { display: flex; flex-wrap: wrap; gap: 6px; margin-left: auto; }
  .chip {
    background: #1d1d25;
    border: 1px solid #2d2d3a;
    border-radius: 6px;
    padding: 2px 7px;
    font-size: 11px;
    color: #c8c8d4;
  }
  .chip b { color: #fff; font-weight: 600; }

  main {
    padding: 18px 22px 60px;
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(355px, 1fr));
    gap: 16px;
  }
  .card {
    background: var(--card);
    border: 1px solid var(--border);
    border-radius: 12px;
    overflow: hidden;
    display: flex;
    flex-direction: column;
    transition: border-color 0.14s ease, transform 0.14s ease;
  }
  .card:hover { border-color: #4b4b60; transform: translateY(-1px); }
  .img-wrap {
    position: relative;
    aspect-ratio: 3 / 2;
    background: #08080a;
    overflow: hidden;
    cursor: zoom-in;
  }
  .img-wrap img {
    width: 100%;
    height: 100%;
    object-fit: cover;
    display: block;
  }
  .badge {
    position: absolute;
    background: rgba(12, 12, 15, 0.80);
    backdrop-filter: blur(6px);
    padding: 3px 7px;
    border-radius: 6px;
    font-size: 11px;
    border: 1px solid rgba(255,255,255,0.12);
  }
  .badge.tl { top: 9px; left: 9px; font-weight: 600; color: #fff; }
  .badge.tr { top: 9px; right: 9px; color: var(--accent); border-color: rgba(231,170,94,0.3); }
  .badge.bl { bottom: 9px; left: 9px; color: var(--green); border-color: rgba(106,212,155,0.35); }
  .badge.br { bottom: 9px; right: 9px; color: var(--blue); border-color: rgba(122,184,255,0.35); }

  .card-body {
    padding: 11px 13px;
    display: flex;
    flex-direction: column;
    gap: 5px;
    flex: 1;
  }
  .meta-line {
    display: flex;
    justify-content: space-between;
    font-size: 11.5px;
    color: var(--muted);
  }
  .caption {
    font-size: 12.5px;
    color: #d4d4de;
    display: -webkit-box;
    -webkit-line-clamp: 2;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }

  /* Lightbox */
  .lightbox {
    display: none;
    position: fixed;
    inset: 0;
    z-index: 100;
    background: rgba(7, 7, 10, 0.96);
    flex-direction: column;
  }
  .lightbox.open { display: flex; }
  .lb-top {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 10px;
    padding: 11px 18px;
    border-bottom: 1px solid var(--border);
    background: #121217;
  }
  .lb-controls {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    align-items: center;
    font-size: 12px;
  }
  .lb-side {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    background: #1a1a22;
    border: 1px solid var(--border);
    border-radius: 8px;
    padding: 4px 8px;
  }
  .lb-stage {
    flex: 1;
    position: relative;
    display: flex;
    align-items: center;
    justify-content: center;
    overflow: hidden;
    padding: 14px;
    user-select: none;
  }
  .compare-box {
    position: relative;
    max-width: 92vw;
    max-height: 75vh;
    overflow: hidden;
    border-radius: 8px;
    box-shadow: 0 20px 60px rgba(0,0,0,0.65);
    cursor: ew-resize;
  }
  .compare-box img {
    display: block;
    max-width: 92vw;
    max-height: 75vh;
    width: auto;
    height: auto;
    pointer-events: none;
  }
  .compare-overlay { position: absolute; inset: 0; overflow: hidden; }
  .compare-overlay img { width: 100%; height: 100%; object-fit: contain; }
  .split-line {
    position: absolute; top: 0; bottom: 0; width: 2px;
    background: rgba(255,255,255,0.92);
    box-shadow: 0 0 8px rgba(0,0,0,0.85);
    pointer-events: none;
  }
  .split-handle {
    position: absolute; top: 50%; transform: translate(-50%, -50%);
    width: 34px; height: 34px; border-radius: 50%;
    background: rgba(12,12,15,0.88); border: 2px solid #fff; color: #fff;
    display: flex; align-items: center; justify-content: center;
    font-size: 12px; font-weight: 700; pointer-events: none;
  }
  .split-tag {
    position: absolute; bottom: 12px;
    padding: 4px 10px; border-radius: 6px;
    background: rgba(12,12,15,0.84);
    border: 1px solid rgba(255,255,255,0.16);
    font-size: 12px; font-weight: 600; pointer-events: none;
  }
  .split-tag.left { left: 12px; color: #ddd; }
  .split-tag.right { right: 12px; color: var(--accent); }
  .lb-footer {
    padding: 10px 18px;
    border-top: 1px solid var(--border);
    background: #121217;
    display: flex;
    justify-content: space-between;
    align-items: center;
    font-size: 12px;
    color: var(--muted);
  }
  .btn {
    background: var(--panel); color: var(--text);
    border: 1px solid var(--border); border-radius: 8px;
    padding: 5px 11px; font-size: 12px; cursor: pointer;
  }
  .btn:hover { border-color: var(--accent); color: var(--accent); }
</style>
</head>
<body>
<header>
  <div class="row">
    <div class="brand">
      <h1>Filmic Lab</h1>
      <span id="summaryText">Loading...</span>
    </div>

    <div class="seg-group" id="blurGroup" title="Control optical halation & Pro-Mist highlight bloom/blur">
      <span class="seg-label">Optical Glow / Blur:</span>
      <button class="seg-btn" data-blur="crisp">Crisp (Off)</button>
      <button class="seg-btn active blue" data-blur="subtle">Subtle</button>
      <button class="seg-btn" data-blur="dreamy">Dreamy</button>
    </div>

    <div class="seg-group" id="faceGroup" title="Toggle face-priority exposure & shadow rescue on portraits">
      <span class="seg-label">Face Metering:</span>
      <button class="seg-btn active green" data-face="on">ON (Portraits)</button>
      <button class="seg-btn" data-face="off">OFF (Scene)</button>
    </div>

    <select id="bucketFilter">
      <option value="all">All Conditions</option>
      <option value="faces_only">Faces Only (9)</option>
      <option value="night">Night / Dusk</option>
      <option value="golden_hour">Golden Hour / Backlit</option>
      <option value="scenic">Bright Scenic</option>
      <option value="portrait">Portraits</option>
      <option value="indoor">Indoor / Mixed Light</option>
      <option value="vivid_nature">Vivid Nature</option>
    </select>
    <select id="modelFilter"><option value="all">All Cameras</option></select>
  </div>

  <div class="row" id="globalPresets"></div>

  <div class="recipe-strip" id="recipeStrip"></div>
</header>

<main id="grid"></main>

<div class="lightbox" id="lightbox">
  <div class="lb-top">
    <div id="lbTitle" style="font-weight:600; font-size:13.5px;"></div>
    <div class="lb-controls">
      <div class="lb-side">
        <span style="color:#aaa">L:</span>
        <select id="lbLeftStock"></select>
        <select id="lbLeftBlur">
          <option value="crisp">Crisp</option>
          <option value="subtle" selected>Subtle</option>
          <option value="dreamy">Dreamy</option>
        </select>
        <select id="lbLeftFace">
          <option value="on" selected>Face ON</option>
          <option value="off">Face OFF</option>
        </select>
      </div>
      <div class="lb-side">
        <span style="color:var(--accent)">R:</span>
        <select id="lbRightStock"></select>
        <select id="lbRightBlur">
          <option value="crisp">Crisp</option>
          <option value="subtle" selected>Subtle</option>
          <option value="dreamy">Dreamy</option>
        </select>
        <select id="lbRightFace">
          <option value="on" selected>Face ON</option>
          <option value="off">Face OFF</option>
        </select>
      </div>
      <button class="btn" id="lbCompareBlur" title="Compare Crisp vs Dreamy on current stock">Crisp ↔ Dreamy</button>
      <button class="btn" id="lbCompareFace" title="Compare Face OFF vs Face ON">Face OFF ↔ ON</button>
      <button class="btn" id="lbPrev">←</button>
      <button class="btn" id="lbNext">→</button>
      <button class="btn" id="lbClose">✕ Esc</button>
    </div>
  </div>
  <div class="lb-stage">
    <div class="compare-box" id="compareBox">
      <img id="imgRight" src="" alt="" />
      <div class="compare-overlay" id="overlayLeft">
        <img id="imgLeft" src="" alt="" />
      </div>
      <div class="split-line" id="splitLine"></div>
      <div class="split-handle" id="splitHandle">⇄</div>
      <div class="split-tag left" id="tagLeft"></div>
      <div class="split-tag right" id="tagRight"></div>
    </div>
  </div>
  <div class="lb-footer">
    <div id="lbMeta"></div>
    <div>Drag to compare • ← / → navigate • Esc close</div>
  </div>
</div>

<script>
const DATA = __DATA_JSON__;

const EXTRA_MODES = [
  { id: "baseline", short: "RAW Baseline", name: "Clean RAW Baseline", tagline: "Neutral linear ACES decode + guided shadow lift (no film emulation)", category: "Reference" },
  { id: "ref_lr", short: "Existing LR Edit", name: "Existing Lightroom Edit", tagline: "Your previous manual Lightroom JPEG export for reference", category: "Reference" }
];
const ALL_MODES = [...DATA.presets, ...EXTRA_MODES];

let currentStock = "portra_400";
let currentBlur = "subtle";
let currentFace = "on";
let filteredItems = [...DATA.items];
let lbIndex = 0;
let splitPct = 50;

const bucketLabels = {
  night: "Night / Dusk",
  golden_hour: "Golden Hour",
  scenic: "Scenic",
  portrait: "Portrait",
  indoor: "Indoor",
  vivid_nature: "Vivid Nature"
};

function resolveImage(item, stockId, blurMode, faceMode) {
  const s = item.variants[stockId] || item.variants["baseline"];
  const chosenBlur = s[blurMode] ? blurMode : (s["subtle"] ? "subtle" : Object.keys(s)[0]);
  const bmObj = s[chosenBlur];
  const chosenFace = bmObj[faceMode] ? faceMode : (bmObj["on"] ? "on" : Object.keys(bmObj)[0]);
  return {
    src: bmObj[chosenFace],
    actualBlur: chosenBlur,
    actualFace: chosenFace,
    hasBlurVariants: Object.keys(s).length > 1
  };
}

function init() {
  const models = [...new Set(DATA.items.map(i => i.model))].sort();
  const modelSel = document.getElementById("modelFilter");
  models.forEach(m => {
    const opt = document.createElement("option");
    opt.value = m;
    opt.textContent = `${m} (${DATA.items.filter(i => i.model === m).length})`;
    modelSel.appendChild(opt);
  });

  const bar = document.getElementById("globalPresets");
  ALL_MODES.forEach(m => {
    const btn = document.createElement("button");
    btn.className = "pill" + (m.id === currentStock ? " active" : "");
    btn.textContent = m.short;
    btn.dataset.id = m.id;
    btn.onclick = () => { currentStock = m.id; updateControls(); renderGrid(); };
    bar.appendChild(btn);
  });

  document.querySelectorAll("#blurGroup .seg-btn").forEach(b => {
    b.onclick = () => { currentBlur = b.dataset.blur; updateControls(); renderGrid(); };
  });
  document.querySelectorAll("#faceGroup .seg-btn").forEach(b => {
    b.onclick = () => { currentFace = b.dataset.face; updateControls(); renderGrid(); };
  });

  ["lbLeftStock", "lbRightStock"].forEach(id => {
    const sel = document.getElementById(id);
    ALL_MODES.forEach(m => {
      const opt = document.createElement("option");
      opt.value = m.id;
      opt.textContent = m.short;
      sel.appendChild(opt);
    });
  });

  document.getElementById("bucketFilter").onchange = renderGrid;
  document.getElementById("modelFilter").onchange = renderGrid;

  ["lbLeftStock","lbLeftBlur","lbLeftFace","lbRightStock","lbRightBlur","lbRightFace"].forEach(id => {
    document.getElementById(id).onchange = updateLightbox;
  });

  document.getElementById("lbCompareBlur").onclick = () => {
    const st = DATA.blur_toggle_stocks.includes(currentStock) ? currentStock : "portra_400";
    document.getElementById("lbLeftStock").value = st;
    document.getElementById("lbLeftBlur").value = "crisp";
    document.getElementById("lbLeftFace").value = currentFace;
    document.getElementById("lbRightStock").value = st;
    document.getElementById("lbRightBlur").value = "dreamy";
    document.getElementById("lbRightFace").value = currentFace;
    updateLightbox();
  };
  document.getElementById("lbCompareFace").onclick = () => {
    const st = DATA.face_toggle_stocks.includes(currentStock) ? currentStock : "portra_400";
    document.getElementById("lbLeftStock").value = st;
    document.getElementById("lbLeftBlur").value = "subtle";
    document.getElementById("lbLeftFace").value = "off";
    document.getElementById("lbRightStock").value = st;
    document.getElementById("lbRightBlur").value = "subtle";
    document.getElementById("lbRightFace").value = "on";
    updateLightbox();
  };

  document.getElementById("lbPrev").onclick = () => stepLightbox(-1);
  document.getElementById("lbNext").onclick = () => stepLightbox(1);
  document.getElementById("lbClose").onclick = closeLightbox;

  setupSlider();
  updateControls();
  renderGrid();
}

function updateControls() {
  document.querySelectorAll("#globalPresets .pill").forEach(b => {
    b.classList.toggle("active", b.dataset.id === currentStock);
  });
  document.querySelectorAll("#blurGroup .seg-btn").forEach(b => {
    b.classList.toggle("active", b.dataset.blur === currentBlur);
    b.classList.toggle("blue", b.dataset.blur === currentBlur);
  });
  document.querySelectorAll("#faceGroup .seg-btn").forEach(b => {
    b.classList.toggle("active", b.dataset.face === currentFace);
    b.classList.toggle("green", b.dataset.face === currentFace);
  });

  const m = ALL_MODES.find(x => x.id === currentStock);
  const strip = document.getElementById("recipeStrip");
  if (!m) { strip.innerHTML = ""; return; }

  const hasBlur = DATA.blur_toggle_stocks.includes(m.id);
  let chips = "";
  if (m.film_profile) {
    const warmStr = m.y_filter_shift < 0 ? `Warm (${m.y_filter_shift}Y)` : (m.y_filter_shift > 0 ? `Cool (+${m.y_filter_shift}Y)` : "Neutral");
    const blurLabel = hasBlur ? currentBlur.toUpperCase() : "SUBTLE (stock default)";
    chips = `
      <div class="kv-chips">
        <span class="chip">Stock: <b>${m.film_profile}</b></span>
        <span class="chip">Paper: <b>${m.scan_film ? "Direct Slide" : m.print_profile}</b></span>
        <span class="chip">Push/Exp: <b>+${m.exposure_ev_bias} EV</b></span>
        <span class="chip">Shadows: <b>${Math.round(m.shadow_lift*100)}%</b></span>
        <span class="chip">Tint: <b>${warmStr}</b></span>
        <span class="chip">Format: <b>${m.film_format_mm}mm</b></span>
        <span class="chip">Glow/Blur: <b>${blurLabel}</b></span>
      </div>
    `;
  }
  strip.innerHTML = `<div><strong>${m.name}</strong> <span style="opacity:0.75">(${m.category})</span> — ${m.tagline}</div>${chips}`;
}

function renderGrid() {
  const b = document.getElementById("bucketFilter").value;
  const mod = document.getElementById("modelFilter").value;
  filteredItems = DATA.items.filter(it => {
    const okBucket = b === "all" || (b === "faces_only" ? it.faces.length > 0 : it.bucket === b);
    const okModel = mod === "all" || it.model === mod;
    return okBucket && okModel;
  });

  const nFaces = DATA.items.filter(i => i.faces.length > 0).length;
  document.getElementById("summaryText").textContent =
    `${filteredItems.length}/${DATA.items.length} RAWs • ${DATA.presets.length} Film Recipes • ${nFaces} with Face Metering`;

  const grid = document.getElementById("grid");
  grid.innerHTML = "";
  filteredItems.forEach((it, idx) => {
    const res = resolveImage(it, currentStock, currentBlur, currentFace);
    const st = currentFace === "on" ? it.stats_face : it.stats_scene;
    const ev100 = it.exif && it.exif.ev100 != null ? `EV100 ${it.exif.ev100}` : "";
    const faceBadge = it.face_differs
      ? (currentFace === "on"
          ? `<div class="badge bl">Face ON (${it.stats_face.face_delta_ev >= 0 ? '+' : ''}${it.stats_face.face_delta_ev} EV, Sh +${it.stats_face.face_shadow_extra})</div>`
          : `<div class="badge bl" style="color:#bbb;border-color:rgba(255,255,255,0.2)">Face OFF (Scene)</div>`)
      : (it.faces.length > 0 ? `<div class="badge bl" style="color:#9adbb7">Face balanced</div>` : "");
    const blurBadge = res.hasBlurVariants
      ? `<div class="badge br">Glow: ${res.actualBlur}</div>`
      : "";

    const card = document.createElement("div");
    card.className = "card";
    card.innerHTML = `
      <div class="img-wrap">
        <img src="${res.src}" loading="lazy" alt="${it.slug}" />
        <div class="badge tl">#${String(it.idx).padStart(2,'0')} • ${bucketLabels[it.bucket] || it.bucket}</div>
        <div class="badge tr">${it.model} (${it.raw_ext})</div>
        ${faceBadge}
        ${blurBadge}
      </div>
      <div class="card-body">
        <div class="meta-line">
          <span>${ev100 ? ev100 + " • " : ""}AutoEV ${st.ev >= 0 ? '+' : ''}${st.ev} • ${st.scene_key}${it.lens_corrected ? " • Lens ✓" : ""}</span>
          <span>${it.taken_at ? it.taken_at.slice(0,10) : ''}</span>
        </div>
        <div class="caption">${it.caption_en}</div>
      </div>
    `;
    card.querySelector(".img-wrap").onclick = () => openLightbox(idx);
    grid.appendChild(card);
  });
}

function openLightbox(idx) {
  lbIndex = idx;
  document.getElementById("lbLeftStock").value = currentStock === "baseline" ? "portra_400" : "baseline";
  document.getElementById("lbLeftBlur").value = "subtle";
  document.getElementById("lbLeftFace").value = currentFace;

  document.getElementById("lbRightStock").value = currentStock;
  document.getElementById("lbRightBlur").value = currentBlur;
  document.getElementById("lbRightFace").value = currentFace;

  splitPct = 50;
  document.getElementById("lightbox").classList.add("open");
  updateLightbox();
}

function closeLightbox() { document.getElementById("lightbox").classList.remove("open"); }
function stepLightbox(d) { lbIndex = (lbIndex + d + filteredItems.length) % filteredItems.length; updateLightbox(); }

function updateLightbox() {
  const it = filteredItems[lbIndex];
  if (!it) return;
  const ls = document.getElementById("lbLeftStock").value;
  const lb = document.getElementById("lbLeftBlur").value;
  const lf = document.getElementById("lbLeftFace").value;
  const rs = document.getElementById("lbRightStock").value;
  const rb = document.getElementById("lbRightBlur").value;
  const rf = document.getElementById("lbRightFace").value;

  const L = resolveImage(it, ls, lb, lf);
  const R = resolveImage(it, rs, rb, rf);

  document.getElementById("imgLeft").src = L.src;
  document.getElementById("imgRight").src = R.src;

  const lname = ALL_MODES.find(m => m.id === ls)?.short || ls;
  const rname = ALL_MODES.find(m => m.id === rs)?.short || rs;
  document.getElementById("tagLeft").textContent = `${lname} · ${L.actualBlur} · Face ${lf.toUpperCase()}`;
  document.getElementById("tagRight").textContent = `${rname} · ${R.actualBlur} · Face ${rf.toUpperCase()}`;
  document.getElementById("lbTitle").textContent =
    `#${String(it.idx).padStart(2,'0')} • ${it.model} (${it.raw_ext}) — ${bucketLabels[it.bucket] || it.bucket}`;
  const ev100 = it.exif && it.exif.ev100 != null ? `EV100 ${it.exif.ev100}` : "EV100 n/a";
  document.getElementById("lbMeta").textContent =
    `${it.caption_en}  |  ${ev100}  |  Faces: ${it.faces.length}  |  ${it.lens}`;
  applySplit();
}

function applySplit() {
  document.getElementById("overlayLeft").style.clipPath = `inset(0 ${100 - splitPct}% 0 0)`;
  document.getElementById("splitLine").style.left = `${splitPct}%`;
  document.getElementById("splitHandle").style.left = `${splitPct}%`;
}

function setupSlider() {
  const box = document.getElementById("compareBox");
  let dragging = false;
  const setFromX = (cx) => {
    const r = box.getBoundingClientRect();
    splitPct = Math.max(0, Math.min(100, ((cx - r.left) / r.width) * 100));
    applySplit();
  };
  box.addEventListener("pointerdown", e => { dragging = true; box.setPointerCapture(e.pointerId); setFromX(e.clientX); });
  box.addEventListener("pointermove", e => { if (dragging) setFromX(e.clientX); });
  box.addEventListener("pointerup", () => { dragging = false; });

  window.addEventListener("keydown", e => {
    if (!document.getElementById("lightbox").classList.contains("open")) return;
    if (e.key === "Escape") closeLightbox();
    if (e.key === "ArrowLeft") stepLightbox(-1);
    if (e.key === "ArrowRight") stepLightbox(1);
  });
}

init();
</script>
</body>
</html>
"""


def write_gallery_html(out_dir: Path, meta: dict) -> Path:
    html = _HTML_TEMPLATE.replace("__DATA_JSON__", json.dumps(meta, ensure_ascii=False))
    html_path = out_dir / "index.html"
    html_path.write_text(html, encoding="utf-8")
    return html_path
