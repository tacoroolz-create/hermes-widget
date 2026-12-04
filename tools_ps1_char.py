#!/usr/bin/env python3
"""Render a PS1-era low-poly character straight into a character directory.

    python3 tools_ps1_char.py mia-ps1
    python3 tools_ps1_char.py mia-ps1 --views     # a turntable, to check form

No ComfyUI, no Blender, no scanned art. The model is the prisms, plates and
cheap spheres declared in `mia()`, lit by one directional light quantised into a
few bands, drawn by the numpy rasteriser in `raster()` at RES pixels tall and
nearest-upscaled into the 1024x1853 frame.

The reference is Mega Man Legends, and everything here that looks like a
decision is a copy of one of theirs:

*   **Surfaces are textured, not coloured.** `band()` paints a strip of flat
    tones that a prism wraps around itself, so a gold cuff is two rows of a 64px
    texture rather than a ring of geometry. `face_texture()` paints the face,
    That era modelled almost nothing it could paint, and painting it is also how
    detail survives at 150 pixels tall.
*   **u,v are interpolated affinely**, with no perspective correction. That is
    not a shortcut; it is the warp the era is remembered for.
*   **The skull is a truncated pyramid** — four rings, narrow at the crown,
    widest at the temple, tapering to a small chin.
*   **Hair is flat plates**, not a surface. A blunt fringe is five quads hung off
    the crown, the side locks are two more, and the long mass at the back is one
    flattened prism with a lighter tone painted across its top.
*   **The framebuffer is 15-bit with an ordered dither.** Five bits a channel is
    what the hardware had, and the 4x4 Bayer pattern is what it used to fake the
    rest — visible as a checkerboard anywhere a surface shades off, which is the
    single most recognisable thing about a screenshot from that machine.
*   **The light barely bites.** AMBIENT is high and KEY is low: the palette does
    the work and shading only rounds it.

Writes neutral/happy/sad/surprised/angry/thinking/excited/flustered.png, the
idle strip (breathe + blink, a real loop because it is generated) and the
reaction strip (each expression as a short move out of the neutral pose). No
portrait sheet: her manifest points at the hand-drawn one, because that is what
this era did — a low-poly character in the world, a 2D portrait in the dialogue.
"""

from __future__ import annotations

import math
import sys
from functools import lru_cache
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

from tools_build_char import BBOX, CELL, FRAME, PORTRAIT_ORDER, save

ROOT = Path(__file__).resolve().parent

RES = (124, 184)        # render buffer. The PS1 look is this number being small.
BANDS = 5               # shading steps; PS1 vertex lighting had no smooth ramp
KEY = 1.10              # how hard the light bites
AMBIENT = 0.68
LIGHT = (-0.35, 0.50, 0.79)
YAW = math.radians(9)   # a hair off straight-on, so the figure has a near side
CAM = (0.0, 75.0, 300.0)
FOCAL = 326.0
SS = 8                  # supersampling textures are painted at, then shrunk —
                        # the AA is what makes a 2-texel lash read as a lash

# 4x4 Bayer, centred on zero: one 5-bit step of dither either way.
BAYER = (np.array([[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]],
                  np.float32) + 0.5) / 16 - 0.5

# Palette, sampled off body_sprites/neutral.png and pushed brighter and more
# saturated — that is the difference between this era's palettes and a painting.
SKIN = (250, 214, 198)
SKIN_D = (222, 174, 158)
HAIR = (54, 74, 132)
HAIR_L = (86, 149, 203)
HAIR_D = (34, 46, 92)
WHITE = (247, 247, 250)
WHITE_D = (198, 202, 222)
GOLD = (246, 198, 68)
GOLD_D = (190, 140, 36)
EYE_W = (252, 252, 252)
IRIS = (72, 186, 236)
IRIS_D = (30, 116, 176)
DARK = (28, 26, 44)
MOUTH = (188, 106, 104)
BLUSH = (240, 150, 142)


class Decal:
    """A textured paint: an (h, w, 4) uint8 array plus one (u, v) per point."""

    __slots__ = ("tex", "uv")

    def __init__(self, tex, uv):
        self.tex, self.uv = tex, uv


# ---------------------------------------------------------------- textures

def band(stops, h=64, seam=None):
    """A strip of flat tones for a prism to wrap around itself.

    `stops` is (v0, v1, colour) top to bottom. Six texels wide because nothing
    here varies around the circumference — a cuff is a band, not a pattern.

    `seam` darkens the outermost column, which lands on *every* facet edge once
    the prism wraps it: one texel of texture buys a pleated skirt, and it is how
    that era got panel lines onto a model with forty polygons in it.
    """
    a = np.zeros((h, 16, 4), np.uint8)
    for v0, v1, col in stops:
        a[int(round(v0 * h)):int(round(v1 * h))] = (*col, 255)
    if seam:
        a[:, 0, :3] = seam
        a[:, -1, :3] = seam
    return a


def painted(size, draw):
    """Paint an RGBA texture SS times too big and shrink it, so the handful of
    texels a feature gets are antialiased rather than jagged."""
    im = Image.new("RGBA", (size[0] * SS, size[1] * SS), (0, 0, 0, 0))
    draw(ImageDraw.Draw(im, "RGBA"), im.width, im.height)
    return np.asarray(im.resize(size, Image.LANCZOS))


FACES = {
    #            brow tilt, brow y, lid, iris (x, y), mouth
    "neutral":   (0.00,  0.00, 0.00, (0.00,  0.00), "line"),
    "happy":     (0.05,  0.02, 0.34, (0.00,  0.00), "smile"),
    "sad":       (-0.30, 0.00, 0.22, (0.00, -0.06), "frown"),
    "surprised": (0.00,  0.06, -0.30, (0.00, 0.00), "open"),
    "angry":     (0.34, -0.05, 0.10, (0.00,  0.00), "frown"),
    "thinking":  (0.16,  0.02, 0.20, (0.16,  0.03), "small"),
    "excited":   (0.02,  0.05, -0.18, (0.00, 0.00), "grin"),
    "flustered": (-0.18, 0.03, -0.08, (0.00, -0.05), "wave"),
}

TEX = (23, 27)          # face texture: the head's front, in model units


@lru_cache(maxsize=None)
def face_texture(state, blink=0):
    """The face, painted. Every feature is placed as a fraction of the head's
    front, so moving a ring in SKULL never breaks the layout."""
    tilt, browy, lid, iris, mouth = FACES[state]
    lid = min(1.0, lid + blink)

    def paint(d, W, H):
        # The hairline is painted, not modelled. Whatever sliver of skull shows
        # around the edge of the hair geometry — and at this facet size there is
        # always one — comes out hair-coloured instead of a pink rim round her
        # head. It is what a texture artist would have done anyway.
        d.rectangle((0, 0, W, H), fill=HAIR)
        d.rectangle((W * 0.055, H * 0.17, W * 0.945, H), fill=SKIN)
        # Faint: just enough contrast under the jaw to read as a solid, not the
        # hard band that made her look bearded. The legs and the uniform get
        # their shading from the light; a face this small cannot take the same.
        d.rectangle((0, H * 0.90, W, H), fill=SKIN_D + (60,))

        def px(fx, fy):
            return (fx * W, fy * H)

        def ell(fx, fy, fw, fh, fill):
            x, y = px(fx, fy)
            d.ellipse((x - fw * W / 2, y - fh * H / 2, x + fw * W / 2, y + fh * H / 2),
                      fill=fill)

        if state == "flustered":
            for fx in (0.115, 0.885):
                ell(fx, 0.735, 0.24, 0.10, BLUSH + (120,))

        eye_w, eye_h = 0.31, 0.24
        for side, fx in ((-1, 0.295), (1, 0.705)):
            open_h = eye_h * max(0.0, 1 - lid)
            if open_h < 0.05:                              # shut: one lash stroke
                x, y = px(fx, 0.614)
                d.line((x - eye_w * W / 2, y, x + eye_w * W / 2, y),
                       fill=DARK, width=int(1.6 * SS))
                continue
            ell(fx, 0.614, eye_w, open_h, EYE_W)
            ix, iy = fx + iris[0] * 0.5, 0.614 + iris[1]   # both eyes look one way
            ell(ix, iy, eye_w * 0.50, min(open_h * 0.92, eye_h * 0.86), IRIS)
            ell(ix, iy + 0.018, eye_w * 0.36, min(open_h * 0.60, eye_h * 0.52), IRIS_D)
            ell(ix, iy, eye_w * 0.22, min(open_h * 0.56, eye_h * 0.50), DARK)
            ell(ix - 0.05 * side, iy - 0.040, eye_w * 0.17, eye_h * 0.20, EYE_W)
            x, y = px(fx, 0.614 - open_h / 2)
            d.line((x - eye_w * W / 2, y + 0.1 * SS, x + eye_w * W / 2, y + 0.1 * SS),
                   fill=DARK, width=int(1.0 * SS))
            d.line((x + side * eye_w * W / 2, y + 0.1 * SS,
                    x + side * (eye_w * W / 2 + 0.9 * SS), y - 0.5 * SS),
                   fill=DARK, width=int(1.0 * SS))

        for side, fx in ((-1, 0.295), (1, 0.705)):         # brows
            x, y = px(fx, 0.468 - browy)
            half, drop = 0.125 * W, tilt * 0.125 * W * 1.5
            d.line((x - half, y + drop * side, x + half, y - drop * side),
                   fill=HAIR, width=int(1.2 * SS))

        x, y = px(0.5, 0.780)                              # nose: a shadow, no more
        d.line((x, y, x, y + 1.2 * SS), fill=SKIN_D, width=int(1.1 * SS))

        mx, my = px(0.5, 0.855)
        w, h = 0.085 * W, 0.05 * H
        if mouth == "open":
            d.ellipse((mx - w * 0.7, my - h * 1.6, mx + w * 0.7, my + h * 1.8), fill=DARK)
        elif mouth == "grin":
            d.chord((mx - w * 1.4, my - h * 2.4, mx + w * 1.4, my + h * 2.6), 0, 180,
                    fill=DARK)
        elif mouth == "smile":
            d.arc((mx - w * 1.5, my - h * 2.2, mx + w * 1.5, my + h * 1.6), 20, 160,
                  fill=MOUTH, width=int(1.4 * SS))
        elif mouth == "frown":
            d.arc((mx - w * 1.3, my - h * 0.6, mx + w * 1.3, my + h * 3.0), 200, 340,
                  fill=MOUTH, width=int(1.4 * SS))
        elif mouth == "wave":
            d.arc((mx - w * 1.2, my - h, mx + w * 0.1, my + h), 200, 340,
                  fill=MOUTH, width=int(1.3 * SS))
            d.arc((mx - w * 0.1, my - h * 2, mx + w * 1.2, my), 20, 160,
                  fill=MOUTH, width=int(1.3 * SS))
        else:
            ww = w * (0.6 if mouth == "small" else 1.0)
            d.line((mx - ww, my, mx + ww, my), fill=MOUTH, width=int(1.3 * SS))

    return painted(TEX, paint)


# ---------------------------------------------------------------- geometry

def rot(p, rx=0.0, ry=0.0, rz=0.0):
    x, y, z = p
    if rx:
        y, z = y * math.cos(rx) - z * math.sin(rx), y * math.sin(rx) + z * math.cos(rx)
    if ry:
        x, z = x * math.cos(ry) + z * math.sin(ry), -x * math.sin(ry) + z * math.cos(ry)
    if rz:
        x, y = x * math.cos(rz) - y * math.sin(rz), x * math.sin(rz) + y * math.cos(rz)
    return (x, y, z)


def box(centre, size, color, rx=0.0, ry=0.0, rz=0.0, pivot=None):
    sx, sy, sz = (s / 2 for s in size)
    local = [(x, y, z) for x in (-sx, sx) for y in (-sy, sy) for z in (-sz, sz)]
    pivot = pivot or centre
    off = tuple(c - p for c, p in zip(centre, pivot))
    v = [tuple(a + b for a, b in zip(rot(tuple(l + o for l, o in zip(p, off)), rx, ry, rz), pivot))
         for p in local]
    faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6),
             (0, 2, 6, 4), (1, 5, 7, 3)]
    return [([v[a], v[b], v[c], v[d]], color) for a, b, c, d in faces]


def blob(centre, radii, color, seg=6, ring=3, carve=None):
    """A very cheap sphere — a joint ball, or a scalp.

    `carve(point)` drops any quad with a corner it returns true for. Corners
    rather than centres: a facet this coarse can straddle a whole face and still
    have its middle somewhere else.
    """
    cx, cy, cz = centre
    rx, ry, rz = radii
    out = []
    for i in range(ring):
        t0, t1 = math.pi * i / ring, math.pi * (i + 1) / ring
        for j in range(seg):
            p0, p1 = math.tau * j / seg, math.tau * (j + 1) / seg
            def v(t, p):
                return (cx + rx * math.sin(t) * math.cos(p), cy + ry * math.cos(t),
                        cz + rz * math.sin(t) * math.sin(p))
            q = [v(t0, p0), v(t0, p1), v(t1, p1), v(t1, p0)]
            if carve and any(carve(p) for p in q):
                continue
            out.append((q, color))
    return out


def prism(top, length, r0, r1, paint, seg=8, rx=0.0, rz=0.0, sq=1.0, cap=False,
          vspan=(0.0, 1.0)):
    """A tapered prism hanging from `top`: radius r0 there, r1 at the far end.

    Every limb and every piece of clothing is one of these. `sq` squashes z, so a
    torso is an ellipse in section without a second primitive; the half-step
    angle offset puts a flat facet square to the camera rather than an edge,
    which keeps a front-on figure from having a seam down her middle.

    Give `paint` a texture and v runs `vspan` down the length while *every* facet
    spans the whole width of it. Trim painted at a v is then a ring around the
    garment, and a dark column at the texture's edge is a crease at every facet
    join — which is a pleated skirt for one texel of texture.
    """
    ang = [math.tau * (j + 0.5) / seg for j in range(seg)]
    def ring(y, r):
        return [tuple(a + b for a, b in
                      zip(rot((r * math.cos(t), y, r * sq * math.sin(t)), rx=rx, rz=rz), top))
                for t in ang]
    hi, lo = ring(0.0, r0), ring(-length, r1)
    tex = paint if isinstance(paint, np.ndarray) else None
    out = []
    for j in range(seg):
        quad = [hi[j], hi[(j + 1) % seg], lo[(j + 1) % seg], lo[j]]
        if tex is None:
            out.append((quad, paint))
        else:
            out.append((quad, Decal(tex, ((0.0, vspan[0]), (1.0, vspan[0]),
                                          (1.0, vspan[1]), (0.0, vspan[1])))))
    end = tuple(a + b for a, b in zip(rot((0, -length, 0), rx=rx, rz=rz), top))
    if cap:
        solid = paint if tex is None else tuple(int(c) for c in tex[-1, 0, :3])
        mid = tuple(a + b for a, b in zip(rot((0, 0, 0), rx=rx, rz=rz), top))
        top_col = paint if tex is None else tuple(int(c) for c in tex[0, 0, :3])
        out += [([mid, hi[j], hi[(j + 1) % seg], mid], top_col) for j in range(seg)]
        out += [([end, lo[j], lo[(j + 1) % seg], end], solid) for j in range(seg)]
    return out, end


def plate(pts, paint):
    """One flat quad. Hair is made of these."""
    return [(list(pts), paint)]


# ---------------------------------------------------------------- the skull

# Crown to chin: (y from centre, half width, half depth). Widest at the temple,
# easing in through the cheek, then a hard pull to a chin less than half that
# width — the pyramid every girl in that era has. Five rings: a gentle taper
# over four of them read as a square head, and the whole narrowing in one step
# reads as a jaw shelf. The hard part has to be the *last* gap.
SKULL = ((15.1, 9.2, 9.6), (5.5, 11.4, 11.0), (-2.0, 10.4, 10.0),
         (-7.0, 8.2, 8.4), (-11.4, 6.2, 6.4))
HEAD_SZ = (SKULL[1][1] * 2, SKULL[0][0] - SKULL[-1][0], SKULL[1][2] * 2)


def head_mesh(centre, tex, rx=0.0, ry=0.0):
    """The tapered skull, with the painted face across its whole front.

    The front quads carry the texture, split at every ring, so v runs 0 at the
    crown to 1 at the chin however the rings move — `face_texture`'s layout
    never has to know the shape.
    """
    rings = [[tuple(a + b for a, b in zip(rot(p, rx=rx, ry=ry), centre))
              for p in ((-w, dy, d), (w, dy, d), (w, dy, -d), (-w, dy, -d))]
             for dy, w, d in SKULL]
    span = SKULL[0][0] - SKULL[-1][0]
    v = [(SKULL[0][0] - r[0]) / span for r in SKULL]
    out = []
    for i in range(len(rings) - 1):
        a, b, v0, v1 = rings[i], rings[i + 1], v[i], v[i + 1]
        out.append(([a[0], a[1], b[1], b[0]],
                    Decal(tex, ((0, v0), (1, v0), (1, v1), (0, v1)))))
        out.append(([a[1], a[2], b[2], b[1]], SKIN))
        out.append(([a[3], a[0], b[0], b[3]], SKIN))
        out.append(([a[2], a[3], b[3], b[2]], SKIN_D))
    return out + [(rings[0], SKIN), (rings[-1], SKIN_D)]


def skull_width(dy):
    """Half-width of the skull at `dy` from its centre — what hair hugs."""
    for (y0, w0, _), (y1, w1, _) in zip(SKULL, SKULL[1:]):
        if y1 <= dy <= y0:
            return w1 + (w0 - w1) * (dy - y1) / (y0 - y1)
    return SKULL[0][1] if dy > SKULL[0][0] else SKULL[-1][1]


def skull_depth(dy):
    for (y0, _, d0), (y1, _, d1) in zip(SKULL, SKULL[1:]):
        if y1 <= dy <= y0:
            return d1 + (d0 - d1) * (dy - y1) / (y0 - y1)
    return SKULL[0][2] if dy > SKULL[0][0] else SKULL[-1][2]


# ---------------------------------------------------------------- the model

POSES = {
    #             arm z (L, R), forearm x (L, R), forearm z (L, R), head (rx, ry)
    "neutral":   ((0.27, 0.27), (0.14, 0.14), (0.00,  0.00), (0.00,  0.00)),
    "happy":     ((0.26, 0.48), (0.20, 0.24), (0.00, -1.05), (0.00,  0.05)),
    "sad":       ((0.18, 0.18), (0.08, 0.08), (0.00,  0.00), (0.20,  0.00)),
    "surprised": ((0.46, 0.46), (0.28, 0.28), (0.10,  0.10), (-0.10, 0.00)),
    "angry":     ((0.30, 0.30), (0.42, 0.42), (-0.55, -0.55), (-0.06, 0.00)),
    "thinking":  ((0.18, 0.15), (0.08, 0.30), (0.00, -3.05), (0.10, -0.16)),
    "excited":   ((2.30, 2.30), (0.10, 0.10), (0.25,  0.25), (-0.12, 0.00)),
    "flustered": ((0.45, 0.45), (0.30, 0.30), (-3.15, -3.15), (0.10, 0.10)),
}

HEAD = (0.0, 132.0, 0.0)
HIP, KNEE, WAIST, SHOULDER = 86.0, 48.0, 94.0, 114.0


@lru_cache(maxsize=None)
def kit():
    """Every texture the uniform needs, painted once.

    Trim is a band at a v, which is a ring around whatever prism wears it — the
    era's own trick, and the reason a gold cuff costs nothing.
    """
    return {
        "bodice": band([(0.00, 0.09, GOLD), (0.09, 0.14, WHITE_D), (0.14, 0.86, WHITE),
                        (0.86, 0.95, GOLD), (0.95, 1.00, GOLD_D)]),
        "skirt":  band([(0.00, 0.86, WHITE), (0.86, 0.95, GOLD), (0.95, 1.00, GOLD_D)],
                       seam=WHITE_D),
        "sleeve": band([(0.00, 0.08, GOLD), (0.08, 0.84, WHITE), (0.84, 0.94, GOLD),
                        (0.94, 1.00, WHITE_D)]),
        "boot":   band([(0.00, 0.10, GOLD), (0.10, 0.16, WHITE_D), (0.16, 0.88, WHITE),
                        (0.88, 1.00, WHITE_D)]),
        "hair":   band([(0.00, 0.11, HAIR_L), (0.11, 0.18, HAIR), (0.18, 0.72, HAIR),
                        (0.72, 1.00, HAIR_D)], seam=HAIR_D),
    }


def hair(head, hrx, hry):
    """Flat plates, the way that era built hair. A blunt fringe hung off the
    crown, two side locks, and one flattened prism for the long mass behind."""
    tx = kit()["hair"]
    out = []

    def at(p):
        return tuple(a + b for a, b in zip(rot(p, rx=hrx, ry=hry), head))

    def curve(x, dy, out_by):
        """A point just in front of the face at this height.

        The skull's front is a flat quad, not a cylinder — laying the fringe on
        an ellipse put it *behind* the forehead everywhere but the centre line,
        which is why it vanished. Flat, minus a little at the edges so the plates
        wrap towards the temples rather than sticking out like a visor.
        """
        w, d = skull_width(dy), skull_depth(dy) + out_by
        return at((x, dy, d - 2.0 * (x / max(w, 1e-6)) ** 2))

    # One sphere around the whole skull with the *face* cut out of it, built in
    # head-local coordinates so the cut can ask `skull_depth` where the front is.
    # A dome only covered the crown, and the turntable showed her bald from the
    # back for three passes before anything but the front was ever rendered.
    scalp = blob((0, 3.5, -1.5), (15.6, 17.6, 15.8), HAIR, seg=10, ring=6,
                 carve=lambda q: q[1] < 11.5 and q[2] > skull_depth(q[1]) - 1.5
                 and abs(q[0]) < skull_width(q[1]) - 1.0)
    out += [([at(q) for q in quad], col) for quad, col in scalp]
    # The fringe: five plates from the crown to just above the brows, the middle
    # ones hanging lower — the blunt-cut-with-points shape she has. Their x stays
    # inside the skull's own width, or `curve` runs out of circle and folds them
    # flat into her forehead.
    # Six of them, spanning the head's *full* width: the face texture runs to the
    # temples, so a fringe that stops short leaves two strips of bare forehead
    # down the sides of it.
    edge = [-10.8, -7.2, -3.6, 0.0, 3.6, 7.2, 10.8]
    drops = [3.0, 1.4, 0.4, 0.4, 1.4, 3.0]
    for i in range(6):
        x0, x1 = edge[i], edge[i + 1]
        yb = 6.4 - drops[i]
        out += plate([curve(x0, 15.3, 1.6), curve(x1, 15.3, 1.6),
                      curve(x1, yb, 2.4), curve(x0, yb, 2.4)],
                     Decal(tx, ((0.1, 0.04), (0.9, 0.04), (0.9, 0.42), (0.1, 0.42))))
    for s in (-1, 1):
        # Side locks with volume: a flattened prism rather than a plate, because
        # a plate at this angle is nearly edge-on and reads as a blue line.
        out += prism(at((s * 10.6, 12.0, 0.0)), 42, 5.6, 4.2, tx, seg=5, sq=0.85,
                     rx=hrx, rz=s * -0.05, cap=True, vspan=(0.05, 0.95))[0]
    # Narrow, and set well back: wide enough to clear her shoulders it reads as
    # a navy cape the moment she raises an arm.
    back, _ = prism(at((0, 14.0, -6.5)), 60, 12.4, 7.4, tx, seg=8, sq=0.82,
                    rx=hrx, cap=True)
    return out + back


def mia(state="neutral", breathe=0.0, blink=0.0, sway=0.0, pose=None):
    """The whole figure, feet on y=0. `breathe`/`sway` are the idle's only
    motion; `pose` overrides the state's own, which is how a reaction gets
    part-way into one."""
    (az_l, az_r), (fx_l, fx_r), (fz_l, fz_r), (hrx, hry) = pose or POSES[state]
    az_l, az_r = az_l + sway * 0.04, az_r - sway * 0.02
    lift = breathe * 0.7
    t = kit()
    m = []

    for side in (-1, 1):
        # The legs start at the hip, inside the skirt, not at its hem — a body
        # sitting on top of two sticks is the first thing that reads as wrong.
        hip = (side * 7.0, HIP, 0.0)
        thigh, knee = prism(hip, HIP - KNEE, 6.6, 6.6, SKIN, seg=6, rz=side * -0.05)
        m += thigh
        m += blob(knee, (6.0, 5.4, 6.0), SKIN, seg=5, ring=3)
        boot, ankle = prism((knee[0], KNEE - 2, knee[2]), KNEE - 10, 7.2, 5.8,
                            t["boot"], seg=6, rz=side * -0.02)
        m += boot
        m += prism((knee[0], 8.0, knee[2]), 8.0, 6.6, 7.0, t["boot"], seg=6,
                   vspan=(0.9, 1.0))[0]
        m += box((knee[0], 3.0, knee[2] + 4.6), (11.0, 6.0, 10.5), WHITE)

    m += prism((0, SHOULDER + 13 + lift, 0), 13, 5.0, 6.2, SKIN, seg=6)[0]     # neck
    body, waist = prism((0, SHOULDER + 8 + lift, 0), SHOULDER + 8 - WAIST + 2,
                        10.8, 10.2, t["bodice"], seg=8, sq=0.86 + breathe * 0.04)
    # Wider at the waist and flaring harder, rather than starting higher: hips
    # narrow enough to hide are too narrow to stand on, so the skirt does the
    # work of covering them — but raising its top swallowed the gold at her waist.
    skirt, hem = prism((0, WAIST + lift, 0), 22, 12.0, 20.5, t["skirt"], seg=10,
                       sq=0.96, cap=True)
    m += body + skirt

    for side, az, fx, fz in ((-1, az_l, fx_l, fz_l), (1, az_r, fx_r, fz_r)):
        sh = (side * 11.2, SHOULDER + lift, 1.0)
        m += blob(sh, (6.2, 5.8, 6.2), WHITE, seg=6, ring=3)
        upper, elbow = prism(sh, 22, 5.8, 4.7, t["sleeve"], seg=6, rz=side * az,
                             vspan=(0.0, 0.5))
        m += upper
        m += blob(elbow, (4.5, 4.2, 4.5), WHITE, seg=5, ring=3)
        fore, wrist = prism(elbow, 20, 4.7, 4.0, t["sleeve"], seg=6, rx=-fx,
                            rz=side * (az + fz), vspan=(0.5, 1.0))
        m += fore
        m += blob(wrist, (4.0, 4.4, 4.0), SKIN, seg=5, ring=3)

    head = (HEAD[0], HEAD[1] + lift, HEAD[2])
    m += head_mesh(head, face_texture(state, round(blink, 2)), rx=hrx, ry=hry)
    m += hair(head, hrx, hry)
    return m


MODELS = {"mia-ps1": mia}


# ---------------------------------------------------------------- rasteriser

def normal(v):
    u = tuple(a - b for a, b in zip(v[1], v[0]))
    w = tuple(a - b for a, b in zip(v[2], v[0]))
    n = (u[1] * w[2] - u[2] * w[1], u[2] * w[0] - u[0] * w[2], u[0] * w[1] - u[1] * w[0])
    ln = math.sqrt(sum(c * c for c in n)) or 1.0
    return tuple(c / ln for c in n)


def raster(model, size, yaw=None):
    W, H = size
    yaw = YAW if yaw is None else yaw
    buf = np.zeros((H, W, 3), np.float32)
    hit = np.zeros((H, W), bool)
    depth = np.full((H, W), -1e30, np.float32)
    ln = math.sqrt(sum(c * c for c in LIGHT))
    light = tuple(c / ln for c in LIGHT)

    def project(p):
        x, y, z = rot(p, ry=yaw)
        zv = max(1.0, CAM[2] - z)
        return (round(W / 2 + FOCAL * (x - CAM[0]) / zv),
                round(H / 2 - FOCAL * (y - CAM[1]) / zv), 1.0 / zv)

    for pts, paint in model:
        world = [rot(p, ry=yaw) for p in pts]
        n = normal(world)
        # ponytail: no backface cull — flip the normal towards the camera and let
        # the z-buffer sort it out. Winding-order bugs stop existing.
        if n[2] < 0:
            n = tuple(-c for c in n)
        lam = max(0.0, sum(a * b for a, b in zip(n, light)))
        shade = round(min(1.0, AMBIENT + (1 - AMBIENT) * lam * KEY) * BANDS) / BANDS
        sp = [project(p) for p in pts]
        decal = paint if isinstance(paint, Decal) else None
        for a, b, c in ((0, 1, 2), (0, 2, 3)):
            uv = None if not decal else (decal.uv[a], decal.uv[b], decal.uv[c])
            fill(buf, hit, depth, sp[a], sp[b], sp[c],
                 None if decal else paint, None if not decal else decal.tex, uv, shade)

    # 15-bit colour with an ordered dither — the hardware's palette, and the
    # checkerboard it faked the rest with, which no later machine has.
    d = np.tile(BAYER, (H // 4 + 1, W // 4 + 1))[:H, :W, None]
    q = np.clip(np.rint(buf / 255 * 31 + d), 0, 31) * (255 / 31)
    out = np.dstack([q, np.where(hit, 255, 0)]).astype(np.uint8)
    return Image.fromarray(out, "RGBA")


def fill(buf, hit, depth, a, b, c, rgb, tex, uv, shade):
    H, W = depth.shape
    x0, x1 = max(0, min(a[0], b[0], c[0])), min(W - 1, max(a[0], b[0], c[0]))
    y0, y1 = max(0, min(a[1], b[1], c[1])), min(H - 1, max(a[1], b[1], c[1]))
    area = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])
    if x1 < x0 or y1 < y0 or area == 0:
        return
    X = np.arange(x0, x1 + 1, dtype=np.float32)[None, :]
    Y = np.arange(y0, y1 + 1, dtype=np.float32)[:, None]
    # wa/wb/wc are the weights of a, b and c, each from the edge opposite it.
    wc = ((b[0] - a[0]) * (Y - a[1]) - (b[1] - a[1]) * (X - a[0])) / area
    wa = ((c[0] - b[0]) * (Y - b[1]) - (c[1] - b[1]) * (X - b[0])) / area
    wb = 1.0 - wa - wc
    m = (wa >= 0) & (wb >= 0) & (wc >= 0)
    if not m.any():
        return
    z = wa * a[2] + wb * b[2] + wc * c[2]
    sub = depth[y0:y1 + 1, x0:x1 + 1]
    m &= z > sub
    if not m.any():
        return
    if tex is not None:
        # Affine, deliberately: no perspective correction is the warp.
        th, tw = tex.shape[:2]
        u = wa * uv[0][0] + wb * uv[1][0] + wc * uv[2][0]
        v = wa * uv[0][1] + wb * uv[1][1] + wc * uv[2][1]
        ui = np.clip((u * tw).astype(np.int32), 0, tw - 1)
        vi = np.clip((v * th).astype(np.int32), 0, th - 1)
        texel = tex[vi, ui]
        m &= texel[..., 3] > 127
        if not m.any():
            return
        col = texel[..., :3].astype(np.float32) * shade
    else:
        col = np.empty(m.shape + (3,), np.float32)
        col[:] = rgb
        col *= shade
    sub[m] = z[m]
    buf[y0:y1 + 1, x0:x1 + 1][m] = col[m]
    hit[y0:y1 + 1, x0:x1 + 1] |= m


# ---------------------------------------------------------------- output

def frame(im, fit):
    scale, dx, dy = fit
    big = im.resize((round(im.width * scale), round(im.height * scale)), Image.NEAREST)
    out = Image.new("RGBA", FRAME, (0, 0, 0, 0))
    out.paste(big, (dx, dy), big)
    return out


def fit_from(im):
    """One transform, measured off neutral, applied to every frame — the
    CHARACTERS.md lesson: per-frame fitting is what makes a set jitter."""
    x0, y0, x1, y1 = im.getchannel("A").getbbox()
    scale = (BBOX[1] - BBOX[0]) / (y1 - y0)
    return scale, round(FRAME[0] / 2 - (x0 + x1) / 2 * scale), round(BBOX[0] - y0 * scale)


def cell(im):
    """fit_cell, but NEAREST — LANCZOS would sand the pixels off."""
    s = min(CELL[0] / im.width, CELL[1] / im.height)
    small = im.resize((round(im.width * s), round(im.height * s)), Image.NEAREST)
    out = Image.new("RGBA", CELL, (0, 0, 0, 0))
    out.paste(small, ((CELL[0] - small.width) // 2, CELL[1] - small.height), small)
    return out


IDLE_CELLS, IDLE_COLS = 24, 8
REACT_CELLS, REACT_COLS, REACT_FPS = 12, 8, 24
REACT_STATES = [n for n in PORTRAIT_ORDER if n != "neutral"]


def ease(t):
    """easeOutBack — overshoot and settle. A reaction that arrives linearly reads
    as a slideshow; the overshoot is the whole difference between moving and
    being moved."""
    c1 = 1.70158
    return 1 + (c1 + 1) * (t - 1) ** 3 + c1 * (t - 1) ** 2


def react_frames():
    """Every expression as a short move out of the neutral pose.

    Twelve frames at 24fps rather than six at 14: the frames cost 0.02s each to
    render and the only real price is texture, and six of them was a slideshow
    next to what that era's cut-scenes ran at.

    The pose table is numbers, so a reaction is a lerp through it — no second
    set of poses to author or keep in step. The face swaps on the second frame
    rather than the first, which leaves one frame of her old expression: at
    14fps that reads as the beat before she reacts.
    """
    rest = POSES["neutral"]
    for state in REACT_STATES:
        end = POSES[state]
        for i in range(REACT_CELLS):
            e = ease((i + 1) / REACT_CELLS)
            pose = tuple(tuple(a + (b - a) * e for a, b in zip(pa, pb))
                         for pa, pb in zip(rest, end))
            yield mia("neutral" if i == 0 else state, pose=pose)


def idle_frames(model):
    """Breathe once per loop, blink near the end. Generated, so it truly loops."""
    for i in range(IDLE_CELLS):
        t = i / IDLE_CELLS
        blink = 1.0 if i in (18, 19) else (0.5 if i in (17, 20) else 0.0)
        yield model("neutral", breathe=math.sin(t * math.tau), blink=blink,
                    sway=math.sin(t * math.tau) * 0.5)


def turntable(model, path):
    """Eight yaws of the neutral pose. Rendering one view is how a jaw shelf and
    a hairline that only works head-on both survived three passes."""
    ims = [raster(model("neutral"), RES, yaw=math.radians(a))
           for a in range(0, 360, 45)]
    sheet = Image.new("RGB", (RES[0] * 3 * 4, RES[1] * 3 * 2), (250, 250, 250))
    for i, im in enumerate(ims):
        b = im.resize((im.width * 3, im.height * 3), Image.NEAREST)
        sheet.paste(b, (i % 4 * RES[0] * 3, i // 4 * RES[1] * 3), b)
    sheet.save(path)
    print(f"  {path}")


def main() -> None:
    argv = [a for a in sys.argv[1:] if not a.startswith("--")]
    slug = argv[0] if argv else "mia-ps1"
    model = MODELS[slug]
    out = ROOT / "characters" / slug
    out.mkdir(parents=True, exist_ok=True)
    print(f"{slug} — render {RES[0]}x{RES[1]}, {len(model())} quads")

    if "--views" in sys.argv:
        turntable(model, ROOT / f"{slug}-turntable.png")
        return

    base = raster(model("neutral"), RES)
    fit = fit_from(base)
    for name in PORTRAIT_ORDER:
        im = base if name == "neutral" else raster(model(name), RES)
        save(frame(im, fit), out / f"{name}.png")
        print(f"  {name}.png")

    strip = Image.new("RGBA", (CELL[0] * IDLE_COLS,
                               CELL[1] * -(-IDLE_CELLS // IDLE_COLS)), (0, 0, 0, 0))
    for i, m in enumerate(idle_frames(model)):
        c = cell(frame(raster(m, RES), fit))
        strip.paste(c, (i % IDLE_COLS * CELL[0], i // IDLE_COLS * CELL[1]), c)
    save(strip, out / "idle_strip.png")
    print(f"  idle_strip.png {strip.size} — {IDLE_CELLS} cells")

    n = len(REACT_STATES) * REACT_CELLS
    react = Image.new("RGBA", (CELL[0] * REACT_COLS,
                               CELL[1] * -(-n // REACT_COLS)), (0, 0, 0, 0))
    for i, m in enumerate(react_frames()):
        c = cell(frame(raster(m, RES), fit))
        react.paste(c, (i % REACT_COLS * CELL[0], i // REACT_COLS * CELL[1]), c)
    save(react, out / "react_strip.png")
    ranges = {s: [i * REACT_CELLS, i * REACT_CELLS + REACT_CELLS - 1]
              for i, s in enumerate(REACT_STATES)}
    print(f"  react_strip.png {react.size} — {n} cells\n\ncharacters.json:\n"
          f'      "react": {{ "cells": {n}, "cols": {REACT_COLS}, "fps": {REACT_FPS},\n'
          f'                  "states": {{ '
          + ", ".join(f'"{k}": {v}' for k, v in ranges.items()) + " } }\n")

    # No portrait sheet. Her manifest points at the hand-drawn one instead:
    # games of this era put a low-poly character in the world and a 2D drawn
    # portrait in the dialogue box, and rendering her head into the portrait as
    # well would be the one thing here that none of them did.


if __name__ == "__main__":
    main()
