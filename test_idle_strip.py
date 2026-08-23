#!/usr/bin/env python3
"""Self-check for the idle timelines — run: python3 test_idle_strip.py

Every character's idle is spelled out twice, once as @keyframes in style.css and
once as keyTimes in Sprite.swift, and nothing at runtime notices when the two
drift apart: the web view and the widget simply animate differently. The strip
width is the third copy of the same number. This checks all three agree.
"""

# macOS ships Python 3.9, and it is the interpreter the bundled serve.py
# runs this with. `X | None` in an annotation is evaluated at def time there
# and raises TypeError; this defers every annotation to a string instead.
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

from PIL import Image

from tools_build_video_idle import timeline

ROOT = Path(__file__).resolve().parent
CSS = (ROOT / "style.css").read_text()
CELL_PX = 256  # what style.css scales one cell to, whatever the source width
ROW_PX = 384   # and one row, for a strip wide enough to have wrapped into rows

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
    cols = idle.get("cols", cells)
    rows = -(-cells // cols)

    strip = Image.open(ROOT / c["dir"] / "idle_strip.png")
    check(strip.width % cols == 0 and strip.height % rows == 0,
          f"{name}: idle_strip.png is {strip.size}, not divisible into {cols}x{rows} cells")
    check(max(strip.size) <= 16384,
          f"{name}: idle_strip.png is {strip.size}, past the 16384px a texture may be — "
          "give the manifest a `cols` and rebuild the strip as a grid")

    block = re.search(rf"@keyframes {idle['anim']} \{{(.*?)\n\}}", CSS, re.S)
    check(block is not None, f"{name}: no @keyframes {idle['anim']} in style.css")
    if not block:
        continue
    # `background-position-x` for the one-row strips, both axes for a grid.
    steps = [(float(t), int(x or 0), int(y or 0))
             for t, x, y in re.findall(
                 r"([\d.]+)%\s*\{ background-position(?:-x)?: -?(\d+)px(?: -?(\d+)px)?",
                 block[1])]
    check(steps[0][0] == 0, f"{name}: {idle['anim']} does not start at 0%")
    for t, x, y in steps:
        check(x % CELL_PX == 0 and y % ROW_PX == 0,
              f"{name}: {idle['anim']} {t}% offset {x},{y}px is not a whole cell — "
              "a fractional offset re-rounds body pixels and the sprite shudders")
        check(x // CELL_PX < cols and y // ROW_PX < rows,
              f"{name}: {idle['anim']} {t}% reaches cell {x // CELL_PX},{y // ROW_PX}, "
              f"outside the {cols}x{rows} strip")
    steps = [(t, y // ROW_PX * cols + x // CELL_PX) for t, x, y in steps]

    if idle.get("anim", "hermesIdle") == "hermesIdle":
        continue  # the eye swap, whose nine steps Sprite.swift lists literally

    if "play" in idle:
        # The ping-pong, expanded from the manifest by the same function that
        # printed the block — so this checks style.css was regenerated after the
        # numbers moved, and Sprite.swift's `pingPong` against both by eye.
        want = timeline(idle)
        check(len(steps) == len(want),
              f"{name}: style.css has {len(steps)} steps, the manifest expands to {len(want)}")
        for (ta, ca), (tb, cb) in zip(steps, want):
            check(ca == cb and abs(ta - tb) < 0.02,
                  f"{name}: style.css {ta}% cell {ca} vs manifest {tb}% cell {cb}")
        continue

    # Every other timeline Sprite.swift derives rather than lists: cell 0 holds,
    # then every remaining cell in order at the rate the strip was sampled at.
    # A clip sampled to fill the cycle has no hold left and simply plays.
    step = 100 / (idle.get("fps", 12) * idle.get("seconds", 8))
    want = [(0.0, 0)] + [(round(100 - step * (cells - k), 2), k) for k in range(1, cells)]
    got = [(round(t, 2), c) for t, c in steps]
    check(len(got) == len(want),
          f"{name}: style.css has {len(got)} steps, Sprite.swift derives {len(want)}")
    for (ta, ca), (tb, cb) in zip(got, want):
        check(ca == cb and abs(ta - tb) < 0.02,
              f"{name}: style.css {ta}% cell {ca} vs Sprite.swift {tb}% cell {cb}")

if fails:
    print("\n".join(f"FAIL {f}" for f in fails))
    sys.exit(1)
print("idle timelines agree")
