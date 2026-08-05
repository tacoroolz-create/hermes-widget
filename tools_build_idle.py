#!/usr/bin/env python3
"""Build body_sprites/idle_strip.png from the raw 4x6 character sheet.

The raw sheet redraws the entire body on every frame, so playing whole frames
makes the character shimmer. This takes ONE base frame as the body and swaps in
only the eye rectangle, so everything below the eyes is bit-identical across the
animation. The two gaze frames are synthesised by sliding the base's own iris,
because the sheet's look-aside frames come from a differently-proportioned row
and will not register against the base face.

Weeded out: the sheet's 24 frames contain only three distinct eye poses
(open / closed / look-aside) plus side and back views. The medic-kit frame is
skipped by request. Everything else is a redraw of a pose already covered.

  python3 tools_build_idle.py [path-to-sheet.png]
"""
from PIL import Image, ImageChops, ImageFilter
from pathlib import Path
import sys

SRC = Path(sys.argv[1] if len(sys.argv) > 1 else 'body_sprites/_source_sheet.png')
OUT = Path('body_sprites/idle_strip.png')

BASE_CELL = (0, 4)          # row 0, col 4 — cleanest open-eye frame
SHUT_CELL = (0, 1)          # same row, so the face registers
EYE = (33, 43, 80, 57)      # base-tile px: below the bangs (they differ per frame)
FACE = (26, 30, 92, 70)     # alignment window
FEATHER = 1
GAZE_DX = 2

# Cell geometry, derived from the existing emotion sprites so the idle sprite
# lands in exactly the same place on screen and swapping does not make her jump.
CELL = (296, 444)           # 2:3, matching #body-sprite's 256x384 box
CHAR_AT = (93, 132)


def slice_sheet(path):
    im = Image.open(path).convert('RGBA')
    W, H = im.size
    A = im.getchannel('A').load()
    T = 32

    def runs(flags, minrun):
        out, start = [], None
        for i, v in enumerate(flags):
            if v and start is None:
                start = i
            elif not v and start is not None:
                if i - start >= minrun:
                    out.append((start, i))
                start = None
        if start is not None and len(flags) - start >= minrun:
            out.append((start, len(flags)))
        return out

    rows = runs([any(A[x, y] > T for x in range(0, W, 2)) for y in range(H)], 40)
    cells = {}
    for ri, (y0, y1) in enumerate(rows):
        cols = runs([any(A[x, y] > T for y in range(y0, y1, 2)) for x in range(W)], 10)
        for ci, (x0, x1) in enumerate(cols):
            ys = [y for y in range(y0, y1) if any(A[x, y] > T for x in range(x0, x1))]
            cells[(ri, ci)] = im.crop((x0, ys[0], x1, ys[-1] + 1))
    return cells


cells = slice_sheet(SRC)
base = cells[BASE_CELL]
BW, BH = base.size
bp = base.load()


def is_iris(p):
    r, g, b, a = p
    return a > 128 and b > 100 and b - r > 30


def is_lash(p):
    r, g, b, a = p
    return a > 128 and r < 120 and g < 105 and b < 115 and abs(b - r) <= 45


def blink_frame():
    """Paste the closed eyes from the donor onto the base body."""
    d = cells[SHUT_CELL]
    d = d.resize((round(d.size[0] * BH / d.size[1]), BH), Image.LANCZOS)
    dp = d.load()

    def score(dx, dy):
        tot = n = 0
        for y in range(FACE[1], FACE[3]):
            for x in range(FACE[0], FACE[2]):
                if EYE[0] <= x < EYE[2] and EYE[1] <= y < EYE[3]:
                    continue
                sx, sy = x + dx, y + dy
                if not (0 <= sx < d.size[0] and 0 <= sy < d.size[1]):
                    return 1e9
                for i in range(3):
                    v = bp[x, y][i] - dp[sx, sy][i]
                    tot += v * v
                n += 3
        return (tot / n) ** 0.5

    resid, dx, dy = min((score(dx, dy), dx, dy)
                        for dy in range(-7, 8) for dx in range(-9, 10))
    sh = ImageChops.offset(d, -dx, -dy)
    if sh.size != base.size:
        c = Image.new('RGBA', base.size, (0, 0, 0, 0))
        c.paste(sh, (0, 0))
        sh = c
    mask = Image.new('L', (BW, BH), 0)
    mask.paste(255, (EYE[0] + FEATHER, EYE[1] + FEATHER, EYE[2] - FEATHER, EYE[3] - FEATHER))
    mask = mask.filter(ImageFilter.GaussianBlur(FEATHER))
    out = base.copy()
    out.paste(sh, (0, 0), mask)
    print(f'  blink: donor r{SHUT_CELL[0]}c{SHUT_CELL[1]} residual={resid:.2f} offset=({dx},{dy})')
    return out


def eye_clusters():
    cols = {}
    for y in range(EYE[1], EYE[3]):
        for x in range(EYE[0], EYE[2]):
            if is_iris(bp[x, y]):
                cols.setdefault(x, []).append(y)
    xs = sorted(cols)
    groups, cur = [], [xs[0]]
    for x in xs[1:]:
        if x - cur[-1] <= 2:
            cur.append(x)
        else:
            groups.append(cur)
            cur = [x]
    groups.append(cur)
    out = []
    for g in [g for g in groups if len(g) >= 4]:
        ys = [y for x in g for y in cols[x]]
        out.append((min(g), min(ys), max(g) + 1, max(ys) + 1))
    return out


def gaze_frame(dx):
    """Slide the iris block sideways; refill the vacated sliver with the real
    neighbouring sclera so it keeps its shading instead of a flat white bar."""
    out = base.copy()
    op = out.load()
    for (x0, y0, x1, y1) in eye_clusters():
        block = [[bp[x, y] for x in range(x0, x1)] for y in range(y0, y1)]
        for y in range(y0, y1):
            for x in range(x0, x1):
                if is_lash(bp[x, y]) or bp[x, y][3] < 128:
                    continue
                fill = None
                for step in range(1, 9):                 # look away from the shift
                    sx = x - (1 if dx > 0 else -1) * step
                    if not (0 <= sx < BW):
                        break
                    p = bp[sx, y]
                    if p[3] > 128 and not is_iris(p) and not is_lash(p):
                        fill = p
                        break
                op[x, y] = fill or (250, 250, 255, 255)
        for j, y in enumerate(range(y0, y1)):
            for i, x in enumerate(range(x0, x1)):
                tx = x + dx
                if not (0 <= tx < BW) or bp[tx, y][3] < 128 or is_lash(bp[tx, y]):
                    continue
                op[tx, y] = block[j][i]
    return out


print(f'source {SRC}  base=r{BASE_CELL[0]}c{BASE_CELL[1]} {base.size}  eyes={eye_clusters()}')
frames = [('open', base), ('shut', blink_frame()),
          ('gaze_l', gaze_frame(-GAZE_DX)), ('gaze_r', gaze_frame(GAZE_DX))]

strip = Image.new('RGBA', (CELL[0] * len(frames), CELL[1]), (0, 0, 0, 0))
for i, (name, img) in enumerate(frames):
    strip.paste(img, (i * CELL[0] + CHAR_AT[0], CHAR_AT[1]), img)
OUT.parent.mkdir(exist_ok=True)
strip.save(OUT)
print(f'wrote {OUT}  {strip.size}  frames={[n for n, _ in frames]}')
