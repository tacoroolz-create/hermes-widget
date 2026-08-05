#!/usr/bin/env python3
"""Build the app icon and the menu bar template image.

  python3 tools_build_icons.py

Writes Widget/Resources/AppIcon.iconset/ (fed to iconutil by build.sh) and
Widget/Resources/menubar.png + menubar@2x.png.

Both come from body_sprites/neutral.png rather than portrait.png. The portrait
sheet's cells are fully opaque — there is no alpha to cut a shape out of — and a
menu bar image must be a *template*: macOS discards the colour and re-tints the
alpha for light mode, dark mode and the highlighted state, so an opaque crop
would render as a black rectangle. The body sprite has a real alpha channel, and
its outline (long hair, narrow waist, skirt) still reads as a figure at 18pt.
"""

from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent
OUT = ROOT / "Widget" / "Resources"

PANEL_TOP = (42, 74, 170, 255)    # --panel-top
PANEL_BOT = (10, 22, 72, 255)     # --panel-deep
FRAME_HI = (240, 240, 248, 255)   # --frame-hi


def neutral_body() -> Image.Image:
    """body_sprites/neutral.png, cropped to the figure."""
    im = Image.open(ROOT / "body_sprites" / "neutral.png").convert("RGBA")
    bbox = im.getchannel("A").getbbox()
    return im.crop(bbox) if bbox else im


def square(im: Image.Image, pad: float = 0.0) -> Image.Image:
    """Centre `im` on a transparent square, optionally inset by `pad` of a side."""
    side = round(max(im.size) * (1 + pad * 2))
    out = Image.new("RGBA", (side, side), (0, 0, 0, 0))
    out.paste(im, ((side - im.width) // 2, (side - im.height) // 2), im)
    return out


def ff_panel(side: int) -> Image.Image:
    """The skin's window chrome as an icon backdrop: blue gradient, silver frame."""
    panel = Image.new("RGBA", (side, side))
    draw = ImageDraw.Draw(panel)
    for y in range(side):
        t = y / max(side - 1, 1)
        draw.line(
            [(0, y), (side, y)],
            fill=tuple(round(a + (b - a) * t) for a, b in zip(PANEL_TOP, PANEL_BOT)),
        )
    # Mask to a rounded square so the icon sits correctly among macOS's own.
    mask = Image.new("L", (side, side), 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, side - 1, side - 1], radius=side // 6, fill=255)
    panel.putalpha(mask)
    ImageDraw.Draw(panel).rounded_rectangle(
        [1, 1, side - 2, side - 2], radius=side // 6, outline=FRAME_HI,
        width=max(2, side // 64))
    return panel


def build_app_icon(face: Image.Image) -> None:
    """A macOS .iconset — every size iconutil expects, or it refuses the folder."""
    iconset = OUT / "AppIcon.iconset"
    iconset.mkdir(parents=True, exist_ok=True)

    for size in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = size * scale
            panel = ff_panel(px)
            # She stands on the panel, feet near the bottom, at ~78% of its height.
            h = round(px * 0.78)
            w = max(1, round(face.width * h / face.height))
            # NEAREST keeps the pixel art crisp; below ~64px the figure is
            # downscaled far enough that it would only alias.
            her = face.resize((w, h), Image.NEAREST if px > 64 else Image.LANCZOS)
            panel.paste(her, ((px - w) // 2, px - h - round(px * 0.06)), her)

            suffix = f"{size}x{size}" + ("@2x" if scale == 2 else "")
            panel.save(iconset / f"icon_{suffix}.png")
    print(f"  {iconset.relative_to(ROOT)}/  (10 sizes)")


def build_menubar(face: Image.Image) -> None:
    """Her outline as a template image: alpha only, colour discarded."""
    for scale, name in ((1, "menubar.png"), (2, "menubar@2x.png")):
        px = 18 * scale
        # Fit by height and keep the real aspect — squashing her into a square
        # loses the one thing that makes the shape legible this small.
        h = px
        w = max(1, round(face.width * h / face.height))
        small = face.resize((w, h), Image.LANCZOS)

        canvas = Image.new("RGBA", (px, px), (0, 0, 0, 0))
        canvas.paste(small, ((px - w) // 2, 0), small)
        # Threshold low: anti-aliased hair edges carry most of the silhouette.
        alpha = canvas.getchannel("A").point(lambda a: 255 if a > 60 else 0)

        out = Image.new("RGBA", (px, px), (0, 0, 0, 0))
        out.putalpha(alpha)
        out.save(OUT / name)
        print(f"  {(OUT / name).relative_to(ROOT)}  ({px}x{px}, figure {w}x{h})")


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    face = neutral_body()
    print(f"body_sprites/neutral.png cropped to {face.size}")
    build_app_icon(face)
    build_menubar(face)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
