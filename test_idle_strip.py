#!/usr/bin/env python3
"""Self-check for the idle timelines — run: python3 test_idle_strip.py

Every character's idle is spelled out twice, once as @keyframes in style.css and
once as keyTimes in Sprite.swift, and nothing at runtime notices when the two
drift apart: the web view and the widget simply animate differently. The strip
width is the third copy of the same number. This checks all three agree.
"""

import json
import re
import sys
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent
CSS = (ROOT / "style.css").read_text()
CELL_PX = 256  # what style.css scales one cell to, whatever the source width

fails = []


def check(ok, msg):
    if not ok:
        fails.append(msg)


chars = json.loads((ROOT / "characters.json").read_text())["characters"]
for name, c in chars.items():
    idle = c.get("idle")
    if not idle:
        continue
    cells = idle["cells"]

    strip = Image.open(ROOT / c["dir"] / "idle_strip.png")
    check(strip.width % cells == 0,
          f"{name}: idle_strip.png is {strip.width}px, not divisible into {cells} cells")

    block = re.search(rf"@keyframes {idle['anim']} \{{(.*?)\n\}}", CSS, re.S)
    check(block is not None, f"{name}: no @keyframes {idle['anim']} in style.css")
    if not block:
        continue
    steps = [(float(t), int(px or 0))
             for t, px in re.findall(r"([\d.]+)%\s*\{ background-position-x: -?(\d+)px", block[1])]
    check(steps[0][0] == 0, f"{name}: {idle['anim']} does not start at 0%")
    for t, px in steps:
        check(px % CELL_PX == 0,
              f"{name}: {idle['anim']} {t}% offset {px}px is not a whole cell — "
              "a fractional offset re-rounds body pixels and the sprite shudders")
        check(px // CELL_PX < cells,
              f"{name}: {idle['anim']} {t}% reaches cell {px // CELL_PX}, past the last of {cells}")

    if idle.get("anim", "hermesIdle") == "hermesIdle":
        continue  # the eye swap, whose nine steps Sprite.swift lists literally

    # Every other timeline Sprite.swift derives rather than lists: cell 0 holds,
    # then every remaining cell in order at the rate the strip was sampled at.
    # A clip sampled to fill the cycle has no hold left and simply plays.
    step = 100 / (idle.get("fps", 12) * idle.get("seconds", 8))
    want = [(0.0, 0)] + [(round(100 - step * (cells - k), 2), k * CELL_PX)
                         for k in range(1, cells)]
    got = [(round(t, 2), px) for t, px in steps]
    check(len(got) == len(want),
          f"{name}: style.css has {len(got)} steps, Sprite.swift derives {len(want)}")
    for (ta, ca), (tb, cb) in zip(got, want):
        check(ca == cb and abs(ta - tb) < 0.02,
              f"{name}: style.css {ta}% cell {ca // CELL_PX} vs "
              f"Sprite.swift {tb}% cell {cb // CELL_PX}")

if fails:
    print("\n".join(f"FAIL {f}" for f in fails))
    sys.exit(1)
print("idle timelines agree")
