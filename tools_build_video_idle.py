#!/usr/bin/env python3
"""Build an idle strip from a green-screen animation clip.

    python3 tools_build_video_idle.py ~/Desktop/hermes_animation_frames body_sprites

The counterpart to `tools_build_idle.py`, which composites one body and swaps the
eye rectangle. This plays whole frames, so the *body* animates — but they come
off a video model rather than a contact sheet, which changes three things:

The backdrop is a green gradient, not a flat studio colour, so the corner flood
fill in `tools_build_char.cutout` cannot key it: the shade drifts further across
the frame than the fill's threshold allows, and what it does key comes back full
of speckle. A chroma key does it in one pass instead. Green is the safe hue for
*this* character and not in general — the test is that green is the brightest
channel, and vera's green-tinted sclera would key away (CHARACTERS.md).

Every frame shares one camera, so they get one shared transform, measured off the
clip's median pose and applied to all of them. Registering each frame separately
— which is right for a contact sheet, where every cell is drawn at its own scale
— would pin her head and feet in place and cancel the animation.

What each frame does get of its own is a translation that puts her feet back on
the spot the median frame stands on. The model shifts the whole figure sideways
when she shifts her weight, and a figure that translates while its feet are on
the ground is moonwalking; the pose is the animation, the travel is not (`drift`).

A generated clip does not loop: played end to end it snaps back on the wrap. So
the usable idle is a sub-range whose ends meet, which this searches for. Frames
are then dropped to fit `--cells`, because the strip becomes one texture and a
wide enough one stops uploading.

It writes the strip, then prints the `idle` block for characters.json and the
`@keyframes` for style.css — the same timeline spelled three ways, which
`test_idle_strip.py` exists to catch drifting apart.

    --plant <dir>       re-plant the feet of a strip already built, in place
    --range i,j[,step]  use these frames instead of searching for the loop
    --cells n           most cells the strip may hold (default 40)
    --cols n            lay the strip out as a grid this many cells wide
    --alpha             the frames are cut out already; do not chroma key them
    --seconds n         how long one cycle runs (default 8)
    --fps n             rate the cells play at (default: fill the whole cycle)

`--cols` exists because a strip is one texture and a wide enough one stops
uploading — the GPU's limit is 16384px, which 296px cells reach at 55 of them.
Past that the cells wrap into rows, and both renderers address them by row and
column instead of by column alone.

    python3 tools_build_video_idle.py --css vera

prints the `@keyframes` for a character already in characters.json, so a
timeline can be retuned there — the numbers are the manifest's, not this
script's — without rebuilding the strip.

`--seconds` longer than the movement takes is what makes an idle *occasional*:
cell 0 holds for the remainder, so `--seconds 180 --fps 6` is a gesture every
three minutes rather than one that never stops. Give `--fps` the rate the cells
were sampled at and the movement plays at the speed it was rendered.
"""

# macOS ships Python 3.9, and it is the interpreter the bundled serve.py
# runs this with. `X | None` in an annotation is evaluated at def time there
# and raises TypeError; this defers every annotation to a string instead.
from __future__ import annotations

import json
import statistics
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageStat

from tools_build_char import CELL, FRAME, head_metrics, reference, save

ROOT = Path(__file__).resolve().parent
SPILL = 6          # g-max(r,b) below this is the character, and fully opaque
BACKDROP = 20      # and above this is backdrop; between, the anti-aliased edge
SOLID = 128        # alpha a pixel needs before it counts towards head and feet
PROBE = (180, 320) # frames are compared for the loop search at this size


def key(src: Image.Image) -> Image.Image:
    """Green screen -> alpha, plus the spill it left on her edges.

    Green being the *brightest* channel is what separates backdrop from
    character here, not distance from a sampled colour: the backdrop is a
    gradient, and a distance test wide enough to cover it reaches her gold trim.
    Her whole palette — white coat, blue hair, skin, gold — is green-neutral or
    green-last, so the margin is the full width of the histogram's empty middle.

    The same test then fixes the fringe. Every edge pixel is part backdrop, so it
    carries a green cast that reads as a halo on any background; clamping green
    to the brighter of the other two channels takes the cast out and leaves the
    pixel's own colour. It would flatten a genuinely green pixel, which is why
    this is not in `cutout`.
    """
    r, g, b = src.convert("RGB").split()
    excess = ImageChops.subtract(g, ImageChops.lighter(r, b))
    alpha = excess.point(lambda v: 255 if v <= SPILL else 0 if v >= BACKDROP else
                         round(255 * (BACKDROP - v) / (BACKDROP - SPILL)))
    return Image.merge("RGBA", (r, ImageChops.darker(g, ImageChops.lighter(r, b)), b, alpha))


def loop(paths: list[Path], probes: list[Image.Image]) -> tuple[int, int]:
    """The sub-range whose last frame most nearly meets its first.

    A video model is not asked to loop and does not; the whole clip played round
    reads as a stumble once a cycle. Scored on mean absolute difference at
    thumbnail size, which is enough to tell "her arms are somewhere else" from
    "her hair moved a little" and cheap enough to run over every pair.

    The range has to be most of the clip or the search trims away the movement
    and returns a few near-identical frames, which loop perfectly and do nothing.
    """
    least = len(probes) * 2 // 3
    best = min(((ImageStat.Stat(ImageChops.difference(probes[i], probes[j])).mean[0], i, j)
                for i in range(len(probes) - least)
                for j in range(i + least, len(probes))), default=None)
    if best is None:
        raise SystemExit(f"{len(paths)} frames is too short a clip to find a loop in")
    seam, i, j = best
    near = statistics.median(
        ImageStat.Stat(ImageChops.difference(probes[k], probes[k + 1])).mean[0]
        for k in range(len(probes) - 1))
    print(f"  loop --range {i},{j} = {paths[i].stem}..{paths[j].stem} ({j - i + 1} frames), "
          f"seam {seam:.1f} against {near:.1f} between neighbours")
    if seam > near * 4:
        print("  ! the ends do not really meet — the idle will visibly snap on the wrap")
    return i, j


BOOT = 0.10        # of her height: the band of her that the floor holds still


def boots(a: Image.Image, h: int) -> Image.Image:
    """The bottom `h` rows of the figure — her boots and the floor under them."""
    y1 = a.getbbox()[3]
    return a.crop((0, y1 - h, a.width, y1))


def slip(band: Image.Image, ref: Image.Image) -> int:
    """How far sideways `band` sits from `ref` — the offset that best covers it.

    A best-fit translation of the whole band, not the position of any point in
    it, because there is no point to anchor to: she is redrawn whole in every
    frame, so a toe lifts, a heel rolls, and the patch actually touching the
    floor is two blobs in one frame and one in the next. Its centroid swings
    ±13px on this clip, which slid 3 — correcting by that would be the worse
    moonwalk. A shape that changes still overlaps itself best at the offset it
    travelled by, which is the one number wanted here.
    """
    span = max(2, round(band.width * 0.05))
    # Negated: the shift that *moves* it onto the reference is the opposite of
    # where it sits, and every caller wants where it sits.
    return -min(range(-span, span + 1),
                key=lambda s: sum(i * v for i, v in enumerate(ImageChops.difference(
                    ImageChops.offset(band, s, 0), ref).histogram())))


def drift(alphas: list[Image.Image]) -> list[tuple[int, int]]:
    """Each frame's travel against the clip's median, in the clip's own pixels.

    A video model is not asked to keep her feet still and does not: shifting her
    weight translates the whole figure a few pixels, so her boots glide along the
    floor a cycle at a time — the moonwalk. One transform for the whole clip
    cannot take it out, because it is not the camera that moved.

    Subtracting this per frame is a *translation only*, which is why it does not
    contradict the shared transform above: what registering each frame
    separately would have cancelled is the per-frame scale and the head anchor,
    not this. The pose still animates; it animates over feet that stay put.

    Vertical is the floor line itself — the last row of alpha — which is the one
    measurement a changing contact patch cannot move. The band is cut from each
    frame's own bottom, so the two axes do not fight over the same pixels.

    It is wrong for a clip where she is meant to travel: a step to the side would
    come out as the floor sliding under her. An idle stance does not travel, and
    anything far enough to be a step prints a warning rather than doing it in
    silence.
    """
    floors = [a.getbbox()[3] for a in alphas]
    h = round(statistics.median(f - a.getbbox()[1] for a, f in zip(alphas, floors)) * BOOT)
    ref = boots(alphas[0], h)
    slips = [slip(boots(a, h), ref) for a in alphas]
    # median_low, not median: an even-length clip has no middle frame, and half a
    # pixel of offset is a rounding decision made 40 times on the same body.
    mx, my = statistics.median_low(slips), statistics.median_low(floors)
    return [(x - mx, y - my) for x, y in zip(slips, floors)]


def replant(out: Path) -> None:
    """Take the slide out of a strip already built, for a clip that is gone.

    The frames do not survive a build — only the strip does — and this repo's
    first video idle was cut before any of this existed. The correction is a
    translation, so it comes out of the finished cells as well as it would have
    come out of the frames; the cells carry margin on both sides, so shifting
    one a few px moves nothing into its neighbour.
    """
    path = out / "idle_strip.png"
    strip = Image.open(path).convert("RGBA")
    across, down = strip.width // CELL[0], strip.height // CELL[1]
    cells = [strip.crop((c * CELL[0], r * CELL[1], (c + 1) * CELL[0], (r + 1) * CELL[1]))
             for r in range(down) for c in range(across)]
    slide = drift([c.getchannel("A").point(lambda v: 255 if v >= SOLID else 0) for c in cells])
    fixed = Image.new("RGBA", strip.size, (0, 0, 0, 0))
    for n, (cell, (ox, oy)) in enumerate(zip(cells, slide)):
        # Shifted inside its own cell and copied whole, with no alpha mask
        # anywhere: pasting an RGBA image through itself squares its alpha, and
        # a second pass over a built strip would eat the edge it already keyed.
        tile = Image.new("RGBA", CELL, (0, 0, 0, 0))
        tile.paste(cell, (-round(ox), -round(oy)))
        fixed.paste(tile, (n % across * CELL[0], n // across * CELL[1]))
    report(slide, 1.0)
    save(fixed, path)
    print(f"  {len(cells)} cells re-planted in {path}")


def report(slide: list[tuple[float, float]], scale: float) -> None:
    """What the plant moved, in strip pixels, and whether it should have."""
    worst = max(max(abs(ox), abs(oy)) for ox, oy in slide) * scale
    print(f"  feet drift ±{worst:.1f}px across the clip, taken out per frame")
    if worst > CELL[0] * 0.05:
        print("  ! that is a long way for a stance — if she steps in this clip, planting "
              "her boots drags the rest of her back instead")


def flag(args: list[str], name: str, default=None):
    return args[args.index(name) + 1] if name in args else default


def walk(start: int, end: int) -> list[int]:
    """Cells from `start` through `end`, in that order. A descending pair
    walks down. `range(57, 52)` does not."""
    step = 1 if end >= start else -1
    return list(range(start, end + step, step))


def timeline(idle: dict) -> list[tuple[float, int]]:
    """A ping-pong idle manifest expanded to its (percent, cell) steps.

    The other idles are one pass through the strip, which both renderers derive
    from `cells` and `fps` alone. This one is not: she plays a gesture out, holds
    at the far end of it, blinks a few times from a second short range — out and
    back, so the blink ends where it started — and then plays the whole gesture
    backwards to where she began. A clip that does not end where it started
    cannot loop any other way; every range here is walked in both directions,
    which is what makes the wrap a return rather than a snap.

    Five numbers describe that; expanded it is a couple of hundred steps, which
    is why this exists in one place and Sprite.swift's copy is derived the same
    way rather than listed. Whatever is left of `seconds` after the motion is her
    standing still at the opening pose — the same remainder that makes every
    other idle in this repo occasional rather than constant.
    """
    fps = idle.get("fps", 12)
    first, last = idle["play"]
    shut, open_ = idle["blink"]
    frame = 1 / fps
    # Written order, either direction. [57, 51] leaves 57, runs down to 51
    # and comes back; range(57, 52) is empty and used to drop that blink.
    gesture = walk(first, last)
    blink = walk(shut, open_)
    steps = [(c, frame) for c in gesture]
    for _ in range(idle.get("blinks", 1)):
        steps.append((gesture[-1], idle.get("hold", 3)))
        steps += [(c, frame) for c in blink]
        steps += [(c, frame) for c in reversed(blink[:-1])]
    steps += [(c, frame) for c in reversed(gesture)]
    motion = sum(d for _, d in steps)
    # A cycle shorter than the motion would run the keyframes past 100%, which
    # Core Animation rejects outright; the manifest is the thing to fix, but
    # playing at its own speed beats not playing.
    seconds = max(idle.get("seconds", 8), motion)
    out, t = [], 0.0
    for c, d in [(first, seconds - motion)] + steps:
        out.append((round(100 * t / seconds, 4), c))
        t += d
    return out


def keyframes(name: str, steps: list[tuple[float, int]], cols: int) -> None:
    """The steps as a style.css block. Offsets are exact cell multiples of the
    256x384 box for the reason the block above `hermesIdle` gives."""
    print(f"style.css:\n@keyframes {name} {{")
    for at, c in steps:
        x, y = c % cols * 256, c // cols * 384
        print(f"  {f'{at:g}%':<9} {{ background-position: "
              f"{-x if x else 0}px {-y if y else 0}px; }}")
    print("}")


def main() -> None:
    argv = sys.argv[1:]
    if name := flag(argv, "--plant"):
        replant(ROOT / name)
        return
    if name := flag(argv, "--css"):
        chars = json.loads((ROOT / "characters.json").read_text())["characters"]
        idle = chars.get(name, {}).get("idle")
        if not idle or "play" not in idle:
            raise SystemExit(f"{name} has no ping-pong idle in characters.json")
        keyframes(idle["anim"], timeline(idle), idle.get("cols", idle["cells"]))
        return

    rng = flag(argv, "--range")
    cap = int(flag(argv, "--cells", 40))
    cols = int(flag(argv, "--cols", 0))
    seconds = float(flag(argv, "--seconds", 8))
    rate = float(flag(argv, "--fps", 0))
    precut = "--alpha" in argv
    args = [a for a in argv if not a.startswith("--")
            and a not in {v for f in ("--range", "--cells", "--cols", "--seconds", "--fps")
                          if (v := flag(argv, f)) is not None}]
    if len(args) != 2 or cap < 2 or seconds <= 0 or rate < 0:
        raise SystemExit(__doc__)
    src, out = Path(args[0]).expanduser(), ROOT / args[1]
    ref = out / "neutral.png"
    if not ref.is_file():
        raise SystemExit(f"{ref} does not exist — the clip is registered against the neutral "
                         "already in the directory, so the body does not jump when a reaction "
                         "replaces it")

    paths = sorted(p for p in src.iterdir() if p.suffix.lower() in (".png", ".jpg", ".jpeg"))
    if not paths:
        raise SystemExit(f"no frames in {src}")
    print(f"  {len(paths)} frames in {src}")

    if rng:
        i, j, *rest = [int(v) for v in rng.split(",")]
        step = rest[0] if rest else 1
        pick = paths[i:j + 1:step]
    else:
        probes = [Image.open(p).convert("L").resize(PROBE) for p in paths]
        i, j = loop(paths, probes)
        # Whole frames, evenly: an uneven step would play the idle at a rate that
        # changes mid-cycle, which reads as the character hesitating.
        step = -(-(j - i + 1) // cap)
        pick = paths[i:j + 1:step]
    if len(pick) > cap:
        raise SystemExit(f"--range picks {len(pick)} frames, more than the {cap} cells the strip "
                         "may hold; widen the step")
    fps = rate or len(pick) / seconds
    if fps * seconds < len(pick):
        raise SystemExit(f"{len(pick)} cells at {fps:g}fps is {len(pick) / fps:.1f}s of movement, "
                         f"longer than the {seconds:g}s cycle it has to fit inside")
    print(f"  every {step} of them -> {len(pick)} cells at {fps:g}fps, "
          f"{len(pick) / fps:.1f}s of movement in a {seconds:g}s cycle")

    # Frames that arrive cut out already carry no backdrop to key, and keying
    # them anyway reads their transparent black as character and returns a
    # rectangle.
    frames = [Image.open(p).convert("RGBA") if precut else key(Image.open(p)) for p in pick]
    solid = [f.getchannel("A").point(lambda v: 255 if v >= SOLID else 0) for f in frames]
    for p, a in zip(pick, solid):
        # A clip that opens on its still — the image the model was given, on
        # whatever the still's own backdrop was — keys to a solid rectangle here.
        kept = sum(a.histogram()[255:]) / (a.width * a.height)
        if kept > 0.5:
            raise SystemExit(f"{p.name} keeps {kept:.0%} of the frame — green is not its backdrop. "
                             "Drop it with --range, or re-render the clip on green.")

    # One transform for the whole clip, off its median pose: the frames already
    # share a camera, and re-measuring each would cancel the movement.
    #
    # Sized on total height, not head width. A contact sheet needs head width,
    # because its rows are drawn at scales of their own and a raised arm grows
    # the silhouette — but a clip has one camera, and matching height is what
    # keeps the idle exactly the size of the reaction sprite that replaces it.
    # It would be wrong for a clip that puts anything above her head.
    metrics = [(*head_metrics(a), *a.getbbox()[1::2]) for a in solid]
    hcx = statistics.median(m[2] for m in metrics)
    feet = statistics.median(m[4] for m in metrics)
    height = statistics.median(m[4] - m[3] for m in metrics)

    # `fit_cell` on a registered frame, composed into one resize rather than two:
    # the clip is downscaled about three times and each LANCZOS pass softens it.
    ref_hw, _, ref_hcx, ref_feet, ref_h = reference(ref)
    fit = min(CELL[0] / FRAME[0], CELL[1] / FRAME[1])
    pad = (CELL[0] - round(FRAME[0] * fit)) // 2
    scale = ref_h * fit / height
    dx = round(pad + ref_hcx * fit - hcx * scale)
    dy = round(ref_feet * fit - feet * scale)
    print(f"  {height:g}px tall against the neutral's {ref_h} -> scale x{scale:.3f}, "
          f"offset ({dx:+d},{dy:+d}); head {statistics.median(m[0] for m in metrics) * scale:.0f}px "
          f"against its {ref_hw * fit:.0f}")

    # The shared transform places the clip; this places each frame within it, so
    # her boots stay on one spot of floor while the rest of her moves.
    slide = drift(solid)
    report(slide, scale)

    across = cols or len(frames)
    down = -(-len(frames) // across)
    strip = Image.new("RGBA", (CELL[0] * across, CELL[1] * down), (0, 0, 0, 0))
    for n, (f, (ox, oy)) in enumerate(zip(frames, slide)):
        c = f.resize((round(f.width * scale), round(f.height * scale)), Image.LANCZOS)
        strip.paste(c, (n % across * CELL[0] + dx - round(ox * scale),
                        n // across * CELL[1] + dy - round(oy * scale)), c)
    if max(strip.size) > 16384:
        print(f"  ! {strip.size} is past the 16384px a texture may be — pass --cols")
    save(strip, out / "idle_strip.png")
    print(f"  idle_strip.png {strip.size} — {len(frames)} cells, {across}x{down}")

    # style.css and Sprite.swift each spell this timeline out again; printing both
    # is what keeps the three copies test_idle_strip.py checks from drifting.
    # Cell 0 holds, then the rest run out to the wrap at one frame per 1/fps of
    # the cycle — the sequence Sprite.swift derives, written the way CSS wants it.
    anim = ("hermes" if out.name == "body_sprites" else out.name) + "FramesIdle"
    n = len(frames)
    grid = f'"cols": {across}, ' if cols else ""
    print(f"\ncharacters.json:\n"
          f'      "idle": {{ "cells": {n}, {grid}"anim": "{anim}", '
          f'"fps": {fps:g}, "seconds": {seconds:g} }}\n')
    # A ping-pong timeline is added to that block by hand and printed by --css;
    # this is the plain one-pass idle, whose steps both renderers derive.
    print(f"style.css:\n@keyframes {anim} {{")
    for k in range(n):
        at = 0 if k == 0 else round(100 - 100 * (n - k) / (fps * seconds), 4)
        x, y = k % across * 256, k // across * 384
        print(f"  {f'{at:g}%':<9} {{ background-position: "
              f"{-x if x else 0}px {-y if y else 0}px; }}")
    print("}")


if __name__ == "__main__":
    main()
