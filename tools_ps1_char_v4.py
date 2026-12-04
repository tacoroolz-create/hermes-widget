#!/usr/bin/env python3
"""Mia PS1 v4 — natural stance and original hairstyle on measured proportions.

Keeps the long-limbed v3 body, restores Mia's long blue hair, enlarges hands and
boots, lengthens the arms, and staggers the feet into a relaxed standing pose.

This is a preview wrapper around tools_ps1_char.py. It changes proportions,
hair, face placement, poses, boots and hands without touching mia-ps1 assets.

    python3 tools_ps1_char_v4.py mia-ps1-v4 --views
    python3 tools_ps1_char_v4.py mia-ps1-v4
"""
from functools import lru_cache
import math

import tools_ps1_char as base

# Measured front-model proportions: long legs and torso rather than chibi.
base.SKULL = ((17.0, 10.5, 10.8), (6.0, 13.0, 12.2),
              (-3.0, 11.8, 11.0), (-9.0, 9.3, 9.2), (-15.0, 6.8, 7.0))
base.HEAD_SZ = (base.SKULL[1][1] * 2, base.SKULL[0][0] - base.SKULL[-1][0],
                base.SKULL[1][2] * 2)
base.HEAD = (0.0, 158.0, 0.0)
base.HIP, base.KNEE, base.WAIST, base.SHOULDER = 92.0, 34.0, 102.0, 136.0
base.POSES["neutral"] = ((0.18, 0.32), (0.20, 0.38), (-0.10, 0.10), (0.015, -0.06))
base.CAM = (0.0, 90.0, 400.0)  # wider hair + longer body need a wider proof view


@lru_cache(maxsize=None)
def face_v2(state, blink=0):
    """Mia's expressions with separate eyes, lighter brows and a softer jaw."""
    tilt, browy, lid, iris, mouth = base.FACES[state]
    lid = min(1.0, lid + blink)

    def paint(d, W, H):
        d.rectangle((0, 0, W, H), fill=base.HAIR)
        d.rectangle((W * 0.05, H * 0.16, W * 0.95, H), fill=base.SKIN)
        # No opaque horizontal jaw band: the chin shadow lives only at the edge.
        d.rectangle((W * 0.08, H * 0.94, W * 0.92, H), fill=base.SKIN_D + (38,))

        def ell(fx, fy, fw, fh, fill):
            x, y = fx * W, fy * H
            d.ellipse((x - fw * W / 2, y - fh * H / 2,
                       x + fw * W / 2, y + fh * H / 2), fill=fill)

        if state == "flustered":
            for fx in (0.12, 0.88):
                ell(fx, 0.74, 0.22, 0.09, base.BLUSH + (110,))

        eye_w, eye_h = 0.285, 0.245
        for side, fx in ((-1, 0.30), (1, 0.70)):
            open_h = eye_h * max(0.0, 1 - lid)
            if open_h < 0.05:
                x, y = fx * W, 0.615 * H
                d.line((x - eye_w * W / 2, y, x + eye_w * W / 2, y),
                       fill=base.DARK, width=int(1.4 * base.SS))
                continue
            ell(fx, 0.615, eye_w, open_h, base.EYE_W)
            ix, iy = fx + iris[0] * 0.45, 0.615 + iris[1]
            ell(ix, iy, eye_w * 0.52, min(open_h * 0.92, eye_h * 0.86), base.IRIS)
            ell(ix, iy + 0.012, eye_w * 0.35, min(open_h * 0.60, eye_h * 0.52), base.IRIS_D)
            ell(ix, iy, eye_w * 0.21, min(open_h * 0.56, eye_h * 0.50), base.DARK)
            ell(ix - 0.04 * side, iy - 0.034, eye_w * 0.17, eye_h * 0.20, base.EYE_W)
            x, y = fx * W, (0.615 - open_h / 2) * H
            d.line((x - eye_w * W / 2, y, x + eye_w * W / 2, y),
                   fill=base.DARK, width=int(0.85 * base.SS))

        for side, fx in ((-1, 0.30), (1, 0.70)):
            x, y = fx * W, (0.475 - browy) * H
            half, drop = 0.105 * W, tilt * 0.105 * W * 1.4
            d.line((x - half, y + drop * side, x + half, y - drop * side),
                   fill=base.HAIR_D, width=int(0.85 * base.SS))

        x, y = 0.5 * W, 0.78 * H
        d.line((x, y, x + 0.4 * base.SS, y + 0.9 * base.SS),
               fill=base.SKIN_D, width=int(0.9 * base.SS))
        mx, my = 0.5 * W, 0.865 * H
        w, h = 0.075 * W, 0.045 * H
        if mouth == "open":
            d.ellipse((mx - w * 0.7, my - h * 1.5, mx + w * 0.7, my + h * 1.7), fill=base.DARK)
        elif mouth == "grin":
            d.chord((mx - w * 1.5, my - h * 2.2, mx + w * 1.5, my + h * 2.4), 0, 180,
                    fill=base.DARK)
        elif mouth == "smile":
            d.arc((mx - w * 1.5, my - h * 2.0, mx + w * 1.5, my + h * 1.5), 20, 160,
                  fill=base.MOUTH, width=int(1.2 * base.SS))
        elif mouth == "frown":
            d.arc((mx - w * 1.3, my - h * 0.5, mx + w * 1.3, my + h * 2.7), 200, 340,
                  fill=base.MOUTH, width=int(1.2 * base.SS))
        elif mouth == "wave":
            d.arc((mx - w * 1.2, my - h, mx + w * 0.1, my + h), 200, 340,
                  fill=base.MOUTH, width=int(1.1 * base.SS))
            d.arc((mx - w * 0.1, my - h * 2, mx + w * 1.2, my), 20, 160,
                  fill=base.MOUTH, width=int(1.1 * base.SS))
        else:
            ww = w * (0.6 if mouth == "small" else 1.0)
            d.line((mx - ww, my, mx + ww, my), fill=base.MOUTH, width=int(1.1 * base.SS))

    return base.painted(base.TEX, paint)


def hair_v2(head, hrx, hry):
    """Large deliberate clumps and shoulder-length side locks, not a cape."""
    tx = base.kit()["hair"]
    out = []

    def at(p):
        return tuple(a + b for a, b in zip(base.rot(p, rx=hrx, ry=hry), head))

    def curve(x, dy, out_by):
        w, d = base.skull_width(dy), base.skull_depth(dy) + out_by
        return at((x, dy, d - 2.0 * (x / max(w, 1e-6)) ** 2))

    scalp = base.blob((0, 4.0, -1.8), (17.8, 19.0, 17.0), base.HAIR, seg=10, ring=6,
                      carve=lambda q: q[1] < 12.0 and q[2] > base.skull_depth(q[1]) - 1.2
                      and abs(q[0]) < base.skull_width(q[1]) - 0.8)
    out += [([at(q) for q in quad], col) for quad, col in scalp]

    # Five broad, stepped fringe locks. The off-centre long lock is the Tron cue.
    edge = [-12.0, -7.5, -2.5, 2.0, 7.0, 12.0]
    drops = [2.5, 0.4, 1.3, -0.2, 3.2]
    for i in range(5):
        x0, x1 = edge[i], edge[i + 1]
        yb = 6.5 - drops[i]
        out += base.plate([curve(x0, 17.1, 1.8), curve(x1, 17.1, 1.8),
                           curve(x1, yb, 2.8), curve(x0, yb + (1.2 if i == 3 else 0), 2.8)],
                          base.Decal(tx, ((0.1, 0.04), (0.9, 0.04), (0.9, 0.46), (0.1, 0.46))))

    for side in (-1, 1):
        out += base.plate([at((side * 13.35, 17.0, 11.5)),
                           at((side * 13.35, 17.0, -9.0)),
                           at((side * 13.35, -10.0, -9.0)),
                           at((side * 13.35, -10.0, 11.5))], base.HAIR)
        # Tron's defining silhouette: broad triangular temple wings, roughly
        # three head-widths across, not downward shoulder-length bob locks.
        wing = [at((side * 9.5, 10.0, -1.0)),
                at((side * 45.0, 12.0, -4.0)),
                at((side * 35.0, 1.0, -5.0)),
                at((side * 11.0, -10.0, -2.0))]
        out += base.plate(wing, base.Decal(tx, ((0.12, 0.08), (0.92, 0.08),
                                               (0.88, 0.82), (0.12, 0.82))))
        # A darker lower facet gives the plate thickness without round geometry.
        out += base.plate([wing[3], wing[2], at((side * 35.0, 1.0, -6.5)),
                           at((side * 11.0, -10.0, -3.5))], base.HAIR_D)
    # Short nape clumps stay behind the jaw; long back hair would erase the
    # source model's wide, horizontal silhouette.
    for x, length, z in ((-6.0, 21.0, -8.0), (0.0, 24.0, -9.0), (6.0, 21.0, -8.0)):
        back, _ = base.prism(at((x, 12.0, z)), length, 7.2, 4.0,
                             tx, seg=6, sq=0.70, rx=hrx, cap=True)
        out += back
    return out


def mia_v2(state="neutral", breathe=0.0, blink=0.0, sway=0.0, pose=None):
    (az_l, az_r), (fx_l, fx_r), (fz_l, fz_r), (hrx, hry) = pose or base.POSES[state]
    az_l, az_r = az_l + sway * 0.035, az_r - sway * 0.02
    lift = breathe * 0.45
    t = base.kit()
    m = []

    for side in (-1, 1):
        # One leg carries the weight slightly behind; the other relaxes forward.
        # Both knees track outward instead of collapsing back to the centreline.
        hip = (side * (9.5 if side < 0 else 10.5), base.HIP, -2.0 if side < 0 else 3.0)
        thigh, knee = base.prism(hip, base.HIP - base.KNEE, 5.8, 5.4,
                                 base.SKIN, seg=6, rz=side * 0.035)
        m += thigh
        m += base.blob(knee, (5.5, 5.0, 5.5), base.SKIN, seg=5, ring=3)
        boot, ankle = base.prism((knee[0], base.KNEE - 1, knee[2]), base.KNEE - 9,
                                 6.5, 5.5, t["boot"], seg=6, rz=side * 0.015)
        m += boot
        m += base.prism((knee[0], 9.0, knee[2]), 9.0, 7.0, 6.8,
                        t["boot"], seg=6, vspan=(0.86, 1.0))[0]
        # Restored visual mass with an unmistakable gap between staggered feet.
        m += base.box((knee[0], 3.6, knee[2] + 5.8), (14.0, 7.2, 15.0), base.WHITE)
        m += base.box((knee[0], 1.0, knee[2] + 6.1), (14.4, 1.8, 15.4), base.WHITE_D)

    m += base.prism((0, base.SHOULDER + 11 + lift, 0), 11, 5.4, 6.2,
                    base.SKIN, seg=6)[0]
    body, waist = base.prism((0, base.SHOULDER + 7 + lift, 0),
                             base.SHOULDER + 7 - base.WAIST + 2,
                             10.0, 9.2, t["bodice"], seg=8, sq=0.88 + breathe * 0.025)
    skirt, hem = base.prism((0, base.WAIST + lift, 0), 20, 11.0, 17.0,
                            t["skirt"], seg=10, sq=0.96, cap=True)
    m += body + skirt

    for side, az, fx, fz in ((-1, az_l, fx_l, fz_l), (1, az_r, fx_r, fz_r)):
        sh = (side * 12.0, base.SHOULDER + lift, 0.8)
        m += base.blob(sh, (7.0, 6.4, 6.8), base.WHITE, seg=6, ring=3)
        upper, elbow = base.prism(sh, 22, 6.3, 5.2, t["sleeve"], seg=6,
                                  rz=side * az, vspan=(0.0, 0.5))
        m += upper
        m += base.blob(elbow, (4.8, 4.4, 4.8), base.WHITE, seg=5, ring=3)
        fore, wrist = base.prism(elbow, 20, 5.3, 4.6, t["sleeve"], seg=6,
                                 rx=-fx, rz=side * (az + fz), vspan=(0.5, 1.0))
        m += fore
        # Restore generous mitten volume at the longer body's visual scale.
        m += base.blob(wrist, (7.4, 7.0, 6.0), base.SKIN, seg=6, ring=4)
        m += base.blob((wrist[0] + side * 4.8, wrist[1] + 0.4, wrist[2] + 1.0),
                       (3.0, 3.3, 3.0), base.SKIN, seg=5, ring=3)

    head = (base.HEAD[0], base.HEAD[1] + lift, base.HEAD[2])
    m += base.head_mesh(head, face_v2(state, round(blink, 2)), rx=hrx, ry=hry)
    m += base.hair(head, hrx, hry)  # preserve Mia's original long hairstyle
    return m


base.mia = mia_v2  # reaction frames call the module-global model
base.MODELS["mia-ps1-v4"] = mia_v2

if __name__ == "__main__":
    base.main()
