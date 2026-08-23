#!/usr/bin/env python3
"""Build a character directory from one hero render.

The `vera` recipe in CHARACTERS.md generates nine frames through img2img and
needs ComfyUI. This is the short path: one image in, a usable character out. It
suits designs whose face does not have to move — `pip` is one unblinking lens —
and it is how you drop a new neutral pose onto an existing character.

    python3 tools_build_char.py ~/Downloads/image.jpg pip --glow
    python3 tools_build_char.py ~/Downloads/image-2.jpg vera --neutral-only
    python3 tools_build_char.py ~/Downloads/happy.jpg vera --state happy

`--state` registers one expression against the neutral already in the character
directory — same head size, same head centre, feet on the same floor line. The
neutral has to exist first; it is the reference every other frame is measured
against. `--anchor head` hangs the frame from the head instead, for a pose that
is off the ground. `--head <px>` overrides the measured head width when a pose
defeats the measurement (arms raised beside the face merge into one run).

`--portrait-top <y>` is the other half of that override, for the portrait sheet
only: the row of the registered 1024x1853 frame the head crop starts at. The
crop is otherwise anchored to the top of the silhouette, which is the top of the
head for hair and the tip of the cone for a wizard hat — mubaba needs
`--head 490 --portrait-top 655` or the portrait is a hat.

`--idle <shut> <gaze> <slug> --eye x0,y0,x1,y1` replaces the placeholder strip
with a real blink and glance:

    python3 tools_build_char.py shut.png gaze.png mubaba --idle --eye 400,890,660,995

Both donors are ordinary renders of the same character; only the pixels inside
`--eye` are taken from them, so the body stays bit-identical to `neutral.png`
and nothing but the eyes moves. Measure the box off the built neutral — it is in
frame pixels, like `--portrait-top`. The gaze donor becomes cell 3 and its
mirror cell 2, so a donor that looks left simply swaps the pair.

`--sheet <slug> --order <n,n,...>` builds the neutral and the whole strip from a
contact sheet of poses instead, one cell per figure:

    python3 tools_build_char.py sheet.jpg vera --sheet --order 4,2,3,1,8,7,5,6

Use it when the sheet varies the *body* — a weight shift, a step — which the
`--idle` eye swap cannot express. The cells play as drawn, so anything else the
generator changed between frames animates too; check the footwear. `--order` is
1-based in reading order and names the sequence, first cell being the pose at
rest. Cells are fitted on head width so a row drawn at a different scale does
not make the character appear to grow.

`--glow` measures a glowing lens and prints the `glow` block characters.json
wants. Only pass it for a design that has one.

`--enclosed` also clears backdrop-coloured pixels the flood fill cannot reach —
the gap between a hand on a hip and the waist. It is off by default because
connectivity is the only thing that can tell backdrop from character when the
two share a colour: pip's chest panel is pure white on a pure white backdrop,
and this flag would delete it. Pass it when the pose encloses backdrop and the
character wears nothing near the backdrop hue.

    python3 tools_build_char.py vera --enclosed

With only a slug it is the same fix applied to the frames already on disk, for
when the render they were built from is gone. See `declog`.

`--neutral-only` rewrites just `neutral.png` and `idle_strip.png` and leaves the
seven reaction frames and the portrait alone. Use it when the new art is a pose
change and the existing expressions are still wanted — but know that the pose
will then pop on every reaction, and that the rebuilt strip has no blink, since
a blink needs a shut-eye donor this script does not have.

Backdrop keying is a corner flood fill, so the backdrop colour is read from the
image rather than configured. Render on a hue the character does not wear:
magenta is usually safe. Black fails on dark hair and green fails on green eyes
— both are recorded in CHARACTERS.md as things that actually happened.

Every file it overwrites is backed up once as `<name>.orig.png`.
"""

# macOS ships Python 3.9, and it is the interpreter the bundled serve.py
# runs this with. `X | None` in an annotation is evaluated at def time there
# and raises TypeError; this defers every annotation to a string instead.
from __future__ import annotations

import os
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent
FRAME = (1024, 1853)
BBOX = (542, 1804)          # neutral's alpha top/bottom, shared by every character
STATES = ["neutral", "happy", "sad", "surprised", "angry", "thinking", "excited", "flustered"]
PORTRAIT_ORDER = STATES  # style.css:283-290 reads the sheet in exactly this order
CELL = (296, 444)           # one idle_strip cell, same 2:3 as #body-sprite
PORTRAIT_CELL = 256
KEY = (255, 0, 255)         # flood-fill marker; never written out
NEAR = 20                   # per-channel distance that still counts as backdrop
NEUTRAL = 240               # dimmest channel a trapped-backdrop pixel still has
CHROMA = 8                  # widest channel spread it still counts as grey within
CLOG = 0.05                 # share of the body above which declog refuses to run
FEATHER = 3                 # px of blur on the eye patch seam
DRIFT = 12                  # px of residual misalignment the eye swap searches


def cutout(src: Image.Image, enclosed: bool, pieces: bool = False) -> Image.Image:
    """Studio backdrop -> alpha, by flood fill from the corners.

    Filling only what is connected to an edge is what lets the backdrop colour
    also appear *inside* the character — pip's white chest panel survives a white
    backdrop this way. A plain threshold would punch it out.

    `pieces` keeps every separate mass rather than only the character, for a
    contact sheet — where each figure is a mass of its own and the usual
    single-figure cleanup would throw all but one away. `split_sheet` does the
    equivalent cleanup per figure afterwards.
    """
    im = src.convert("RGB")
    w, h = im.size
    corner = im.getpixel((0, 0))
    for xy in [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]:
        ImageDraw.floodfill(im, xy, KEY, thresh=40)
    alpha = Image.new("L", (w, h), 0)
    px, ap = im.load(), alpha.load()
    for y in range(h):
        for x in range(w):
            p = px[x, y]
            ap[x, y] = 0 if p == KEY or (
                enclosed and max(abs(a - b) for a, b in zip(p, corner)) <= NEAR) else 255

    alpha = alpha if pieces else largest_piece(alpha)
    kept = sum(alpha.histogram()[255:])
    if kept < w * h * 0.02:
        raise SystemExit(f"backdrop {corner} keyed away {100 - 100 * kept / (w * h):.0f}% of the "
                         "image — it is too close to the character's own colours. Re-render on "
                         "magenta.")
    out = src.convert("RGBA")
    out.putalpha(alpha)
    return out


def largest_piece(alpha: Image.Image) -> Image.Image:
    """Keep only the mass connected to the character, dropping stray decoration.

    Generators like to add sparkles and glints beside the figure. They are not
    backdrop, so keying leaves them — and one floating glint off her hip widens
    the alpha bbox, which then drags the whole body off centre during
    registration. Seeding from the topmost opaque row lands on hair or helmet,
    which is always part of the main silhouette.
    """
    box = alpha.getbbox()
    if box is None:
        return alpha
    top = box[1]
    seed = next(((x, top) for x in range(box[0], box[2]) if alpha.getpixel((x, top))), None)
    if seed is None:
        return alpha
    work = alpha.convert("RGB")
    ImageDraw.floodfill(work, seed, KEY, thresh=0)
    px = work.load()
    out = Image.new("L", alpha.size, 0)
    op = out.load()
    for y in range(alpha.height):
        for x in range(alpha.width):
            if px[x, y] == KEY:
                op[x, y] = 255
    return out


def declog(im: Image.Image) -> tuple[Image.Image, float]:
    """Clear trapped backdrop from a frame that has already been built.

    `--enclosed` is this fix with the render still in hand, where the backdrop
    colour can be read off a corner. Here there is no corner left, so the test is
    that trapped backdrop is *neutral* — near-white with the three channels
    together — and a character's own whites are not. vera's dress is cream
    247,238,221 and her sclera is green-tinted 239,247,235; both miss the gate by
    a wide margin, and it is the same warmth that separates them in `cutout`.

    Sifting the mask by size before applying it is what makes the colour test
    safe on its own. A speckle inside the dress is a pixel or two and must not
    become a pinhole; the gap between an arm and a waist is hundreds and must go.
    Eroding drops the first and survives the second, but it also trims the wedge
    where it tapers to a point — leaving a pale sliver in the seam, which is the
    artefact you were trying to remove. So the eroded mask is grown back inside
    the original until it stops changing, restoring every surviving gap whole.

    The last dilation is a pixel past the original, to eat the ring of blended
    pixels around a gap. They are too tinted to pass the test themselves and
    would otherwise outline the cleared gap in white.

    Returns the share of the body it cleared, for the caller to sanity-check: a
    character who genuinely wears neutral white trips it, and would come out full
    of holes.
    """
    px = im.load()
    mask = Image.new("L", im.size, 0)
    mp = mask.load()
    opaque = hit = 0
    for y in range(im.height):
        for x in range(im.width):
            p = px[x, y]
            if p[3] < 250:
                continue
            opaque += 1
            if min(p[:3]) >= NEUTRAL and max(p[:3]) - min(p[:3]) <= CHROMA:
                mp[x, y] = 255
                hit += 1

    seed = mask.filter(ImageFilter.MinFilter(3))
    while True:  # opening by reconstruction: dilate, clipped to where the mask was
        grown = ImageChops.multiply(seed.filter(ImageFilter.MaxFilter(3)), mask)
        if grown.tobytes() == seed.tobytes():
            break
        seed = grown
    out = im.copy()
    out.putalpha(ImageChops.subtract(im.getchannel("A"),
                                     seed.filter(ImageFilter.MaxFilter(3))))
    return out, hit / max(opaque, 1)


def head_metrics(alpha: Image.Image) -> tuple[int, int, int]:
    """(width, top, centre_x) of the head — the one thing a pose does not change.

    Width is the widest *contiguous* run in the top of the figure, not the span
    from leftmost to rightmost pixel: raised arms are two separate runs, and a
    span would measure fist-to-fist. It is measured because the renders are not
    all at one scale — vera's sad/surprised/thinking came back 24% larger than
    her neutral, and normalising on bbox height instead would have shrunk every
    arms-up pose (CHARACTERS.md).
    """
    x0, y0, x1, y1 = alpha.getbbox()
    px = alpha.load()
    best = (0, x0, y0)  # width, start x, row
    for y in range(y0, y0 + int((y1 - y0) * 0.18)):
        cur = start = 0
        for x in range(x0, x1 + 1):
            if x < x1 and px[x, y]:
                if not cur:
                    start = x
                cur += 1
            else:
                if cur > best[0]:
                    best = (cur, start, y)
                cur = 0
    return best[0], y0, best[1] + best[0] // 2


def register(im: Image.Image, ref: tuple | None = None, head: int = 0,
             anchor: str = "feet", fit: str = "height") -> Image.Image:
    """Scale + place the cutout in the 1024x1853 frame.

    Without `ref` this is the neutral: its own bbox height defines the baseline
    every other frame is then matched to. With one, the frame is aligned to the
    registered neutral's head centre, so her face does not slide sideways when
    her arms do.

    `fit="height"` matches total height, which is what the eye notices on a
    212px sprite that swaps for four tenths of a second. It is wrong the moment a
    pose puts anything above the head — raised arms grow the bbox and the body
    gets shrunk to compensate — so `fit="head"` scales on head width instead.

    `anchor="head"` hangs the frame from the head rather than standing it on the
    feet; an airborne pose foot-aligned to the floor reads as a crouch.
    """
    alpha = im.getchannel("A")
    x0, y0, x1, y1 = alpha.getbbox()
    hw, htop, hcx = head_metrics(alpha)
    hw = head or hw

    if ref is None:
        scale = (BBOX[1] - BBOX[0]) / (y1 - y0)
        dx = FRAME[0] / 2 - (x0 + x1) / 2 * scale
        dy = BBOX[1] - y1 * scale
    else:
        ref_hw, ref_htop, ref_hcx, ref_feet, ref_h = ref
        scale = ref_hw / hw if fit == "head" else ref_h / (y1 - y0)
        dx = ref_hcx - hcx * scale
        dy = (ref_htop - htop * scale) if anchor == "head" else (ref_feet - y1 * scale)
        # Never let a pose fall off the frame — that silently amputates a foot.
        dy = min(dy, FRAME[1] - 1 - y1 * scale)

    grown = im.resize((round(im.width * scale), round(im.height * scale)), Image.LANCZOS)
    out = Image.new("RGBA", FRAME, (0, 0, 0, 0))
    out.paste(grown, (round(dx), round(dy)), grown)
    if __name__ == "__main__":  # diagnostics for the operator, not for importers
        print(f"  head {hw}px, fit {fit} -> scale x{scale:.3f}, "
              f"offset ({round(dx):+d},{round(dy):+d})")
    return out


def reference(path: Path) -> tuple:
    """(head width, head top, head centre-x, foot line, height) of a registered neutral."""
    alpha = Image.open(path).getchannel("A")
    hw, htop, hcx = head_metrics(alpha)
    _, y0, _, y1 = alpha.getbbox()
    return hw, htop, hcx, y1, y1 - y0


def fit_cell(im: Image.Image, size: tuple[int, int]) -> Image.Image:
    """`background-size: contain; background-position: center bottom`, in PIL."""
    s = min(size[0] / im.width, size[1] / im.height)
    small = im.resize((round(im.width * s), round(im.height * s)), Image.LANCZOS)
    cell = Image.new("RGBA", size, (0, 0, 0, 0))
    cell.paste(small, ((size[0] - small.width) // 2, size[1] - small.height), small)
    return cell


def face_window(eye: tuple) -> tuple:
    """The box the eye swap aligns on: the eye box plus the face around it.

    Weighted downwards because that is where the stable structure is — nose,
    cheeks, the top of the beard. Above the eyes is brow and hat, and the hat is
    redrawn on every frame of a generated sheet.
    """
    w, h = eye[2] - eye[0], eye[3] - eye[1]
    return (eye[0] - round(w * .15), eye[1] - round(h * .4),
            eye[2] + round(w * .15), eye[3] + round(h * .9))


def align(base: Image.Image, donor: Image.Image, eye: tuple) -> tuple[int, int]:
    """The (dx, dy) that lands the donor's face on the base's, ignoring the eyes.

    Scoring the eye box would align the one thing that is meant to differ — a
    shut eye would be dragged until it best resembled an open one. `register`
    has already matched head width and foot line, so the residual is a few px,
    but a few px of tear in a swapped patch is exactly what the eye catches.
    """
    face = face_window(eye)
    b = base.convert("RGB").crop(face)
    d = donor.convert("RGB")
    mask = Image.new("L", (face[2] - face[0], face[3] - face[1]), 255)
    ImageDraw.Draw(mask).rectangle([v - face[i % 2] for i, v in enumerate(eye)], fill=0)

    def score(dx: int, dy: int) -> int:
        shifted = d.crop((face[0] + dx, face[1] + dy, face[2] + dx, face[3] + dy))
        lit = ImageChops.multiply(ImageChops.difference(b, shifted).convert("L"), mask)
        return sum(i * i * n for i, n in enumerate(lit.histogram()))

    _, dx, dy = min((score(dx, dy), dx, dy)
                    for dy in range(-DRIFT, DRIFT + 1) for dx in range(-DRIFT, DRIFT + 1))
    return dx, dy


def eye_mask(size: tuple, eye: tuple) -> Image.Image:
    """The feathered stencil the swapped eyes are pasted through."""
    m = Image.new("L", size, 0)
    ImageDraw.Draw(m).rectangle((eye[0] + FEATHER, eye[1] + FEATHER,
                                 eye[2] - FEATHER, eye[3] - FEATHER), fill=255)
    return m.filter(ImageFilter.GaussianBlur(FEATHER))


def symmetry_axis(base: Image.Image, eye: tuple) -> int:
    """The x the face mirrors about, measured rather than assumed to be centre.

    A generated character is never quite symmetric and the registered frame is
    centred on the whole silhouette, not on the nose. Mirroring about the wrong
    column tears the patch at its seam.
    """
    rgb = base.convert("RGB")
    flip = rgb.transpose(Image.FLIP_LEFT_RIGHT)
    mid = (eye[0] + eye[2]) // 2

    def score(ax: int) -> int:
        g = ImageChops.difference(rgb.crop(eye),
                                  ImageChops.offset(flip, 2 * ax - rgb.width, 0).crop(eye))
        return sum(i * i * n for i, n in enumerate(g.convert("L").histogram()))

    return min((score(ax), ax) for ax in range(mid - 35, mid + 36))[1]


def build_idle(out: Path, shut: Image.Image, gaze: Image.Image, eye: tuple) -> None:
    """idle_strip.png: open | shut | gaze-left | gaze-right, one shared body.

    A generated sheet redraws the whole character on every cell — mubaba's robe
    stars, trim and hat brim all move — so playing the cells as frames strobes.
    Only the eye rectangle is taken from each donor; everything else stays
    bit-identical to `neutral.png`, which is also what stops the idle popping
    when the widget swaps to a reaction sprite.

    The left glance is the right one mirrored. Sheets come back with a forward
    pose, a blink and *one* look-aside, and the CSS holds the two gaze cells
    back to back, so they have to differ — see CHARACTERS.md.
    """
    base = Image.open(out / "neutral.png")
    mask = eye_mask(base.size, eye)

    def swap(donor: Image.Image, label: str) -> Image.Image:
        dx, dy = align(base, donor, eye)
        if max(abs(dx), abs(dy)) >= DRIFT:
            print(f"  ! {label} wanted to move {DRIFT}px or more — it is probably at a "
                  "different scale than the neutral, check the strip before shipping")
        frame = base.copy()
        frame.paste(ImageChops.offset(donor, -dx, -dy), (0, 0), mask)
        print(f"  {label}: aligned ({dx:+d},{dy:+d})")
        return frame

    right = swap(gaze, "gaze")
    axis = symmetry_axis(base, eye)
    left = base.copy()
    left.paste(ImageChops.offset(right.transpose(Image.FLIP_LEFT_RIGHT),
                                 2 * axis - base.width, 0), (0, 0), mask)
    frames = [base, swap(shut, "shut"), left, right]

    strip = Image.new("RGBA", (CELL[0] * len(frames), CELL[1]), (0, 0, 0, 0))
    for i, f in enumerate(frames):
        c = fit_cell(f, CELL)
        strip.paste(c, (i * CELL[0], 0), c)
    save(strip, out / "idle_strip.png")
    print(f"  idle_strip.png {strip.size} — open, shut, gaze-left (mirrored about "
          f"x={axis}), gaze-right")


def split_sheet(art: Image.Image) -> list[Image.Image]:
    """The figures on a contact sheet, in reading order, as separate cutouts.

    One flood fill per figure, each stamped with its own marker value, then a
    single pass to collect the boxes — a fill gives no bbox back, and rescanning
    per figure would be a full sweep each time.

    Row order cannot come from `y0` alone: a raised knee or a tilted head starts
    a figure higher than its neighbour. Figures are grouped into rows by vertical
    overlap instead, which holds however ragged the poses are.
    """
    work = art.getchannel("A").point(lambda v: 255 if v > 127 else 0).convert("RGB")
    px = work.load()
    n = 0
    for y in range(work.height):
        for x in range(work.width):
            if px[x, y] == (255, 255, 255):
                n += 1
                if n > 255:
                    raise SystemExit("more than 255 pieces on this sheet — the backdrop did not "
                                     "key, so every speckle counts as a figure")
                ImageDraw.floodfill(work, (x, y), (n, 0, 1), thresh=0)
    boxes: dict[int, list[int]] = {}
    for y in range(work.height):
        for x in range(work.width):
            c = px[x, y]
            if c[2] != 1:
                continue
            b = boxes.get(c[0])
            boxes[c[0]] = [min(b[0], x), min(b[1], y), max(b[2], x + 1), max(b[3], y + 1)] \
                if b else [x, y, x + 1, y + 1]

    # Frame numbers printed under the cells are pieces too; so is jpeg speckle.
    biggest = max((b[2] - b[0]) * (b[3] - b[1]) for b in boxes.values())
    keep = {k: b for k, b in boxes.items()
            if (b[2] - b[0]) * (b[3] - b[1]) > biggest * 0.15}

    rows: list[list[tuple[int, list[int]]]] = []
    for k, b in sorted(keep.items(), key=lambda kv: kv[1][1]):
        # Same row if it overlaps that row's vertical span by more than half.
        for r in rows:
            top, bot = min(v[1] for _, v in r), max(v[3] for _, v in r)
            if min(bot, b[3]) - max(top, b[1]) > (b[3] - b[1]) * 0.5:
                r.append((k, b))
                break
        else:
            rows.append([(k, b)])

    out = []
    for k, b in [kb for r in rows for kb in sorted(r, key=lambda kv: kv[1][0])]:
        # Masked by marker, not merely cropped: a neighbour's elbow or a speckle
        # inside this box would otherwise survive into the frame and widen the
        # alpha bbox that `register` measures.
        frame = art.crop(tuple(b))
        mask = work.crop(tuple(b)).point(lambda v: 255 if v == k else 0).getchannel("R")
        frame.putalpha(ImageChops.multiply(frame.getchannel("A"), mask))
        out.append(frame)
    return out


def build_sheet_idle(out: Path, art: Image.Image, order: list[int]) -> None:
    """An idle strip whose cells are whole frames off a contact sheet.

    The counterpart to `build_idle`: that one keeps one body and swaps only the
    eye rectangle, which is right when the sheet redraws the costume cell to
    cell. This one plays the cells as drawn — the body moves, so a pose or a
    weight shift can be animated, at the cost of whatever else the generator
    changed between frames.

    Cells are fitted on head width, not height. A sheet's rows are rarely at one
    scale (vera's second row is drawn 9% larger with longer legs), and a figure
    that grows mid-idle reads as the camera lurching rather than as the character
    moving. Head width is the thing a pose does not change, so matching it holds
    her one size and lets the floor line take the difference.
    """
    frames = split_sheet(art)
    if order and not all(1 <= i <= len(frames) for i in order):
        # Silently, 0 would mean the last frame and an overshoot would crash well
        # after the useful message.
        raise SystemExit(f"--order is 1-based over the {len(frames)} frames this sheet split "
                         f"into; got {','.join(map(str, order))}")
    order = order or list(range(1, len(frames) + 1))
    print(f"  {len(frames)} frames on the sheet, sequenced {','.join(map(str, order))}")

    # The first cell of the sequence is the pose at rest, so it defines the frame
    # every other cell — and every reaction sprite — is registered against.
    neutral = register(frames[order[0] - 1])
    save(neutral, out / "neutral.png")
    ref = reference(out / "neutral.png")
    cells = [neutral] + [register(frames[i - 1], ref, fit="head") for i in order[1:]]

    strip = Image.new("RGBA", (CELL[0] * len(cells), CELL[1]), (0, 0, 0, 0))
    for i, f in enumerate(cells):
        c = fit_cell(f, CELL)
        strip.paste(c, (i * CELL[0], 0), c)
    save(strip, out / "idle_strip.png")
    print(f"  neutral.png from frame {order[0]}; idle_strip.png {strip.size} — "
          f"{len(cells)} cells")


def build_portrait(out: Path, head: int = 0, ptop: int = 0) -> None:
    """The 4x2 head sheet, cropped from the eight registered states.

    Each crop is sized from that frame's own head, so the faces come out the same
    size cell to cell even where the body frames were fitted to different heights.

    Both measurements assume the top of the silhouette is the top of the head,
    which a tall hat breaks twice over: `head_metrics` measures the cone rather
    than the face, and anchoring at the hat tip crops a portrait of the hat.
    `--head`/`--portrait-top` are the override for that — see mubaba.
    """
    sheet = Image.new("RGBA", (PORTRAIT_CELL * 4, PORTRAIT_CELL * 2), (0, 0, 0, 0))
    frames = [(n, Image.open(out / f"{n}.png")) for n in PORTRAIT_ORDER]
    metrics = [head_metrics(im.getchannel("A")) for _, im in frames]
    # A pose that puts arms beside the face merges into one run and measures far
    # too wide, which would zoom that one cell out. The set agrees; trust it.
    typical = sorted(m[0] for m in metrics)[len(metrics) // 2]
    for i, ((name, src), (hw, htop, hcx)) in enumerate(zip(frames, metrics)):
        if not 0.75 < hw / typical < 1.25:
            hw = typical
        side = round((head or hw) * 1.35)          # head plus a collar of air
        top = ptop or htop - round(side * 0.06)
        head_crop = src.crop((hcx - side // 2, top, hcx - side // 2 + side, top + side))
        sheet.paste(head_crop.resize((PORTRAIT_CELL, PORTRAIT_CELL), Image.LANCZOS),
                    (i % 4 * PORTRAIT_CELL, i // 4 * PORTRAIT_CELL))
    save(sheet, out / "portrait.png")
    print(f"  portrait.png {sheet.size} — {', '.join(PORTRAIT_ORDER)}")


def save(im: Image.Image, path: Path) -> None:
    """Write, keeping a one-time .orig.png of whatever was there before."""
    backup = path.with_suffix(".orig.png")
    if path.is_file() and not backup.is_file():
        path.rename(backup)
    im.save(path)


def lens_centre(im: Image.Image):
    """(x, y, radius) of a glowing red lens — the `--glow` measurement.

    Deliberately not run unless asked for: "the reddest mass" also matches lips,
    and a wrong answer here would silently misplace the glow rather than fail.
    """
    px = im.load()
    pts = [(x, y) for y in range(im.height) for x in range(im.width)
           if (lambda p: p[3] > 128 and p[0] > 120 and p[0] - p[1] > 70 and p[0] - p[2] > 70)(px[x, y])]
    if len(pts) < 200:
        return None
    # Boots and shoulder vents are red too; the lens is the topmost cluster.
    top = min(y for _, y in pts)
    band = [(x, y) for x, y in pts if y < top + im.height * 0.08]
    bx = [x for x, _ in band]
    by = [y for _, y in band]
    return (sum(bx) // len(bx), sum(by) // len(by),
            max(max(bx) - min(bx), max(by) - min(by)) // 2)


def flag(args: list[str], name: str, default=None):
    """`--name value`, or default when absent."""
    return args[args.index(name) + 1] if name in args else default


def main() -> None:
    argv = sys.argv[1:]
    neutral_only = "--neutral-only" in argv
    glow = "--glow" in argv
    state = flag(argv, "--state")
    anchor = flag(argv, "--anchor", "feet")
    fit = flag(argv, "--fit", "height")
    head = int(flag(argv, "--head", 0))
    ptop = int(flag(argv, "--portrait-top", 0))
    eye = flag(argv, "--eye")
    order = flag(argv, "--order", "")
    skip = {v for f in ("--state", "--anchor", "--head", "--fit", "--portrait-top", "--eye",
                        "--order") if (v := flag(argv, f)) is not None}
    args = [a for a in argv if not a.startswith("--") and a not in skip]
    portrait_only = "--portrait" in argv
    idle = "--idle" in argv
    sheet = "--sheet" in argv
    # `--enclosed` with a slug and no render: the same fix, applied to what is built.
    declog_only = "--enclosed" in argv and len(args) == 1 and not (portrait_only or state)
    if anchor not in ("feet", "head") or fit not in ("height", "head") \
            or len(args) != (1 if portrait_only or declog_only else 3 if idle else 2) \
            or bool(idle) != bool(eye) or (bool(order) and not sheet):
        raise SystemExit(__doc__)
    slug = args[-1]
    # The repo's own `characters/` by default, so every recipe in CHARACTERS.md
    # still means what it says. The widget points this at the user's Application
    # Support directory instead: a character built into the app bundle would be
    # deleted by the next build and by the next update.
    out = Path(os.environ.get("HERMES_CHARACTERS_DIR") or (ROOT / "characters")) / slug
    out.mkdir(parents=True, exist_ok=True)

    if portrait_only:  # re-crop the sheet from states already on disk
        return build_portrait(out, head, ptop)

    if declog_only:
        # Measured for every frame before any of them is written: the guard is
        # there to stop a character being holed, and half a character is worse.
        done = []
        for p in sorted(out.glob("*.png")):
            if p.name.endswith(".orig.png"):
                continue
            fixed, share = declog(Image.open(p).convert("RGBA"))
            if share > CLOG:
                raise SystemExit(f"{p.name} is {share:.0%} neutral white — this character wears "
                                 "the backdrop colour, and clearing it would punch holes in "
                                 "them. Rebuild from the render instead.")
            done.append((p, fixed, share))
        for p, fixed, share in done:
            save(fixed, p)
            print(f"  {p.name}: {share:.2%} cleared")
        return

    if idle:
        # Two donors, registered against the neutral exactly as an expression is,
        # then reduced to their eye rectangles.
        ref = out / "neutral.png"
        if not ref.is_file():
            raise SystemExit(f"{ref} does not exist — build the neutral first, it is the body "
                             "every idle frame shares")
        box = tuple(int(v) for v in eye.split(","))
        if len(box) != 4 or box[0] >= box[2] or box[1] >= box[3]:
            raise SystemExit("--eye wants x0,y0,x1,y1 in pixels of the 1024x1853 frame")
        donors = [register(cutout(Image.open(a), "--enclosed" in argv), reference(ref))
                  for a in args[:2]]
        return build_idle(out, donors[0], donors[1], box)

    image = args[0]

    if sheet:  # every figure kept, not just the character — each cell is one
        return build_sheet_idle(out, cutout(Image.open(image), "--enclosed" in argv, pieces=True),
                                [int(v) for v in order.split(",") if v.strip()])

    art = cutout(Image.open(image), "--enclosed" in argv)

    if state:
        # One expression, registered against the neutral already in the directory.
        if state not in STATES:
            raise SystemExit(f"--state must be one of: {' '.join(STATES)}")
        ref = out / "neutral.png"
        if not ref.is_file():
            raise SystemExit(f"{ref} does not exist — build the neutral first, it is the reference")
        framed = register(art, reference(ref), head, anchor, fit)
        save(framed, out / f"{state}.png")
        print(f"  {state}.png written, anchored by {anchor}")
        return

    neutral = register(art)
    for name in (["neutral"] if neutral_only else STATES):
        save(neutral, out / f"{name}.png")
    print(f"  {'neutral' if neutral_only else '8 states'} written "
          f"({FRAME[0]}x{FRAME[1]}, bbox {neutral.getchannel('A').getbbox()})")

    # Four identical cells. The strip has to exist — style.css draws body-neutral
    # from it and steps across four cells — but with no shut-eye donor there is
    # nothing to differ between them, so the idle simply holds still.
    cell = fit_cell(neutral, CELL)
    strip = Image.new("RGBA", (CELL[0] * 4, CELL[1]), (0, 0, 0, 0))
    for i in range(4):
        strip.paste(cell, (i * CELL[0], 0), cell)
    save(strip, out / "idle_strip.png")
    print(f"  idle_strip.png {strip.size} — 4 identical cells, no blink")

    if not neutral_only:
        build_portrait(out, head, ptop)

    if glow and (lens := lens_centre(neutral)):
        # Into the 256x384 design box: contain is height-limited, so both axes
        # scale by 384/1853 and the sprite is centred horizontally.
        s = 384 / FRAME[1]
        print("\ncharacters.json glow block:")
        print(f'      "glow": {{ "x": {lens[0] * s + (256 - FRAME[0] * s) / 2:.1f}, '
              f'"y": {lens[1] * s:.1f}, "size": {max(lens[2] * s * 2.6, 8):.0f}, '
              f'"color": "255,60,40" }}')


if __name__ == "__main__":
    main()
