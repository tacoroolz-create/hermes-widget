#!/usr/bin/env python3
"""Hermes Widget — Linux native shell (GTK3).

This file replaces main.swift, SpriteWindow.swift, BubbleWindow.swift,
ChatWindow.swift, Sprite.swift, ProxyProcess.swift and Support.swift.

Sprite window (PLAN §2.7, §2.8): borderless transparent always-on-top
Cairo-drawn sprite with idle animation, reactions, glow, drag-to-move.
Chat window (PLAN §2.2, §2.3, §5): WebKit2.WebView hosting the existing
web UI at http://127.0.0.1:<port>/?widget=1, with the sprite message
bridge, error injection, and host→page JS calls.
Proxy process: launches serve.py on a free port with the env vars from
ProxyProcess.swift:33.
Push client: holds GET /api/push open with a urllib SSE reader on a
thread, reconnecting after 2s on drop.

Standalone: python3 linux/hermes.py  shows the sprite + chat.
"""

import json
import math
import os
import socket
import subprocess
import sys
import threading
import time
import urllib.request

# Allow importing sibling modules (voice.py, commands.py) when run directly.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import cairo
import gi

gi.require_version("Gtk", "3.0")
from gi.repository import Gtk, Gdk, GLib

# ── Constants ported from Sprite.swift ───────────────────────────────────────

# The CSS box the artwork was authored and measured against (style.css
# #body-sprite).  Everything is expressed in this box then multiplied by scale.
DESIGN_W, DESIGN_H = 256, 384

# The top of her head, up from the box's bottom edge (§4.2: neutral top is
# 112.3 of 384).  The speech bubble's tail points here.
HEAD_FROM_BOTTOM = 384 - 112  # 272

# The eight expressions app.js can emit.  Note the two deliberate name
# mismatches: blush is drawn by flustered.png, annoyed by angry.png.
EXPR_FILE = {
    "neutral":   "idle_strip",
    "happy":     "happy",
    "excited":   "excited",
    "sad":       "sad",
    "surprised": "surprised",
    "thinking":  "thinking",
    "blush":     "flustered",
    "annoyed":   "angry",
}

# Default 4-cell idle timeline (hermesIdle keyframe).  cells[i] is held during
# the span bracketed by fractions[i] and fractions[i+1].  8s cycle.
IDLE_4_CELLS   = [0, 1, 0, 2, 1, 3, 0, 1, 0]
IDLE_4_FRACS   = [0, .325, .34, .525, .625, .64, .7375, .95, .965, 1.0]
IDLE_SECONDS   = 8   # default; overridden by characters.json idle.seconds

# Glow pulse (lensGlow keyframe): opacity 0.35→1.0, scale 0.9→1.15, 1.7s each
# way, ease-in-out.
GLOW_HALF_SEC  = 1.7

# ── Config ───────────────────────────────────────────────────────────────────

CONFIG_DIR  = os.path.expanduser("~/.config/hermes")
CONFIG_PATH = os.path.join(CONFIG_DIR, "config.json")
_HERE       = os.path.dirname(os.path.abspath(__file__))
# Where the web assets sit relative to this file differs between the two layouts
# this script runs from: a checkout has hermes.py in linux/ with the assets one
# level up, and install.sh copies it in beside them. Probe rather than assume —
# assuming the checkout layout finds no artwork and no character manifest once
# installed, which is the side nobody is watching a terminal on.
_APP_DIR    = _HERE if os.path.exists(os.path.join(_HERE, "characters.json")) \
              else os.path.dirname(_HERE)

def _load_config():
    """Read ~/.config/hermes/config.json, or defaults if absent."""
    defaults = {
        "spriteScale": 0.75,
        "spriteOrigin": None,        # [x, y] or None → reset
        "character": "hermes",
    }
    try:
        with open(CONFIG_PATH) as f:
            defaults.update(json.load(f))
    except (OSError, ValueError):
        pass
    return defaults

def _save_config(cfg):
    os.makedirs(CONFIG_DIR, exist_ok=True)
    tmp = CONFIG_PATH + ".tmp"
    with open(tmp, "w") as f:
        json.dump(cfg, f, indent=2)
    os.replace(tmp, CONFIG_PATH)

# ── Character manifest ───────────────────────────────────────────────────────

def _load_characters():
    """Load characters.json from the repo root."""
    for cand in (
        os.path.join(_APP_DIR, "characters.json"),
        os.path.join(_APP_DIR, "web", "characters.json"),
    ):
        if os.path.exists(cand):
            try:
                with open(cand) as f:
                    return json.load(f)
            except (OSError, ValueError):
                pass
    return {}

def _char_dir(manifest, char_name):
    """Resolve the directory holding a character's 8 PNGs + idle_strip."""
    chars = manifest.get("characters", {})
    info  = chars.get(char_name, chars.get(manifest.get("default", "hermes"), {}))
    d     = info.get("dir", "body_sprites")
    # Built-in character: dir is relative to repo root.
    # User characters: dir is relative to repo root / characters/ — but the
    # manifest stores "characters/vera" already, so just resolve both ways.
    for base in (_APP_DIR, os.path.join(_APP_DIR, "web")):
        p = os.path.join(base, d)
        if os.path.isdir(p):
            return p
    return os.path.join(_APP_DIR, d)

def _char_idle(manifest, char_name):
    """Return the character's `idle` manifest block, defaults filled in."""
    chars = manifest.get("characters", {})
    info  = chars.get(char_name, {})
    idle  = dict(info.get("idle", {}))
    idle.setdefault("cells", 4)
    idle.setdefault("anim", "hermesIdle")
    idle.setdefault("seconds", 8.0)
    idle.setdefault("fps", 12.0)
    # A strip too wide to be one texture wraps into rows; without `cols` they
    # are all one row, which is every character but vera.
    idle.setdefault("cols", idle["cells"])
    return idle

def _char_glow(manifest, char_name):
    """Return (x, y, size, (r,g,b)) or None."""
    chars = manifest.get("characters", {})
    info  = chars.get(char_name, {})
    g     = info.get("glow")
    if not g:
        return None
    try:
        rgb = [float(v) for v in g["color"].split(",")]
        return (float(g["x"]), float(g["y"]), float(g["size"]), rgb)
    except (KeyError, ValueError):
        return None

# ── Sprite image cache ───────────────────────────────────────────────────────

class SpriteArt:
    """Loads and caches PNG surfaces for one character.

    A surface is a cairo.ImageSurface in design-box pixels.  The idle strip is
    loaded as a single wide surface and sliced by setting the source rectangle
    in the draw call.
    """

    def __init__(self, directory, idle_cells):
        self.dir = directory
        self.idle_cells = idle_cells
        self._cache = {}   # filename → cairo.ImageSurface

    def _load(self, name):
        if name in self._cache:
            return self._cache[name]
        path = os.path.join(self.dir, name + ".png")
        if not os.path.exists(path):
            return None
        try:
            surf = cairo.ImageSurface.create_from_png(path)
        except Exception:
            return None
        self._cache[name] = surf
        return surf

    def expression_surface(self, expression):
        """Return (surface, n_cells) for the given expression.

        n_cells is 1 for single-image expressions, N for the idle strip.
        """
        fname = EXPR_FILE.get(expression, "idle_strip")
        surf  = self._load(fname)
        if surf is None:
            # Fallback to idle if the requested PNG is missing.
            surf = self._load("idle_strip")
            return (surf, self.idle_cells) if surf else (None, 1)
        if fname == "idle_strip":
            return surf, self.idle_cells
        return surf, 1

# ── Idle animation driver ────────────────────────────────────────────────────

class IdleTimeline:
    """Computes which idle cell to show at a given elapsed time.

    For the default 4-cell hermesIdle: a fixed sequence of cells at fixed
    fractions over `seconds`.  For a strip with `play`: the ping-pong —
    tools_build_video_idle.timeline(), which Sprite.swift also mirrors.  For any
    other strip: cells 0..N-1 played in order at `fps`, cycle length `seconds`.
    """

    def __init__(self, idle):
        cells        = int(idle["cells"])
        anim         = idle["anim"]
        seconds      = float(idle["seconds"])
        fps          = float(idle["fps"])
        self.seconds = seconds
        self.fps     = fps
        self.cols    = int(idle["cols"])
        self.rows    = -(-cells // self.cols)
        if "play" in idle:
            # She plays the gesture out, holds at the far end blinking from a
            # second short range — every range walked both ways — and plays it
            # backwards.  A clip that does not end where it began cannot loop
            # any other way.
            frame = 1.0 / fps
            first, last = idle["play"]
            shut, open_ = idle["blink"]
            steps = [(c, frame) for c in range(first, last + 1)]
            for _ in range(int(idle.get("blinks", 1))):
                steps.append((last, float(idle.get("hold", 3))))
                steps += [(c, frame) for c in range(shut, open_ + 1)]
                steps += [(c, frame) for c in range(open_ - 1, shut - 1, -1)]
            steps += [(c, frame) for c in range(last, first - 1, -1)]
            motion = sum(d for _, d in steps)
            self.seconds = seconds = max(seconds, motion)
            steps = [(first, seconds - motion)] + steps
            self.n_cells = cells
            self.seq     = [c for c, _ in steps]
            self.fracs   = [0.0]
            for _, d in steps:
                self.fracs.append(self.fracs[-1] + d / seconds)
            self.fracs[-1] = 1.0
        elif anim == "hermesIdle" and cells == 4:
            self.seq     = IDLE_4_CELLS
            self.fracs   = IDLE_4_FRACS
            self.n_cells = 4
        else:
            n = max(cells, 1)
            self.n_cells = n
            self.seq     = list(range(n))
            # Derived keyframes: cell 0 holds, then each subsequent cell at
            # the rate it was sampled.  Mirrors Sprite.swift:170-180.
            step = min(1.0 / (fps * seconds), 1.0 / n)
            times = [0.0]
            for i in range(1, n):
                times.append(1.0 - step * (n - i))
            times.append(1.0)
            self.fracs = times

    def cell_at(self, elapsed):
        """Return the cell index for elapsed seconds into the cycle."""
        if self.seconds <= 0:
            return 0
        t = (elapsed % self.seconds) / self.seconds
        # Find the bracket: fracs[i] <= t < fracs[i+1] → seq[i]
        for i in range(len(self.seq)):
            if t < self.fracs[i + 1]:
                return self.seq[i]
        return self.seq[-1]

# ── Reaction animations (one-shot, on expression change) ─────────────────────
#
# Ported from Sprite.swift:223 (reaction(_:)).  Each reaction is a list of
# frames at normalized times [0..1].  In the Swift these drive a CALayer
# transform; here we compute a cairo transform matrix at draw time.
#
# Frame: (t, x, y, sx, sy, deg)  — x/y in design-box px, deg clockwise.

REACTIONS = {
    "happy": {   # bodyBounce
        "duration": 0.5,
        "frames": [
            (0,   0,  0,  1,    1),
            (0.3, 0, 20,  1,    1),
            (0.5, 0,  0,  1,    1),
            (0.7, 0, 12,  1,    1),
            (1,   0,  0,  1,    1),
        ],
    },
    "sad": {     # bodyTremble
        "duration": 0.4,
        "frames": [
            (0,    0, -2, 1, 1,  0),
            (0.25, 0, -3, 1, 1,  0.5),
            (0.75, 0, -3, 1, 1, -0.5),
            (1,    0, -2, 1, 1,  0),
        ],
    },
    "surprised": {  # bodyRecoil
        "duration": 0.5,
        "frames": [
            (0,    0,  0, 1,    1),
            (0.15, 0, 12, 1.08, 0.92),
            (0.30, 0,  0, 1,    1),
            (1,    0,  0, 1,    1),
        ],
    },
    "annoyed": {  # bodyShake
        "duration": 0.4,
        "frames": [
            (0,   0,  0, 1, 1,  0),
            (0.2, -2, 0, 1, 1,  1),
            (0.4,  2, 0, 1, 1, -1),
            (0.6, -2, 0, 1, 1,  1),
            (0.8,  2, 0, 1, 1, -1),
            (1,    0, 0, 1, 1,  0),
        ],
    },
    "excited": {  # bodyJump
        "duration": 0.45,
        "frames": [
            (0,    0,  0, 1,    1),
            (0.25, 0, 32, 1.03, 1.03),
            (0.5,  0,  0, 1,    0.97),
            (0.75, 0, 24, 1.03, 1.03),
            (1,    0,  0, 1,    1),
        ],
    },
    "blush": {  # bodyWobble
        "duration": 0.3,
        "frames": [
            (0,    0, 0, 1,    1,    0),
            (0.25, 0, 1, 0.97, 0.97,  1.5),
            (0.75, 0, 1, 0.97, 0.97, -1.5),
            (1,    0, 0, 1,    1,    0),
        ],
    },
}

def _reaction_transform(frames, t, scale):
    """Interpolate a cairo matrix for the reaction at normalized time t."""
    # Find the bracket.
    if t <= frames[0][0]:
        f0 = f1 = frames[0]
    elif t >= frames[-1][0]:
        f0 = f1 = frames[-1]
    else:
        for i in range(len(frames) - 1):
            if frames[i][0] <= t <= frames[i + 1][0]:
                f0, f1 = frames[i], frames[i + 1]
                break
        else:
            f0 = f1 = frames[-1]
    # Local ease: linear interpolation within the bracket.
    span = f1[0] - f0[0]
    if span <= 0:
        u = 0.0
    else:
        # ease-in-out (smoothstep) for the whole reaction
        u = (t - f0[0]) / span
        u = u * u * (3 - 2 * u)
    # Interpolate x, y, sx, sy, deg.
    def lerp(a, b):
        return a + (b - a) * u
    vals0 = f0[1:] if len(f0) == 7 else (f0[1], f0[2], f0[3], f0[4], 0.0)
    vals1 = f1[1:] if len(f1) == 7 else (f1[1], f1[2], f1[3], f1[4], 0.0)
    x   = lerp(vals0[0], vals1[0]) * scale
    y   = lerp(vals0[1], vals1[1]) * scale
    sx  = lerp(vals0[2], vals1[2])
    sy  = lerp(vals0[3], vals1[3])
    deg = lerp(vals0[4], vals1[4])
    return (x, -y, sx, sy, deg)  # flip y: CSS y-down → cairo y-down


# ── Sprite window ────────────────────────────────────────────────────────────

class SpriteWindow:
    """The always-on-screen sprite: a borderless, transparent, floating window.

    Built per PLAN §2.7 + §2.8.  Cairo draw of shadow ellipse + current
    expression cell.  Left-drag moves the window (saves position); left-click
    without drag fires on_click; right-click pops the context menu.
    """

    def __init__(self, config, manifest, art, idle, glow):
        self.config    = config
        self.manifest  = manifest
        self.art       = art
        self.idle      = idle
        self.glow      = glow
        self.scale     = float(config.get("spriteScale", 0.75))
        self.expression = "neutral"
        self.on_click   = None     # callback for click-without-drag
        self.context_menu = None   # Gtk.Menu or None

        # Reaction state
        self._react_start   = 0.0  # epoch when current reaction began
        self._react_active  = False
        self._react_dur     = 0.0
        self._react_frames  = None

        # Drag state
        self._drag_start    = None  # (root_x, root_y, win_x, win_y)
        self._dragged       = False

        # Animation
        self._anim_start    = time.monotonic()
        self._tick_id       = None

        # Build the window (PLAN §2.8 recipe)
        win = Gtk.Window(type=Gtk.WindowType.POPUP)
        win.set_decorated(False)
        win.set_app_paintable(True)
        screen = win.get_screen()
        visual = screen.get_rgba_visual()
        if visual:
            win.set_visual(visual)
        win.set_keep_above(True)
        win.set_skip_taskbar_hint(True)
        win.set_skip_pager_hint(True)
        win.stick()
        win.connect("draw", self._on_draw)
        win.connect("button-press-event",   self._on_button_press)
        win.connect("motion-notify-event",  self._on_motion)
        win.connect("button-release-event", self._on_button_release)
        win.add_events(Gdk.EventMask.BUTTON_PRESS_MASK |
                       Gdk.EventMask.BUTTON_RELEASE_MASK |
                       Gdk.EventMask.BUTTON_MOTION_MASK |
                       Gdk.EventMask.POINTER_MOTION_MASK)
        self.window = win
        self._resize()
        self._restore_position()
        self.set_expression("neutral")
        self._start_tick()

    # ── Geometry ─────────────────────────────────────────────────────────────

    @property
    def win_w(self):
        return int(DESIGN_W * self.scale)

    @property
    def win_h(self):
        return int(DESIGN_H * self.scale)

    def head_anchor(self):
        """Screen coords of the top of her head — the bubble anchor."""
        x, y = self.window.get_position()
        return (x + self.win_w // 2, y + self.win_h - int(HEAD_FROM_BOTTOM * self.scale))

    def _resize(self):
        """Resize, growing from the feet (bottom), not the top-left."""
        w, h = self.win_w, self.win_h
        # Keep the current bottom edge stable.
        old_alloc = self.window.get_allocation()
        old_x, old_y = self.window.get_position()
        old_h = old_alloc.height
        new_y = old_y + old_h - h  # bottom stays
        self.window.resize(w, h)
        if old_h > 0:
            self.window.move(old_x, new_y)

    def _restore_position(self):
        origin = self.config.get("spriteOrigin")
        if origin and len(origin) == 2:
            self.window.move(int(origin[0]), int(origin[1]))
            self._clamp_to_screen()
        else:
            self._reset_position()

    def _reset_position(self):
        """Bottom-right of the primary monitor, a comfortable margin in."""
        screen = Gdk.Screen.get_default()
        mon = screen.get_primary_monitor()
        geom = screen.get_monitor_geometry(mon)
        x = geom.x + geom.width - self.win_w - 40
        y = geom.y + geom.height - self.win_h - 20
        self.window.move(x, y)
        self._save_position()

    def _save_position(self):
        x, y = self.window.get_position()
        self.config["spriteOrigin"] = [x, y]
        _save_config(self.config)

    def _clamp_to_screen(self):
        """Keep her reachable — don't strand her off-monitor."""
        x, y = self.window.get_position()
        w, h = self.win_w, self.win_h
        screen = Gdk.Screen.get_default()
        mon = screen.get_monitor_at_point(x + w // 2, y + h // 2)
        geom = screen.get_monitor_geometry(mon)
        nx = min(max(x, geom.x - w // 3), geom.x + geom.width - w * 2 // 3)
        ny = min(max(y, geom.y), geom.y + geom.height - h)
        if nx != x or ny != y:
            self.window.move(nx, ny)

    def set_scale(self, scale):
        self.scale = float(scale)
        self.config["spriteScale"] = scale
        _save_config(self.config)
        self._resize()
        self._clamp_to_screen()
        self.window.queue_draw()

    def set_visible(self, visible):
        if visible:
            self.window.show_all()
        else:
            self.window.hide()

    @property
    def visible(self):
        return self.window.get_visible()

    # ── Expression ────────────────────────────────────────────────────────────

    def set_expression(self, expression):
        if expression not in EXPR_FILE:
            expression = "neutral"
        changed = expression != self.expression
        self.expression = expression

        if changed and expression != "neutral" and expression in REACTIONS:
            r = REACTIONS[expression]
            self._react_active  = True
            self._react_start   = time.monotonic()
            self._react_dur     = r["duration"]
            self._react_frames  = r["frames"]
        else:
            self._react_active = False

        self.window.queue_draw()

    def refresh(self):
        """Redraw — call after character artwork changes."""
        self.window.queue_draw()

    def use_character(self, char_name):
        """Switch to a different character's artwork."""
        d       = _char_dir(self.manifest, char_name)
        conf      = _char_idle(self.manifest, char_name)
        self.art  = SpriteArt(d, conf["cells"])
        self.idle = IdleTimeline(conf)
        self.glow = _char_glow(self.manifest, char_name)
        self.refresh()

    # ── Animation tick ────────────────────────────────────────────────────────

    def _start_tick(self):
        if self._tick_id is None:
            # 30 fps redraw — the idle cycle is 8s, 30fps is smooth enough and
            # cheap on cairo.  Reactions are ≤0.5s so they need at least ~20fps.
            self._tick_id = GLib.timeout_add(33, self._tick)

    def _stop_tick(self):
        if self._tick_id is not None:
            GLib.source_remove(self._tick_id)
            self._tick_id = None

    def _tick(self):
        self.window.queue_draw()
        return True  # keep going

    # ── Draw (PLAN §2.8) ──────────────────────────────────────────────────────

    def _on_draw(self, widget, cr):
        # Step 1: clear the surface to fully transparent.  Without this the
        # window keeps the previous frame's pixels (PLAN §2.8).
        cr.set_operator(cairo.OPERATOR_SOURCE)
        cr.set_source_rgba(0, 0, 0, 0)
        cr.paint()

        scale = self.scale
        w, h  = self.win_w, self.win_h
        now   = time.monotonic()

        # ── Reaction transform ────────────────────────────────────────────────
        rx, ry, rsx, rsy, rdeg = 0, 0, 1, 1, 0
        if self._react_active and self._react_frames:
            elapsed = now - self._react_start
            if elapsed >= self._react_dur:
                self._react_active = False
            else:
                t = elapsed / self._react_dur
                rx, ry, rsx, rsy, rdeg = _reaction_transform(
                    self._react_frames, t, scale)

        # ── Body sprite ───────────────────────────────────────────────────────
        surf, n_cells = self.art.expression_surface(self.expression)
        if surf is not None:
            sw_px = surf.get_width()
            sh_px = surf.get_height()

            # Source rectangle: the idle strip's cell i, in reading order across
            # `cols` and down `rows` — one row for every character but the one
            # whose strip was too wide to be a single texture.  For single
            # images, the whole surface.
            src_y = 0
            src_h = sh_px
            if n_cells > 1 and self.expression == "neutral":
                cell  = self.idle.cell_at(now - self._anim_start)
                cols  = self.idle.cols
                src_w = sw_px / cols
                src_h = sh_px / self.idle.rows
                src_x = (cell % cols) * src_w
                src_y = (cell // cols) * src_h
            else:
                src_x = 0
                src_w = sw_px

            # Destination: the design box scaled, with resizeAspect (contain).
            # One cell is 296×444, the same 2:3 as the design box, so a cell
            # and a whole-frame PNG both scale to fit the window the same way.
            box_w = DESIGN_W * scale
            box_h = DESIGN_H * scale
            # resizeAspect: scale to fit, centered horizontally, anchored at
            # bottom (transform-origin: center bottom in CSS).
            src_aspect = src_w / src_h
            box_aspect = box_w / box_h
            if src_aspect > box_aspect:
                # Source is wider → fit width
                draw_w = box_w
                draw_h = box_w / src_aspect
            else:
                draw_h = box_h
                draw_w = box_h * src_aspect
            # Center horizontally, bottom-aligned.
            dx = (w - draw_w) / 2 + rx
            dy = h - draw_h + ry   # bottom of box

            cr.save()
            # Apply reaction transform about the bottom-center anchor.
            cr.translate(w / 2 + rx, h + ry)
            cr.rotate(math.radians(rdeg))
            cr.scale(rsx, rsy)
            cr.translate(-(w / 2), -h)
            cr.translate(dx - w / 2, dy - h + draw_h)

            # Nearest-neighbor filtering for pixel art (image-rendering: pixelated).
            # cairo doesn't have a simple nearest-neighbor toggle for
            # ImageSurface sources, but the default CAIRO_FILTER_GOOD does
            # bilinear.  For pixel art we want FAST (nearest) at integer scales.
            cr.set_source_surface(surf, 0, 0)
            pattern = cr.get_source()
            pattern.set_filter(cairo.FILTER_NEAREST)
            pattern.set_matrix(cairo.Matrix(
                draw_w / src_w, 0,
                0, draw_h / src_h,
                -src_x * draw_w / src_w, -src_y * draw_h / src_h))
            cr.paint()
            cr.restore()

        # ── Glow (optional) ───────────────────────────────────────────────────
        if self.glow is not None:
            gx, gy, gsize, grgb = self.glow
            # Design-box px → window px.  y is measured from the top in CSS,
            # so flip: window_y = (DESIGN_H - gy) * scale.
            cx = gx * scale
            cy = (DESIGN_H - gy) * scale
            # Pulse: opacity 0.35→1.0, scale 0.9→1.15, 1.7s each way, ease-in-out.
            pulse_t = (now % (GLOW_HALF_SEC * 2)) / GLOW_HALF_SEC
            if pulse_t <= 1.0:
                u = pulse_t
            else:
                u = 2.0 - pulse_t
            u = u * u * (3 - 2 * u)  # smoothstep
            g_opacity = 0.35 + (1.0 - 0.35) * u
            g_scale   = 0.9  + (1.15 - 0.9) * u
            r  = gsize * scale * g_scale / 2
            cr.save()
            pat = cairo.RadialGradient(cx, cy, 0, cx, cy, r)
            r_c, g_c, b_c = [v / 255 for v in grgb]
            pat.add_color_stop_rgba(0,    r_c, g_c, b_c, 0.85 * g_opacity)
            pat.add_color_stop_rgba(0.35, r_c, g_c, b_c, 0.35 * g_opacity)
            pat.add_color_stop_rgba(0.7,  r_c, g_c, b_c, 0)
            cr.set_source(pat)
            cr.set_operator(cairo.OPERATOR_SCREEN)  # mix-blend-mode: screen
            cr.arc(cx, cy, r, 0, 2 * math.pi)
            cr.fill()
            cr.restore()

        return False  # don't propagate

    # ── Mouse interaction ─────────────────────────────────────────────────────

    def _on_button_press(self, widget, event):
        if event.button == 1:
            # Left button: start a potential drag.  Record root position +
            # window position so we can detect drag-vs-click.
            win_x, win_y = self.window.get_position()
            self._drag_start = (event.x_root, event.y_root, win_x, win_y)
            self._dragged = False
        elif event.button == 3:
            # Right button: pop the context menu.
            if self.context_menu:
                self.context_menu.popup_at_pointer(event)
        return True

    def _on_motion(self, widget, event):
        if self._drag_start is None:
            return False
        sx, sy, wx, wy = self._drag_start
        dx = event.x_root - sx
        dy = event.y_root - sy
        if not self._dragged and (abs(dx) > 3 or abs(dy) > 3):
            self._dragged = True
        if self._dragged:
            self.window.move(int(wx + dx), int(wy + dy))
        return True

    def _on_button_release(self, widget, event):
        if event.button == 1:
            if self._dragged:
                self._save_position()
            else:
                # Click without drag → open chat (callback).
                if self.on_click:
                    self.on_click()
            self._drag_start = None
            self._dragged = False
        return True


# ── Proxy process (PLAN §5 step 3, port of ProxyProcess.swift) ──────────────

def _free_port():
    """Ask the kernel for an unused loopback port.

    Not the default 8766: the user's own ``python3 serve.py`` may well be
    running, and it serves the *other* checkout's files — sharing it would
    silently load a page with no widget mode in it.  (ProxyProcess.swift:118)
    """
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]
    except OSError:
        return 8767
    finally:
        s.close()


class ProxyProcess:
    """Runs the bundled ``serve.py`` as a child process.

    Mirrors ``ProxyProcess.swift``.  serve.py exits when
    ``HERMES_SKIN_PARENT_PID`` does, so a crash here cannot leave an orphaned
    server holding a port and a Hermes API key.
    """

    def __init__(self, config):
        self.port = _free_port()
        self.config = config
        self.process = None

        # Find serve.py — it lives in the repo root (one level up from linux/).
        script = os.path.join(_APP_DIR, "serve.py")
        if not os.path.exists(script):
            raise FileNotFoundError(f"serve.py not found at {script}")

        # Find python3.
        python = self._find_python()
        if python is None:
            raise FileNotFoundError("python3 not found")

        env = dict(os.environ)
        env["HERMES_SKIN_PORT"]      = str(self.port)
        env["HERMES_SKIN_HOST"]      = "127.0.0.1"
        env["HERMES_SKIN_PARENT_PID"] = str(os.getpid())
        # Which agent answers, remembered from last launch.
        env["HERMES_BACKEND"] = config.get("backend", "hermes")
        # Which Hermes profile answers, if one is saved.
        profile = config.get("profile", "")
        if profile:
            env["HERMES_PROFILE"] = profile
        # Folder the agent may work in.  Unset → serve.py picks home.
        cwd = config.get("claudeCwd", "")
        if cwd:
            env["HERMES_CLAUDE_CWD"] = cwd
        # Characters the user added live outside the bundle.
        env["HERMES_USER_DATA"] = config.get(
            "userData",
            os.path.expanduser("~/.local/share/hermes"),
        )

        self.process = subprocess.Popen(
            [python, script],
            env=env,
            cwd=_APP_DIR,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

    @property
    def url(self):
        return f"http://127.0.0.1:{self.port}/?widget=1"

    @property
    def push_url(self):
        return f"http://127.0.0.1:{self.port}/api/push"

    def stop(self):
        if self.process and self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.process.kill()

    @staticmethod
    def _find_python():
        """Find a python3 executable, checking common paths first."""
        for cand in ("/usr/bin/python3", "/usr/local/bin/python3"):
            if os.path.isfile(cand) and os.access(cand, os.X_OK):
                return cand
        # Fall back to PATH.
        import shutil
        return shutil.which("python3")


# ── Push client (PLAN §5 step 4, port of PushClient.swift) ───────────────────

class PushClient:
    """Holds ``GET /api/push`` open from the host process.

    The web page is perfectly capable of an EventSource, and in browser mode
    it uses one.  It cannot be trusted with it here: WebKit suspends a page
    whose window has never been on screen, so an idle hidden chat window is
    asleep exactly when a proactive message would need it listening.  A
    process doing active work stays awake, which is why a *reply* landing
    while the chat is hidden still comes from the page over the sprite
    bridge.  Only the unprompted case needs a listener that never sleeps,
    and this is it.  (PushClient.swift:8)

    Frames are ``\\n\\n``-separated; ``event: push`` + ``data: {"text": …}``.
    Reconnects after 2s on drop.
    """

    def __init__(self, url, on_message):
        self.url = url
        self.on_message = on_message
        self._stopped = False
        self._thread = None

    def start(self):
        self._thread = threading.Thread(target=self._run, daemon=True)
        self._thread.start()

    def stop(self):
        self._stopped = True

    def _run(self):
        while not self._stopped:
            try:
                self._connect()
            except Exception:
                pass
            if self._stopped:
                break
            time.sleep(2)

    def _connect(self):
        req = urllib.request.Request(
            self.url, headers={"Accept": "text/event-stream"})
        resp = urllib.request.urlopen(req, timeout=120)
        buf = b""
        while not self._stopped:
            chunk = resp.read(4096)
            if not chunk:
                break  # connection closed → reconnect
            buf += chunk
            while b"\n\n" in buf:
                frame, buf = buf.split(b"\n\n", 1)
                self._parse(frame.decode("utf-8", "replace"))

    def _parse(self, frame):
        """Parse one SSE frame.  Only ``event: push`` + ``data:`` matters."""
        is_push = False
        payload = ""
        for line in frame.split("\n"):
            if line.startswith("event:"):
                is_push = line[6:].strip() == "push"
            elif line.startswith("data:"):
                payload += line[5:].strip()
        if not is_push or not payload:
            return
        try:
            obj = json.loads(payload)
            text = obj.get("text", "")
        except (json.JSONDecodeError, AttributeError):
            return
        if text:
            self.on_message(text)


# ── Chat window (PLAN §2.2, §2.3, §5; port of ChatWindow.swift) ──────────────

# The error-reporting script injected at document start, verbatim from
# ChatWindow.swift:31.  A JS error in a hidden window is otherwise completely
# silent — no console, no crash, just a sprite that stops reacting.
_ERROR_SCRIPT = """
window.addEventListener('error', e => window.webkit.messageHandlers.sprite
  .postMessage({event: 'error', text: e.message + ' @ ' + e.filename + ':' + e.lineno}));
window.addEventListener('unhandledrejection', e => window.webkit.messageHandlers
  .sprite.postMessage({event: 'error', text: 'unhandled rejection: ' + e.reason}));
"""


class ChatWindow:
    """The chat half: a small fixed-size window hosting the existing web UI.

    The page is the repo's own ``index.html`` loaded with ``?widget=1`` — not
    a fork.  ``app.js`` hides the portrait and body sprite in that mode and
    routes expressions here over ``window.webkit.messageHandlers.sprite``
    instead of swapping a CSS class.  (ChatWindow.swift:7)

    WebKitGTK exposes the identical bridge API as WKWebView, so app.js needs
    zero changes (PLAN §2.2).  Registering a handler named ``sprite`` creates
    exactly ``window.webkit.messageHandlers.sprite``.
    """

    SIZE = (460, 620)
    # --panel-deep, so a cold load shows the skin's own colour, not a white flash.
    BG_COLOR = (0.04, 0.09, 0.28)

    def __init__(self, url):
        self.url = url
        self.on_expression = None   # callback(str)
        self.on_reply = None        # callback(str)
        self._retries = 0
        self._has_appeared = False

        # WebKit2 import — optional per PLAN §2.6 (browser-mode fallback).
        try:
            gi.require_version("WebKit2", "4.1")
        except (ValueError, ImportError):
            try:
                gi.require_version("WebKit2", "4.0")
            except (ValueError, ImportError):
                self.web = None
                self.window = None
                return
        from gi.repository import WebKit2

        # UserContentManager + sprite handler (PLAN §2.2).
        ucm = WebKit2.UserContentManager()
        ucm.register_script_message_handler("sprite")
        ucm.connect("script-message-received::sprite", self._on_sprite_message)

        # Inject the error-reporting script at document start.
        ucm.add_script(WebKit2.UserScript(
            _ERROR_SCRIPT,
            WebKit2.UserContentInjectedFrames.ALL_FRAMES,
            WebKit2.UserScriptInjectionTime.START,
            None, None,
        ))

        self._webkit = WebKit2
        self.web = WebKit2.WebView.new_with_user_content_manager(ucm)
        self.web.connect("load-failed", self._on_load_failed)
        self.web.connect("load-changed", self._on_load_changed)

        # Background colour matching --panel-deep, to avoid a white flash
        # before style.css paints.  (ChatWindow.swift:43)
        try:
            self.web.set_background_color(Gdk.RGBA(
                *self.BG_COLOR, alpha=1.0))
        except AttributeError:
            pass  # older WebKit2 may not have this method

        # Fixed-size window, floating, on all workspaces.
        w, h = self.SIZE
        win = Gtk.Window(type=Gtk.WindowType.TOPLEVEL)
        win.set_title("Hermes")
        win.set_default_size(w, h)
        win.set_size_request(w, h)
        win.set_resizable(False)
        win.set_keep_above(True)
        win.set_skip_taskbar_hint(False)  # chat should appear in taskbar
        win.set_skip_pager_hint(False)
        win.stick()
        win.set_position(Gtk.WindowPosition.NONE)
        # Background colour on the window too.
        win.override_background_color(Gtk.StateFlags.NORMAL, Gdk.RGBA(
            *self.BG_COLOR, alpha=1.0))
        win.add(self.web)
        win.connect("delete-event", self._on_delete)
        self.window = win

        # Load the page.
        self.web.load_uri(url)

    # ── Bridge: page → host (PLAN §2.3) ──────────────────────────────────────

    def _on_sprite_message(self, ucm, message):
        """Handle postMessage from the page.  Three payload shapes (§2.3)."""
        try:
            js_val = message.get_js_value()
            raw = js_val.to_json(0)
            payload = json.loads(raw)
        except Exception:
            return
        if not isinstance(payload, dict):
            return
        expr = payload.get("expr")
        if expr is not None:
            if self.on_expression:
                self.on_expression(expr)
        event = payload.get("event")
        if event == "reply":
            text = payload.get("text", "")
            if self.on_reply:
                self.on_reply(text)
        elif event == "error":
            text = payload.get("text", "")
            print(f"[chat page error] {text}", file=sys.stderr)

    # ── Bridge: host → page (PLAN §2.3) ──────────────────────────────────────

    def _run_js(self, script):
        """Run JavaScript on the page (best-effort, fire-and-forget)."""
        if self.web is None:
            return
        self.web.run_javascript(script, None, None, None)

    def deliver_push(self, text):
        """Deliver a proactively-pushed message via ``window.hermesPush``."""
        literal = json.dumps([text])
        self._run_js(f"window.hermesPush && window.hermesPush({literal}[0])")

    def set_character(self, name):
        """Point the page at another character via ``applyCharacter``."""
        literal = json.dumps([name])
        self._run_js(
            f"(function(n){{localStorage.setItem('hermes-character',n);"
            f"if(typeof applyCharacter==='function')applyCharacter(n);"
            f"}})({literal}[0])"
        )

    def insert(self, text):
        """Put text in the message box without sending it."""
        literal = json.dumps([text])
        self._run_js(
            f"(function(t){{"
            f"const input=document.getElementById('input');"
            f"if(!input)return;"
            f"input.value=input.value?input.value.replace(/\\s*$/,' ')+t:t+' ';"
            f"input.dispatchEvent(new Event('input'));"
            f"input.focus();"
            f"input.setSelectionRange(input.value.length,input.value.length);"
            f"}})({literal}[0])"
        )

    def system(self, text):
        """Say something in the log as the app via ``appendSystemMsg``."""
        literal = json.dumps([text])
        self._run_js(f"window.appendSystemMsg && appendSystemMsg({literal}[0])")

    def send(self, text):
        """Say something as the user.  Typed into the real input and submitted.

        Mid-stream the submit button reads STOP and would *cancel* the reply
        instead of sending — spoken words silently killing a typed answer.
        So it waits its turn, and whatever is already half-typed in the box
        is put back afterwards.  (ChatWindow.swift:149)
        """
        literal = json.dumps([text])
        self._run_js(
            f"(function(t){{"
            f"const input=document.getElementById('input');"
            f"const form=document.getElementById('input-form');"
            f"if(!input||!form)return;"
            f"(function go(waited){{"
            f"if(document.getElementById('send-btn')?.textContent==='STOP'){{"
            f"if(waited>240){{"
            f"input.value=input.value?input.value.replace(/\\s*$/,' ')+t:t;"
            f"input.dispatchEvent(new Event('input'));"
            f"return;"
            f"}}"
            f"return setTimeout(()=>go(waited+1),500);"
            f"}}"
            f"const typed=input.value;"
            f"input.value=t;"
            f"form.requestSubmit();"
            f"if(typed){{input.value=typed;input.dispatchEvent(new Event('input'));}}"
            f"}})(0);"
            f"}})({literal}[0])"
        )

    def reload(self):
        if self.web is not None:
            self.web.reload()

    # ── Visibility ────────────────────────────────────────────────────────────

    @property
    def is_shown(self):
        return self.window is not None and self.window.get_visible()

    def wake(self):
        """Get the page past WebKit's suspension without showing a window.

        The first voice command in background mode needs the page awake to
        run its JS.  Moving the window off-screen keeps it on the window
        server's books (and therefore unsuspended) without a visible flash.
        (ChatWindow.swift:197)
        """
        if self.window is None or self._has_appeared:
            return
        saved = self.window.get_position()
        self.window.move(-100_000, -100_000)
        self.window.show_all()
        self._has_appeared = True
        GLib.timeout_add(50, self._wake_hide, saved)

    def _wake_hide(self, saved_pos):
        self.window.hide()
        self.window.move(*saved_pos)
        return False  # one-shot

    def show(self, beside_sprite=None):
        if self.window is None:
            return
        if beside_sprite is not None:
            self._position_beside(beside_sprite)
        self.window.show_all()
        self._has_appeared = True
        self._run_js("document.getElementById('input')?.focus()")

    def hide(self):
        if self.window is not None:
            self.window.hide()

    def toggle(self, beside_sprite=None):
        if self.is_shown:
            self.hide()
        else:
            self.show(beside_sprite)

    def _position_beside(self, sprite_rect):
        """Position beside the sprite, bottoms aligned, flipping if needed.

        ``sprite_rect`` is (x, y, w, h) in screen coordinates.
        (ChatWindow.swift:228)
        """
        sx, sy, sw, sh = sprite_rect
        w, h = self.SIZE
        gap = 12
        # Find the monitor the sprite is on.
        screen = Gdk.Screen.get_default()
        mon = screen.get_monitor_at_point(sx + sw // 2, sy + sh // 2)
        geom = screen.get_monitor_geometry(mon)
        vx, vy, vw, vh = geom.x, geom.y, geom.width, geom.height

        x = sx + sw + gap
        if x + w > vx + vw:
            x = sx - gap - w
        x = min(max(x, vx + 8), vx + vw - w - 8)

        # Bottoms aligned: sprite bottom = sy + sh, chat bottom = y + h
        y = min(max(sy + sh - h, vy + 8), vy + vh - h - 8)
        self.window.move(x, y)

    # ── Navigation delegates ──────────────────────────────────────────────────

    def _on_load_changed(self, web, event):
        """Reset retry counter on successful load."""
        from gi.repository import WebKit2
        if event == WebKit2.LoadEvent.FINISHED:
            self._retries = 0

    def _on_load_failed(self, web, event, uri, error):
        """Retry a few times — serve.py may still be binding its port.

        (ChatWindow.swift:271)
        """
        if self._retries >= 5:
            return False
        self._retries += 1
        GLib.timeout_add_seconds(1, self._retry_load, uri)
        return True  # suppress the default error handling

    def _retry_load(self, uri):
        if self.web is not None:
            self.web.load_uri(uri)
        return False  # one-shot

    def _on_delete(self, widget, event):
        """The close button hides rather than closes: tearing down the web
        view would drop the conversation, the push subscription and the
        warm page.  (ChatWindow.swift:262)
        """
        self.hide()
        return True  # suppress destruction


# ── Bubble window (PLAN §5; port of BubbleWindow.swift) ──────────────────────

# Bubble palette — same CSS vars the web skin uses.
_B_FRAME_HI   = (0.94, 0.94, 0.97)
_B_FRAME_EDGE = (0.16, 0.16, 0.22)
_B_PANEL_TOP  = (0.16, 0.29, 0.67)
_B_PANEL_BOT  = (0.05, 0.12, 0.36)
_B_TEXT       = (0.96, 0.96, 1.0)
_B_TEXT_SHADOW = (0.03, 0.06, 0.16)

BUBBLE_W, BUBBLE_H   = 116, 62
BUBBLE_TAIL_INSET    = 22
BUBBLE_TAIL_HEIGHT   = 12
BUBBLE_VISIBLE_SEC   = 6.0


class BubbleWindow:
    """The \"Hey\" speech bubble — its own borderless transparent window.

    Floats clear of the sprite's bounds, clamped inside the monitor, flipped
    to her left if it would cover her.  Click opens chat.  Auto-hides after 6s.
    (BubbleWindow.swift)
    """

    def __init__(self):
        self.on_click = None
        self.tail_on_right = False
        self._dismiss_id = None

        win = Gtk.Window(type=Gtk.WindowType.POPUP)
        win.set_decorated(False)
        win.set_app_paintable(True)
        screen = win.get_screen()
        visual = screen.get_rgba_visual()
        if visual:
            win.set_visual(visual)
        win.set_keep_above(True)
        win.set_skip_taskbar_hint(True)
        win.set_skip_pager_hint(True)
        win.stick()
        win.set_default_size(BUBBLE_W, BUBBLE_H)
        win.set_size_request(BUBBLE_W, BUBBLE_H)
        win.connect("draw", self._on_draw)
        win.connect("button-press-event", self._on_click)
        win.add_events(Gdk.EventMask.BUTTON_PRESS_MASK)
        self.window = win

    def show(self, head_x, head_y):
        """Position near the head anchor and show.

        ``head_x``, ``head_y`` are screen coords of the top of her head.
        """
        if self.window is None:
            return
        # Find the monitor the head is on.
        screen = Gdk.Screen.get_default()
        mon = screen.get_monitor_at_point(int(head_x), int(head_y))
        geom = screen.get_monitor_geometry(mon)
        vx, vy, vw, vh = geom.x, geom.y, geom.width, geom.height

        # Up and to the right of her head, then pulled back inside the screen.
        # If that pushes it across her, flip to her left.
        x = int(head_x) - BUBBLE_TAIL_INSET
        if x + BUBBLE_W > vx + vw - 4:
            x = int(head_x) + BUBBLE_TAIL_INSET - BUBBLE_W
            self.tail_on_right = True
        else:
            self.tail_on_right = False
        x = max(x, vx + 4)
        y = min(int(head_y) - BUBBLE_H + 6, vy + vh - BUBBLE_H - 4)
        y = max(y, vy + 4)

        self.window.move(x, y)
        self.window.show_all()

        # Auto-hide after 6 seconds.
        if self._dismiss_id is not None:
            GLib.source_remove(self._dismiss_id)
        self._dismiss_id = GLib.timeout_add_seconds(
            int(BUBBLE_VISIBLE_SEC), self._auto_hide)

    def _auto_hide(self):
        self.hide()
        self._dismiss_id = None
        return False

    def hide(self):
        if self._dismiss_id is not None:
            GLib.source_remove(self._dismiss_id)
            self._dismiss_id = None
        if self.window is not None:
            self.window.hide()

    @property
    def visible(self):
        return self.window is not None and self.window.get_visible()

    def _on_click(self, widget, event):
        if event.button == 1:
            self.hide()
            if self.on_click:
                self.on_click()

    def _on_draw(self, widget, cr):
        cr.set_operator(cairo.OPERATOR_SOURCE)
        cr.set_source_rgba(0, 0, 0, 0)
        cr.paint()

        w, h = BUBBLE_W, BUBBLE_H
        th = BUBBLE_TAIL_HEIGHT
        body_x = 1
        body_y = th + 1
        body_w = w - 2
        body_h = h - th - 2
        tail_x = (w - BUBBLE_TAIL_INSET) if self.tail_on_right \
            else BUBBLE_TAIL_INSET

        # Build the bubble path: bottom-left → stepped tail → bottom-right →
        # up → top-right → top-left → close.  Tail hangs below the body.
        path = []
        path.append((body_x, body_y))                        # bottom-left
        path.append((tail_x - 9, body_y))                    # tail step 1
        path.append((tail_x - 3, body_y + th - 5))           # tail step 2
        path.append((tail_x + 3, body_y + th - 5))           # tail step 3
        path.append((tail_x + 2, body_y + th))               # tail tip
        path.append((tail_x + 11, body_y))                   # tail step back
        path.append((body_x + body_w, body_y))               # bottom-right
        path.append((body_x + body_w, body_y + body_h))      # top-right
        path.append((body_x, body_y + body_h))               # top-left

        # Fill with vertical gradient (panel-top → panel-bot).
        cr.save()
        pat = cairo.LinearGradient(0, body_y, 0, body_y + body_h)
        pat.add_color_stop_rgba(0, *_B_PANEL_TOP, 1)
        pat.add_color_stop_rgba(1, *_B_PANEL_BOT, 1)
        cr.set_source(pat)
        self._fill_path(cr, path)
        cr.restore()

        # Outer dark frame (3px), inner light frame (1.5px).
        cr.save()
        cr.set_source_rgba(*_B_FRAME_EDGE, 1)
        cr.set_line_width(3)
        self._stroke_path(cr, path)
        cr.restore()

        cr.save()
        cr.set_source_rgba(*_B_FRAME_HI, 1)
        cr.set_line_width(1.5)
        self._stroke_path(cr, path)
        cr.restore()

        # "Hey" text, centered, bold monospace.
        cr.save()
        cr.set_source_rgba(*_B_TEXT, 1)
        cr.select_font_face("monospace", cairo.FONT_SLANT_NORMAL,
                            cairo.FONT_WEIGHT_BOLD)
        cr.set_font_size(17)
        text = "Hey"
        extents = cr.text_extents(text)
        tx = body_x + (body_w - extents.width) / 2
        ty = body_y + (body_h + extents.height) / 2
        # Text shadow.
        cr.set_source_rgba(*_B_TEXT_SHADOW, 1)
        cr.move_to(tx + 1, ty - 1)
        cr.show_text(text)
        cr.set_source_rgba(*_B_TEXT, 1)
        cr.move_to(tx, ty)
        cr.show_text(text)
        cr.restore()

        return False

    @staticmethod
    def _fill_path(cr, points):
        cr.move_to(*points[0])
        for p in points[1:]:
            cr.line_to(*p)
        cr.close_path()
        cr.fill()

    @staticmethod
    def _stroke_path(cr, points):
        cr.move_to(*points[0])
        for p in points[1:]:
            cr.line_to(*p)
        cr.close_path()
        cr.stroke()


# ── pactl helpers (tray menu Input Device) ────────────────────────────────────

def _pactl_sources():
    """List (name, description) from `pactl list short sources`."""
    try:
        out = subprocess.run(["pactl", "list", "short", "sources"],
                             capture_output=True, text=True, timeout=3)
    except (OSError, subprocess.SubprocessError):
        return []
    result = []
    for line in out.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) >= 2:
            result.append((parts[1], parts[1]))
    return result


# ── Tray menu (PLAN §5; port of main.swift:499) ──────────────────────────────

def _build_tray_menu(app):
    """Build the full tray menu mirroring main.swift:499.

    ``app`` is the HermesApp instance holding all subsystems.
    """
    menu = Gtk.Menu()
    sprite = app.sprite

    def _item(label, callback=None):
        item = Gtk.MenuItem(label=label)
        if callback:
            item.connect("activate", callback)
        menu.append(item)
        return item

    def _submenu(label, sub_menu):
        item = Gtk.MenuItem(label=label)
        item.set_submenu(sub_menu)
        menu.append(item)
        return item

    def _check_item(label, active, callback):
        item = Gtk.CheckMenuItem(label=label)
        item.set_active(active)
        item.connect("toggled", callback)
        menu.append(item)
        return item

    def _sep():
        menu.append(Gtk.SeparatorMenuItem())

    # ── Top level ──────────────────────────────────────────────────────────
    _item("Show Chat", lambda *_: app.show_chat())
    _item("Show Sprite", lambda *_: app.toggle_sprite())
    _sep()

    # ── Appearance ─────────────────────────────────────────────────────────
    appearance = Gtk.Menu()

    # Sprite Size
    size_sub = Gtk.Menu()
    for pct, label in [(50, "50%"), (75, "75%"), (100, "100%"), (125, "125%")]:
        si = Gtk.MenuItem(label=label)
        si.connect("activate",
                   lambda *_, s=pct / 100.0: app.set_sprite_size(s))
        size_sub.append(si)
    _appearance_item(appearance, "Sprite Size", size_sub)

    # Character submenu
    char_sub = Gtk.Menu()
    for name in app.character_names():
        ci = Gtk.MenuItem(label=name)
        ci.connect("activate", lambda *_, n=name: app.switch_character(n))
        char_sub.append(ci)
    _appearance_item(appearance, "Character", char_sub)

    _appearance_item(appearance, "Reset Position",
                     callback=lambda *_: app.reset_position())

    _submenu("Appearance", appearance)

    # ── Agent ──────────────────────────────────────────────────────────────
    agent = Gtk.Menu()

    # Backend submenu
    backend_sub = Gtk.Menu()
    for name in ("hermes", "claude"):
        bi = Gtk.MenuItem(label=name.capitalize())
        bi.connect("activate", lambda *_, n=name: app.switch_backend(n))
        backend_sub.append(bi)
    _appearance_item(agent, "Backend", backend_sub)

    # Profile submenu — populated dynamically
    profile_sub = Gtk.Menu()
    for name in app.profile_names():
        pi = Gtk.MenuItem(label=name)
        pi.connect("activate", lambda *_, n=name: app.switch_profile(n))
        profile_sub.append(pi)
    _appearance_item(agent, "Profile", profile_sub)

    _appearance_item(agent, "Working Folder…",
                     callback=lambda *_: app.set_working_folder())
    _appearance_item(agent, "Set Up Model…",
                     callback=lambda *_: app.set_up_model())

    _submenu("Agent", agent)

    # ── Voice ──────────────────────────────────────────────────────────────
    voice_menu = Gtk.Menu()

    _check_item("Voice Chat", app.voice.enabled if app.voice else False,
                lambda *_: app.toggle_voice())
    _check_item("Voice Replies Only",
                app.voice.background_mode if app.voice else False,
                lambda *_: app.toggle_background_mode())
    _appearance_item(voice_menu, "Voice Settings…",
                     callback=lambda *_: app.voice_settings())

    voice_menu.append(Gtk.SeparatorMenuItem())

    # Voice (TTS voice selection) — placeholder for piper model names
    _appearance_item(voice_menu, "Voice", Gtk.Menu())

    # Input Device submenu from pactl
    input_sub = Gtk.Menu()
    for dev_name, dev_desc in _pactl_sources():
        di = Gtk.MenuItem(label=dev_desc)
        di.connect("activate", lambda *_, d=dev_name: app.set_input_device(d))
        input_sub.append(di)
    _appearance_item(voice_menu, "Input Device", input_sub)

    voice_menu.append(Gtk.SeparatorMenuItem())

    _appearance_item(voice_menu, "Add Reading File…",
                     callback=lambda *_: app.add_reading_file())
    _appearance_item(voice_menu, "Reading List…",
                     callback=lambda *_: app.reading_list())

    _submenu("Voice", voice_menu)

    # ── Hermes ─────────────────────────────────────────────────────────────
    hermes_menu = Gtk.Menu()
    _appearance_item(hermes_menu, "Reload Chat",
                     callback=lambda *_: app.reload_chat())
    _appearance_item(hermes_menu, "Restart",
                     callback=lambda *_: app.restart())
    _appearance_item(hermes_menu, "Open in Browser",
                     callback=lambda *_: app.open_in_browser())
    _appearance_item(hermes_menu, "Launch at Login",
                     callback=lambda *_: app.toggle_launch_at_login())

    _submenu("Hermes", hermes_menu)

    _sep()
    _item("Hermes Help", lambda *_: app.open_help())
    _sep()
    _item("Quit", lambda *_: Gtk.main_quit())

    menu.show_all()
    return menu


def _appearance_item(parent_menu, label, sub_menu=None, callback=None):
    """Helper: append a MenuItem to parent_menu, with optional submenu or callback."""
    item = Gtk.MenuItem(label=label)
    if sub_menu is not None:
        item.set_submenu(sub_menu)
    if callback:
        item.connect("activate", callback)
    parent_menu.append(item)
    return item


# ── Status icon ──────────────────────────────────────────────────────────────

def _build_status_icon(menu):
    """The tray icon, by whichever mechanism this desktop still supports.

    AppIndicator first, and not as a nicety: GNOME Shell dropped the legacy
    system tray, so `Gtk.StatusIcon` there is silently a no-op — no icon, no
    error. That matters more than it sounds, because hiding the sprite leaves
    the menu as the only way back; with no tray at all the only route is killing
    the process. Ayatana is what Ubuntu ships, `AppIndicator3` is the older
    name, and StatusIcon — deprecated since 3.14 and still working on XFCE,
    which is what Voyager is built on — is the last resort rather than the plan.
    """
    icon_path = os.path.join(_APP_DIR, "web", "menubar.png")
    if not os.path.exists(icon_path):
        icon_path = ""

    for lib in ("AyatanaAppIndicator3", "AppIndicator3"):
        try:
            gi.require_version(lib, "0.1")
            mod = getattr(__import__("gi.repository", fromlist=[lib]), lib)
        except (ValueError, ImportError, AttributeError):
            continue
        # An indicator needs an icon name or path up front; passing "" gets a
        # blank slot, so fall back to a stock name the theme is sure to have.
        ind = mod.Indicator.new("hermes", icon_path or "dialog-information",
                                mod.IndicatorCategory.APPLICATION_STATUS)
        ind.set_status(mod.IndicatorStatus.ACTIVE)
        ind.set_title("Hermes")
        ind.set_menu(menu)
        return ind

    icon = Gtk.StatusIcon()
    if icon_path:
        try:
            icon.set_from_file(icon_path)
        except Exception:
            icon.set_from_icon_name("dialog-information")
    else:
        icon.set_from_icon_name("dialog-information")
    icon.set_tooltip_text("Hermes")
    icon.set_visible(True)
    icon.connect("activate", lambda *_: None)
    icon.connect("popup-menu", _on_status_popup, menu)
    return icon


def _on_status_popup(icon, button, time, menu):
    if button == 3 and menu is not None:
        menu.popup(None, None, Gtk.StatusIcon.position_menu,
                   icon, button, time)


# ── HermesApp — the full wiring (PLAN §5; port of main.swift:239) ────────────

class HermesApp:
    """Owns all subsystems and wires them together.

    This is the Python equivalent of AppDelegate in main.swift — it holds
    references to sprite, chat, proxy, push, voice, media, radio, reader,
    scheduler, and bubble, and connects their callbacks per PLAN §5.
    """

    BRIEFING_PROMPT = (
        "Good morning. Give me a short spoken briefing: today's date, the "
        "weather where I am, and anything on my mind from our recent "
        "conversations. Keep it under a hundred words."
    )

    def __init__(self):
        self.config    = _load_config()
        self.manifest  = _load_characters()
        self.char_name = self.config.get(
            "character", self.manifest.get("default", "hermes"))

        self.proxy = None
        self.chat  = None
        self.push  = None
        self.voice = None
        self.media = None
        self.radio = None
        self.reader = None
        self.scheduler = None
        self.bubble = BubbleWindow()
        self._paused_reading_on_wake = False
        self._status_icon = None

        # Build the sprite.
        conf  = _char_idle(self.manifest, self.char_name)
        art   = SpriteArt(_char_dir(self.manifest, self.char_name), conf["cells"])
        idle  = IdleTimeline(conf)
        glow  = _char_glow(self.manifest, self.char_name)
        self.sprite = SpriteWindow(self.config, self.manifest, art, idle, glow)

    # ── Startup ─────────────────────────────────────────────────────────────

    def start(self):
        """Run the full startup sequence (PLAN §5)."""
        # 2. Launch serve.py
        try:
            self.proxy = ProxyProcess(self.config)
            print(f"[proxy] serve.py on port {self.proxy.port}")
        except FileNotFoundError as e:
            print(f"[warn] {e} — running sprite-only mode", file=sys.stderr)
            self.proxy = None

        # 3. Chat window
        if self.proxy is not None:
            self.chat = ChatWindow(self.proxy.url)

        # 4. Voice + services (best-effort imports)
        self._init_voice_and_services()

        # 5. Push client
        if self.proxy is not None:
            def on_push(text):
                print(f"[push] {text[:80]}")
                GLib.idle_add(lambda: self._on_push_message(text) or False)
            self.push = PushClient(self.proxy.push_url, on_push)
            self.push.start()

        # 6. Wire the bridge
        self._wire_bridge()

        # 7. Tray menu + status icon
        self._build_tray()

        # 8. Show sprite
        self.sprite.set_visible(True)

        # 9. Wake the chat page (get past WebKit suspension)
        if self.chat is not None:
            self.chat.wake()

        # 10. Start voice if enabled
        if self.voice is not None and self.voice.enabled:
            self.voice.start()

        print("hermes.py — Ctrl+C to quit")

    def _init_voice_and_services(self):
        """Import voice.py and commands.py, instantiate Voice + services."""
        try:
            from voice import Voice
            self.voice = Voice(self.config)
        except ImportError as e:
            print(f"[warn] voice.py not available: {e}", file=sys.stderr)
            self.voice = None

        try:
            from commands import Media, Radio, Scheduler, Reader, \
                match as commands_match, parse_when
            self._commands_match = commands_match
            self._parse_when = parse_when
            self.media = Media()
            self.radio = Radio()
            # force=True because a book is not a voice reply: Reader.swift owns
            # its own synthesiser precisely so it reads regardless of the
            # voice-enabled flag, and a bare `self.voice.speak` is silent the
            # moment voice replies are turned off.
            # notify=False because on_done_speaking is the duck-resume, and it
            # fires at the end of every speak() — so a book would un-duck the
            # music it was ducked for after its first paragraph, then read the
            # rest over the top of it.
            self.reader = Reader(
                (lambda t: self.voice.speak(t, force=True, notify=False))
                if self.voice else (lambda *_: None),
                on_speaking=self._on_reader_speaking)
            self.scheduler = Scheduler(on_fire=self._on_schedule_fire)
        except ImportError as e:
            print(f"[warn] commands.py not available: {e}", file=sys.stderr)
            self.media = None
            self.radio = None
            self.reader = None
            self.scheduler = None

    # ── Bridge wiring (main.swift:239) ──────────────────────────────────────

    def _wire_bridge(self):
        # Sprite click → toggle chat. If bubble is visible, dismiss it.
        def on_sprite_click():
            self.bubble.hide()
            if self.chat is not None:
                GLib.idle_add(
                    lambda: self.chat.toggle(self._sprite_rect()) or False)
            else:
                print("[click] no chat window available")
        self.sprite.on_click = on_sprite_click

        # Bubble click → show chat
        self.bubble.on_click = lambda: GLib.idle_add(
            lambda: self.show_chat() or False)

        if self.chat is not None:
            # chat {"expr": …} → sprite.set_expression()
            self.chat.on_expression = lambda expr: \
                GLib.idle_add(lambda: self.sprite.set_expression(expr) or False)

            # chat {"event": "reply"} → voice.speak() + bubble
            self.chat.on_reply = lambda text: \
                GLib.idle_add(lambda: self._on_reply(text) or False)

        # Voice callbacks (main.swift:258-317)
        if self.voice is not None:
            self.voice.on_wake = lambda: GLib.idle_add(
                lambda: self._on_wake() or False)
            self.voice.on_command = lambda cmd: GLib.idle_add(
                lambda: self._on_command(cmd) or False)
            self.voice.on_done_speaking = lambda: GLib.idle_add(
                lambda: self._on_done_speaking() or False)

    # ── Voice event handlers ─────────────────────────────────────────────────

    def _on_wake(self):
        """Wake word heard — pause media/radio/reader, react."""
        v = self.voice
        if v is None:
            return
        if v.duck_media:
            if self.media:
                self.media.pause()
            if self.radio:
                self.radio.pause()
        if self.reader is not None and self.reader.is_reading:
            self.reader.pause()
            self._paused_reading_on_wake = True
        # Background mode: no sprite reaction.
        if v.background_mode:
            return
        self.sprite.set_expression("surprised")

    def _on_command(self, text):
        """A command arrived from voice recognition."""
        v = self.voice
        if v is None:
            return

        # "stop" during a reading means the book (main.swift:258).
        bare = text.strip().lower().strip(".,!?;:'\"")
        if self._paused_reading_on_wake and \
                bare in ("stop", "stop it", "shut up", "enough", "never mind"):
            self._execute_command(("stop_reading",))
            return

        # Intent table first: a spoken menu action never reaches the AI.
        if self._commands_match is not None:
            cmd = self._commands_match(text)
            if cmd is not None:
                self._execute_command(cmd)
                return

        # No match → show chat and send as the user.
        if v.background_mode:
            # Background mode: don't pop the chat. But wake the page once.
            if self.chat is not None:
                self.chat.wake()
        else:
            self.show_chat()
        if self.chat is not None:
            self.chat.send(text)

    def _on_done_speaking(self):
        """She finished speaking — resume whatever was paused on wake."""
        if self.media:
            self.media.resume()
        if self.radio:
            self.radio.resume()
        self._resume_wake_paused_reading()

    def _on_reply(self, text):
        """chat {"event": "reply"} → voice.speak() + bubble."""
        if self.voice is not None:
            # speak() is blocking — run it on a thread so the GUI loop
            # doesn't freeze during TTS playback.
            threading.Thread(
                target=self.voice.speak, args=(text,),
                daemon=True).start()
        self._message_arrived()

    def _on_push_message(self, text):
        """push SSE message → voice.speak() + bubble."""
        if self.chat is not None:
            self.chat.deliver_push(text)
        if self.voice is not None:
            threading.Thread(
                target=self.voice.speak, args=(text,),
                daemon=True).start()
        self._message_arrived()

    def _message_arrived(self):
        """Show the bubble if chat is hidden and not in background mode."""
        v = self.voice
        if v is not None and v.background_mode:
            return
        if self.chat is not None and self.chat.is_shown:
            return
        if not self.sprite.visible:
            return
        hx, hy = self.sprite.head_anchor()
        self.bubble.show(hx, hy)

    # ── Voice command execution (main.swift:718) ─────────────────────────────

    def _execute_command(self, cmd):
        """Execute a command tuple from commands.match()."""
        kind = cmd[0]
        v = self.voice
        end_duck = self._end_duck

        if kind == "switch_backend":
            self.switch_backend(cmd[1])
            end_duck()
        elif kind == "hide_sprite":
            self.sprite.set_visible(False)
            self.bubble.hide()
            end_duck()
        elif kind == "show_sprite":
            self.sprite.set_visible(True)
            end_duck()
        elif kind == "stop_talking":
            if v:
                v.stop_speaking()
            end_duck()
        elif kind == "open_settings":
            self.voice_settings()
            end_duck()
        elif kind == "open_help":
            self.open_help()
            end_duck()
        elif kind == "reload_chat":
            self.reload_chat()
            end_duck()
        elif kind == "restart":
            self.restart()
        elif kind == "voice_off":
            if v:
                v.enabled = False
                v.stop()
            end_duck()
        elif kind == "voice_on":
            if v:
                v.enabled = True
                v.start()
            end_duck()
        elif kind == "background_on":
            if v:
                v.background_mode = True
            end_duck()
        elif kind == "background_off":
            if v:
                v.background_mode = False
            end_duck()
        # ── Reader (audiobook mode) — no endDuck ──
        elif kind == "read_file":
            self._paused_reading_on_wake = False
            if v:
                v.stop_speaking()
            if self.reader:
                name = self.reader.find(cmd[1])
                if name:
                    self.reader.start(name)
                elif v:
                    v.speak("I can't find that file.", force=True)
        elif kind == "pause_reading":
            self._paused_reading_on_wake = False
            if self.reader:
                self.reader.pause()
        elif kind == "resume_reading":
            self._paused_reading_on_wake = False
            if self.reader:
                self.reader.resume()
        elif kind == "back_up":
            self._paused_reading_on_wake = False
            if self.reader:
                self.reader.back_up()
        elif kind == "skip_ahead":
            self._paused_reading_on_wake = False
            if self.reader:
                self.reader.skip_ahead()
        elif kind == "bookmark":
            if self.reader:
                self.reader.bookmark()
            if v:
                v.speak("Bookmarked.", force=True)
        elif kind == "stop_reading":
            self._paused_reading_on_wake = False
            if self.reader:
                self.reader.stop()
        # ── Media control ──
        elif kind == "pause_media":
            if self.media:
                self.media.play_pause()
        elif kind == "resume_media":
            if self.media:
                self.media.play_pause()
        elif kind == "next_track":
            end_duck()
            if self.media:
                self.media.next_track()
        elif kind == "previous_track":
            end_duck()
            if self.media:
                self.media.previous_track()
        elif kind == "what_playing":
            if self.media:
                name = self.media.now_playing() or "Nothing"
            else:
                name = "Nothing"
            if v:
                v.speak(
                    "Nothing is playing." if name == "Nothing"
                    else f"This is {name}.", force=True)
        # ── Spotify ──
        elif kind == "play_spotify":
            end_duck()
            if self.media:
                ok = self.media.play_search(cmd[1])
                if v:
                    if ok:
                        v.speak(f"Searching for {cmd[1]} on Spotify.",
                                force=True)
                    else:
                        v.speak(
                            "Spotify isn't running. Open it and try again.",
                            force=True)
        # ── Web radio ──
        elif kind == "play_radio":
            self._play_radio(cmd[1])
            end_duck()
        elif kind == "stop_radio":
            if self.radio:
                self.radio.stop()
            if v:
                v.speak("Radio stopped.", force=True)
        elif kind == "next_station":
            if self.radio and self.radio.results:
                station = self.radio.next_station()
                if station and v:
                    v.speak(f"Playing {station['name']}.", force=True)
            elif v:
                v.speak("Search for a station first.", force=True)
        elif kind == "save_station":
            if self.radio and self.radio.current:
                self.radio.save_current()
                if v:
                    v.speak(
                        f"Saved {self.radio.current['name']} to favorites.",
                        force=True)
            elif v:
                v.speak("Nothing is playing to save.", force=True)
        elif kind == "what_station":
            if self.radio and self.radio.current:
                if v:
                    v.speak(f"This is {self.radio.current['name']}.",
                            force=True)
            elif v:
                v.speak("Nothing is playing on the radio.", force=True)
        # ── Scheduler ──
        elif kind == "set_alarm":
            self._schedule(cmd[1], "alarm")
            end_duck()
        elif kind == "set_reminder":
            self._schedule(cmd[1], "say", cmd[2])
            end_duck()
        elif kind == "set_briefing":
            self._schedule(cmd[1], "ask", self.BRIEFING_PROMPT)
            end_duck()
        elif kind == "cancel_alarms":
            if self.scheduler:
                count = self.scheduler.cancel_all()
                if v:
                    v.speak("Cancelled.", force=True)
            end_duck()
        elif kind == "list_alarms":
            if self.scheduler and v:
                v.speak(self.scheduler.summary(), force=True)

    def _play_radio(self, genre):
        """Handle play_radio command — search by genre or play favorites."""
        v = self.voice
        if not self.radio:
            return
        if not genre:
            favs = self.radio.favorites()
            if not favs:
                if v:
                    v.speak(
                        "You don't have any saved stations yet. "
                        "Try 'play jazz radio' to find one.", force=True)
                return
            self.radio.results = favs
            self.radio.index = 0
            self.radio.play(favs[0])
            if v:
                v.speak(f"Playing {favs[0]['name']}.", force=True)
            return
        # Search by tag.
        stations = self.radio.search(genre)
        if stations:
            self.radio.results = stations
            self.radio.index = 0
            self.radio.play(stations[0])
            if v:
                v.speak(f"Playing {stations[0]['name']}.", force=True)
        elif v:
            v.speak(f"No stations found for {genre}.", force=True)

    def _schedule(self, when, action, arg=""):
        """Parse a time phrase and add a schedule entry, or speak an error."""
        v = self.voice
        if self._parse_when is None or self.scheduler is None:
            if v:
                v.speak("Scheduling is not available.", force=True)
            return
        result = self._parse_when(when)
        if result is None:
            if v:
                v.speak(
                    "I didn't catch when. Try 'set an alarm for 7 a.m.' "
                    "or 'in ten minutes'.", force=True)
            return
        fire, daily = result
        self.scheduler.add(fire, action, arg, daily=daily)
        when_str = time.strftime("%-I:%M %p", time.localtime(fire)).lower()
        if v:
            v.speak(
                f"Set for {when_str}"
                + (", every day" if daily else "") + ".", force=True)

    def _on_schedule_fire(self, entry):
        """scheduler.on_fire → alarm/say/ask (main.swift:322)."""
        v = self.voice
        action = entry.get("action", "")
        arg = entry.get("arg", "")
        if action == "alarm":
            # Ring by speaking the time repeatedly until stopped.
            if v:
                threading.Thread(
                    target=self._ring_alarm, daemon=True).start()
        elif action == "say":
            if v:
                threading.Thread(
                    target=v.speak, args=(arg,), kwargs={"force": True},
                    daemon=True).start()
        elif action == "ask":
            if self.chat is not None:
                self.chat.wake()
                self.chat.send(arg)

    def _ring_alarm(self):
        """Ring the alarm — speak the time, repeat until cancelled."""
        v = self.voice
        if v is None:
            return
        while True:
            now_str = time.strftime("%-I:%M %p", time.localtime()).lower()
            v.speak(f"It's {now_str}.", force=True)
            # Check if alarms were cancelled during speak().
            if self.scheduler is None or not self.scheduler.entries:
                break
            time.sleep(3)

    def _end_duck(self):
        """Release the wake-word duck for commands that produce no reply."""
        if self.media:
            self.media.resume()
        if self.radio:
            self.radio.resume()
        self._resume_wake_paused_reading()

    def _resume_wake_paused_reading(self):
        """Pick the book back up after a wake word not about the book."""
        if not self._paused_reading_on_wake:
            return
        self._paused_reading_on_wake = False
        if self.reader:
            self.reader.resume()

    def _on_reader_speaking(self, on):
        """Reader on_speaking → gate the mic (voice.externally_speaking)."""
        if self.voice:
            self.voice.externally_speaking = on

    # ── Tray menu actions ────────────────────────────────────────────────────

    def _build_tray(self):
        menu = _build_tray_menu(self)
        self.sprite.context_menu = menu
        self._status_icon = _build_status_icon(menu)

    def show_chat(self):
        self.bubble.hide()
        if self.chat is not None:
            self.chat.show(self._sprite_rect())

    def toggle_sprite(self):
        self.sprite.set_visible(not self.sprite.visible)
        if not self.sprite.visible:
            self.bubble.hide()

    def set_sprite_size(self, scale):
        self.sprite.set_scale(scale)
        self.bubble.hide()

    def reset_position(self):
        self.sprite._reset_position()
        self.bubble.hide()

    def switch_character(self, name):
        if name == self.char_name:
            return
        self.char_name = name
        self.config["character"] = name
        _save_config(self.config)
        self.sprite.use_character(name)
        if self.chat is not None:
            self.chat.set_character(name)
        if self.voice:
            self.voice.stop_speaking()
        self.bubble.hide()

    def switch_backend(self, name):
        self.config["backend"] = name
        _save_config(self.config)
        # Tell serve.py about the new backend.
        if self.proxy:
            self._post_api("/api/backend", {"backend": name})
        if self.chat:
            self.chat.reload()

    def switch_profile(self, name):
        self.config["profile"] = name
        _save_config(self.config)
        if self.proxy:
            self._post_api("/api/backend", {"profile": name})
        if self.chat:
            self.chat.reload()

    def set_working_folder(self):
        """Open a folder chooser dialog."""
        dialog = Gtk.FileChooserDialog(
            "Select Working Folder", None,
            Gtk.FileChooserAction.SELECT_FOLDER,
            (Gtk.STOCK_CANCEL, Gtk.ResponseType.CANCEL,
             Gtk.STOCK_OPEN, Gtk.ResponseType.OK))
        response = dialog.run()
        if response == Gtk.ResponseType.OK:
            path = dialog.get_filename()
            self.config["claudeCwd"] = path
            _save_config(self.config)
            if self.proxy:
                self._post_api("/api/backend", {"cwd": path})
            self.show_chat()
            if self.chat:
                self.chat.system(
                    f"◆ Working folder: {path}\n"
                    "◆ New conversation — the last one belonged to the old folder.")
        dialog.destroy()

    def set_up_model(self):
        """Open the model setup in a browser."""
        self.open_in_browser()

    def voice_settings(self):
        """Print current voice settings (no GUI settings window on Linux)."""
        v = self.voice
        if v is None:
            print("[voice] not available")
            return
        print(f"[voice] enabled={v.enabled} background={v.background_mode} "
              f"wake='{v.wake_word}' duck={v.duck_media}")

    def toggle_voice(self):
        if self.voice is None:
            return
        self.voice.enabled = not self.voice.enabled
        if self.voice.enabled:
            self.voice.start()
        else:
            self.voice.stop()
        self.config["voice.enabled"] = self.voice.enabled
        _save_config(self.config)

    def toggle_background_mode(self):
        if self.voice is None:
            return
        self.voice.background_mode = not self.voice.background_mode
        self.config["voice.backgroundMode"] = self.voice.background_mode
        _save_config(self.config)

    def set_input_device(self, device):
        self.config["voice.input"] = device
        _save_config(self.config)
        if self.voice:
            self.voice.input_device = device
            # Restart voice to pick up the new device.
            if self.voice.enabled:
                self.voice.stop()
                self.voice.start()

    def add_reading_file(self):
        """Open a file picker, copy text/markdown files to ~/HermesReading/."""
        dialog = Gtk.FileChooserDialog(
            "Add to Reading List", None,
            Gtk.FileChooserAction.OPEN,
            (Gtk.STOCK_CANCEL, Gtk.ResponseType.CANCEL,
             Gtk.STOCK_OPEN, Gtk.ResponseType.OK))
        dialog.set_select_multiple(True)
        f = Gtk.FileFilter()
        f.set_name("Text and Markdown")
        f.add_pattern("*.txt")
        f.add_pattern("*.text")
        f.add_pattern("*.md")
        f.add_pattern("*.markdown")
        dialog.add_filter(f)
        response = dialog.run()
        if response == Gtk.ResponseType.OK:
            folder = os.path.expanduser("~/HermesReading")
            os.makedirs(folder, exist_ok=True)
            for path in dialog.get_filenames():
                dest = os.path.join(folder, os.path.basename(path))
                try:
                    import shutil
                    shutil.copy2(path, dest)
                except OSError as e:
                    print(f"[warn] copy failed: {e}", file=sys.stderr)
        dialog.destroy()

    def reading_list(self):
        """Print the reading list (files in ~/HermesReading/)."""
        if self.reader:
            files = self.reader.files()
            if files:
                print("[reading list]")
                for f in files:
                    print(f"  {f}")
            else:
                print("[reading list] empty — add files with 'Add Reading File…'")

    def reload_chat(self):
        if self.chat:
            self.chat.reload()

    def restart(self):
        """Restart by re-exec'ing this process."""
        os.execv(sys.executable, [sys.executable] + sys.argv)

    def open_in_browser(self):
        if self.proxy:
            url = f"http://127.0.0.1:{self.proxy.port}/"
        else:
            url = "http://127.0.0.1:8766/"
        try:
            subprocess.Popen(["xdg-open", url],
                             stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL)
        except OSError:
            print(f"[open] {url}")

    def toggle_launch_at_login(self):
        """Toggle the autostart .desktop file."""
        desktop_dir = os.path.expanduser(
            "~/.config/autostart")
        desktop_path = os.path.join(desktop_dir, "hermes.desktop")
        if os.path.exists(desktop_path):
            os.remove(desktop_path)
            print("[autostart] removed")
        else:
            os.makedirs(desktop_dir, exist_ok=True)
            content = (
                "[Desktop Entry]\n"
                "Type=Application\n"
                "Name=Hermes\n"
                f"Exec={sys.executable} {os.path.abspath(__file__)}\n"
                "X-GNOME-Autostart-enabled=true\n"
            )
            with open(desktop_path, "w") as f:
                f.write(content)
            print("[autostart] enabled")

    def open_help(self):
        url = "https://hermes-agent.nousresearch.com/docs"
        try:
            subprocess.Popen(["xdg-open", url],
                             stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL)
        except OSError:
            print(f"[help] {url}")

    # ── Helpers ──────────────────────────────────────────────────────────────

    def _sprite_rect(self):
        """Return (x, y, w, h) for the sprite window's screen position."""
        x, y = self.sprite.window.get_position()
        return (x, y, self.sprite.win_w, self.sprite.win_h)

    def character_names(self):
        chars = self.manifest.get("characters", {})
        return list(chars.keys()) if chars else [self.char_name]

    def profile_names(self):
        """Fetch profile names from the proxy's /api/profiles endpoint."""
        if self.proxy is None:
            return []
        try:
            url = f"http://127.0.0.1:{self.proxy.port}/api/profiles"
            req = urllib.request.Request(url)
            with urllib.request.urlopen(req, timeout=3) as resp:
                data = json.loads(resp.read())
            if isinstance(data, list):
                return [p.get("name", p) if isinstance(p, dict) else str(p)
                        for p in data]
            if isinstance(data, dict) and "profiles" in data:
                return [p.get("name", p) if isinstance(p, dict) else str(p)
                        for p in data["profiles"]]
        except Exception:
            pass
        return []

    def _post_api(self, path, body):
        """POST JSON to the proxy's API."""
        if self.proxy is None:
            return
        try:
            url = f"http://127.0.0.1:{self.proxy.port}{path}"
            data = json.dumps(body).encode()
            req = urllib.request.Request(
                url, data=data, method="POST",
                headers={"Content-Type": "application/json"})
            urllib.request.urlopen(req, timeout=5)
        except Exception as e:
            print(f"[api] POST {path} failed: {e}", file=sys.stderr)

    # ── Shutdown ─────────────────────────────────────────────────────────────

    def stop(self):
        self.sprite._stop_tick()
        if self.push:
            self.push.stop()
        if self.voice:
            self.voice.stop()
        if self.scheduler:
            self.scheduler.stop()
        if self.proxy:
            self.proxy.stop()


# ── Main ──────────────────────────────────────────────────────────────────────

def main():
    """Entry point: full wiring per PLAN §5.

    Startup sequence:
    1. Read config
    2. Pick free port, launch serve.py
    3. Hold GET /api/push open (SSE thread)
    4. Build sprite, chat, bubble, tray
    5. Wire the bridge: chat → sprite, replies → voice, push → voice,
       voice → commands/media/radio/reader, scheduler → alarm/say/ask
    """
    app = HermesApp()
    app.start()
    try:
        Gtk.main()
    except KeyboardInterrupt:
        pass
    finally:
        app.stop()


if __name__ == "__main__":
    main()