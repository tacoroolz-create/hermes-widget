#!/usr/bin/env python3
"""Rest poses share one anchor: neutral.png fitted into the sprite cell.

A fidget, the idle strip's rest cell, and the focus intro/outro endpoints
are all supposed to be that pose. This fails when a first or last frame's
lower-half center or feet drift by more than 2px, or its height by more
than 1.5%. The lounge loop is a different pose and is not compared.
The weight-shift itself must still move her: a later strip cell stays
more than 2px off the rest cell, and the stretch still grows.
"""
import json
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parent
VERA = ROOT / "characters" / "vera"
CELL = (296, 444)
ALPHA = 16
CENTER_PX = 2.0
FEET_PX = 2.0
HEIGHT = 0.015

fails = []


def fit_cell(im, size):
    scale = min(size[0] / im.width, size[1] / im.height)
    w, h = round(im.width * scale), round(im.height * scale)
    small = im.resize((w, h), Image.LANCZOS)
    cell = Image.new("RGBA", size, (0, 0, 0, 0))
    cell.paste(small, ((size[0] - w) // 2, size[1] - h), small)
    return cell


def metrics(im):
    alpha = np.asarray(im.convert("RGBA").split()[-1])
    ys, xs = np.where(alpha >= ALPHA)
    if len(xs) == 0:
        return None
    y0, y1 = int(ys.min()), int(ys.max())
    mid = (y0 + y1) / 2.0
    lower = ys >= mid
    weight = alpha[ys[lower], xs[lower]].astype(np.float64)
    center = float((xs[lower] * weight).sum() / weight.sum())
    return {"cx": center, "feet": y1, "head": y0, "height": y1 - y0 + 1}


def check(name, got, ref):
    if got is None:
        fails.append(f"{name}: no opaque pixels")
        return
    dcx = abs(got["cx"] - ref["cx"])
    dfeet = abs(got["feet"] - ref["feet"])
    dh = abs(got["height"] - ref["height"]) / ref["height"]
    if dcx > CENTER_PX or dfeet > FEET_PX or dh > HEIGHT:
        fails.append(
            f"{name}: center {dcx:.2f}px, feet {dfeet:.0f}px, "
            f"height {dh * 100:.2f}% (limits {CENTER_PX}px / {FEET_PX}px / {HEIGHT * 100}%)"
        )


def load(path):
    return metrics(Image.open(path))


neutral = fit_cell(Image.open(VERA / "neutral.png"), CELL)
ref = metrics(neutral)
assert ref is not None

strip = Image.open(VERA / "idle_strip.png")
cw, ch, cols = 296, 444, 10


def strip_cell(index):
    col, row = index % cols, index // cols
    return metrics(strip.crop((col * cw, row * ch, (col + 1) * cw, (row + 1) * ch)))


check("idle_strip cell 0", strip_cell(0), ref)
sway = strip_cell(25)
rest = strip_cell(0)
if sway and rest and abs(sway["cx"] - rest["cx"]) <= CENTER_PX:
    fails.append(
        f"idle_strip cell 25 is only {abs(sway['cx'] - rest['cx']):.2f}px "
        "from cell 0 — the weight shift was snapped away"
    )

manifest = json.loads((VERA / "idles" / "manifest.json").read_text())
for name in manifest["clips"]:
    frames = sorted((VERA / "idles" / name).glob("*.png"))
    if len(frames) < 2:
        fails.append(f"{name}: expected a first and last frame, found {len(frames)}")
        continue
    check(f"{name} first", load(frames[0]), ref)
    check(f"{name} last", load(frames[-1]), ref)

stretch = sorted((VERA / "idles" / "stretch").glob("*.png"))
if stretch:
    heights = [metrics(Image.open(p))["height"] for p in stretch]
    if max(heights) < heights[0] + 10:
        fails.append("stretch never grows — the arm raise was scaled away")

for label, folder, index in (
    ("focus intro first", "intro", 0),
    ("focus outro last", "outro", -1),
):
    frames = sorted((VERA / "focus" / folder).glob("*.png"))
    check(label, load(frames[index]), ref)

if fails:
    print("\n".join(fails))
    raise SystemExit(1)
print("anchor ok")
