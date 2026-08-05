#!/usr/bin/env python3
"""Re-register an emotion sprite against neutral.png.

WIDGET_HANDOFF.md §4.2: flustered.png is drawn ~19% smaller and ~41px left of
every other state. In the web app's dark panel that reads as "she recoiled"; on
a transparent desktop overlay with a shadow ellipse pinned to the box bottom she
visibly teleports off her own shadow.

Alignment is on the FEET, not the alpha bbox centre — happy and surprised have
their arms out, so bbox centre-x is not body centre-x. The bottom 4% of the
alpha bbox is her boots in every state.

  python3 tools_register_sprites.py            # report only
  python3 tools_register_sprites.py flustered  # rewrite flustered.png

Writes a .orig.png backup the first time it touches a file.
"""

from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image

SPRITES = Path(__file__).resolve().parent / "body_sprites"
STATES = ["neutral", "happy", "sad", "surprised", "angry", "thinking", "excited", "flustered"]
FOOT_BAND = 0.04  # bottom 4% of the figure — the boots


def measure(im: Image.Image) -> tuple[int, int, int, int, float]:
    """(x0, y0, x1, y1, feet_centre_x) of the alpha bbox, in source pixels."""
    a = im.getchannel("A")
    x0, y0, x1, y1 = a.getbbox()
    band_top = max(y0, int(y1 - (y1 - y0) * FOOT_BAND))
    feet = a.crop((x0, band_top, x1, y1)).getbbox()
    if feet is None:  # fully transparent band — fall back to the whole bbox
        return x0, y0, x1, y1, (x0 + x1) / 2
    return x0, y0, x1, y1, x0 + (feet[0] + feet[2]) / 2


def register(name: str, ref: tuple[int, int, int, int, float], size: tuple[int, int]) -> None:
    """Scale + translate body_sprites/<name>.png so its feet land on neutral's."""
    path = SPRITES / f"{name}.png"
    backup = SPRITES / f"{name}.orig.png"
    src = Image.open(backup if backup.is_file() else path).convert("RGBA")
    if not backup.is_file():
        src.save(backup)

    x0, y0, x1, y1, cx = measure(src)
    scale = (ref[3] - ref[1]) / (y1 - y0)

    # Resample the whole canvas, then translate. LANCZOS, not NEAREST: the asset
    # is only ever minified for display (1024px source into a 212px box), so
    # resample softness never reaches the screen, and NEAREST at 1.24x would
    # double pixel rows unevenly and visibly warp the linework.
    sw, sh = (round(size[0] * scale), round(size[1] * scale))
    grown = src.resize((sw, sh), Image.LANCZOS)

    dx = round(ref[4] - cx * scale)
    dy = round(ref[3] - y1 * scale)

    out = Image.new("RGBA", size, (0, 0, 0, 0))
    out.paste(grown, (dx, dy), grown)
    out.save(path)

    got = measure(out)
    print(f"  {name}: scale x{scale:.3f}  offset ({dx:+d},{dy:+d})")
    print(f"    feet-x {got[4]:.0f} (want {ref[4]:.0f})   bottom {got[3]} (want {ref[3]})")


def report() -> None:
    ref = None
    print(f"{'state':12}{'x0':>7}{'x1':>7}{'top':>7}{'bottom':>8}{'w':>7}{'h':>7}{'feet-x':>9}")
    for n in STATES:
        im = Image.open(SPRITES / f"{n}.png").convert("RGBA")
        x0, y0, x1, y1, cx = measure(im)
        if n == "neutral":
            ref = (x0, y0, x1, y1, cx)
        flag = ""
        if ref and n != "neutral":
            dh = (y1 - y0) / (ref[3] - ref[1])
            if abs(dh - 1) > 0.05 or abs(cx - ref[4]) > 40 or abs(y1 - ref[3]) > 40:
                flag = "  ← MIS-REGISTERED"
        print(f"{n:12}{x0:7d}{x1:7d}{y0:7d}{y1:8d}{x1-x0:7d}{y1-y0:7d}{cx:9.0f}{flag}")


def main(argv: list[str]) -> int:
    report()
    if len(argv) < 2:
        print("\n(report only — pass a state name to rewrite it)")
        return 0

    neutral = Image.open(SPRITES / "neutral.png").convert("RGBA")
    ref = measure(neutral)
    print("\nre-registering against neutral:")
    for name in argv[1:]:
        if name not in STATES or name == "neutral":
            print(f"  ! unknown state {name!r}", file=sys.stderr)
            return 1
        register(name, ref, neutral.size)
    print()
    report()
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
