#!/usr/bin/env python3
"""Self-check for tools_build_char.py's matte and registration — run: python3 test_build_char.py

Every case here is a mistake that already shipped once. The matte is the part of
the character pipeline with no visual test in CI, and its failures are quiet: a
deleted chest panel or a body nudged 15px off centre both still produce a
perfectly valid PNG.
"""

# macOS ships Python 3.9, and it is the interpreter the bundled serve.py
# runs this with. `X | None` in an annotation is evaluated at def time there
# and raises TypeError; this defers every annotation to a string instead.
from __future__ import annotations

import statistics
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw

import tools_build_char as t
import tools_build_video_idle as v

TMP = Path(tempfile.mkdtemp())


def figure(size=(200, 400), backdrop=(169, 27, 101)):
    """A blob with an enclosed pocket of backdrop and a same-colour-as-backdrop patch."""
    im = Image.new("RGB", size, backdrop)
    d = ImageDraw.Draw(im)
    d.rectangle((60, 40, 140, 360), fill=(200, 180, 160))       # body
    d.rectangle((90, 100, 110, 200), fill=backdrop)             # enclosed pocket
    return im


def test_flood_fill_keeps_enclosed_backdrop_by_default():
    a = t.cutout(figure(), enclosed=False).getchannel("A")
    assert a.getpixel((100, 150)) == 255, "pip's white-on-white chest panel must survive"
    assert a.getpixel((5, 5)) == 0, "edge-connected backdrop must be cleared"


def test_enclosed_flag_clears_the_pocket():
    a = t.cutout(figure(), enclosed=True).getchannel("A")
    assert a.getpixel((100, 150)) == 0, "the arm/hip gap must be cleared with --enclosed"
    assert a.getpixel((70, 150)) == 255, "the body must not be"


def built_frame(body=(247, 238, 221)):
    """A cut-out frame with backdrop still trapped in it, plus a speckle in the body.

    What `declog` is handed: no backdrop left to read a corner from, one gap the
    corner fill could never reach, and the stray white pixels a matte always
    leaves behind — which are the reason the colour test alone is not enough.

    The gap is a wedge tapering to a point, which is the shape a hand on a hip
    actually encloses, and 2% of the body — the range a real one occupies: vera's
    arm/hip gap is 0.6% of her neutral and the one between her crossed legs 2.4%.
    A character actually dressed in the backdrop colour lands two orders up.
    """
    im = Image.new("RGBA", (200, 400), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.rectangle((60, 40, 140, 360), fill=body + (255,))          # cream dress
    d.polygon([(92, 100), (108, 100), (100, 170)],               # trapped backdrop
              fill=(255, 255, 255, 255))
    d.point((75, 300), fill=(254, 255, 254, 255))                # matte speckle
    return im


def test_declog_clears_the_trapped_gap_but_not_the_cream_body():
    a = t.declog(built_frame())[0].getchannel("A")
    assert a.getpixel((100, 150)) == 0, "the trapped backdrop must go"
    assert a.getpixel((70, 150)) == 255, "cream is not neutral white — the dress must stay"


def test_declog_clears_a_gap_all_the_way_into_its_point():
    """Eroding the mask to drop speckles also trims a wedge to a stump, and the
    couple of pixels left in the seam are exactly the artefact being removed.
    Reconstructing is what puts the tapered end back."""
    a = t.declog(built_frame())[0].getchannel("A")
    assert a.getpixel((100, 165)) == 0, "the tip of the wedge survived as a pale sliver"


def test_declog_does_not_punch_a_pinhole_for_every_speckle():
    """Dilating the mask is what kills the white ring around a cleared gap, so a
    1px speckle left in it would come back as a 3x3 hole in the middle of a dress."""
    a = t.declog(built_frame())[0].getchannel("A")
    assert a.getpixel((75, 300)) == 255, "a speckle became a hole — the mask was not opened"


def test_declog_reports_enough_to_refuse_a_character_who_wears_white():
    """pip's chest panel is the case this must not silently eat."""
    _, share = t.declog(built_frame(body=(255, 255, 255)))
    assert share > t.CLOG, f"an all-white character measured {share:.0%} — the guard will not trip"
    assert t.declog(built_frame())[1] < t.CLOG, "a normal frame must not trip the guard"


def test_stray_decoration_does_not_drag_the_body_off_centre():
    im = figure()
    ImageDraw.Draw(im).ellipse((170, 300, 185, 315), fill=(255, 120, 200))  # a sparkle
    x0, _, x1, _ = t.cutout(im, enclosed=True).getchannel("A").getbbox()
    assert (x0, x1) == (60, 141), f"sparkle survived into the bbox: {(x0, x1)}"


def test_register_puts_the_feet_on_the_shared_baseline():
    out = t.register(t.cutout(figure(), enclosed=True))
    x0, y0, x1, y1 = out.getchannel("A").getbbox()
    assert out.size == t.FRAME
    # 1px of slop: the scale factor is a float and both edges get rounded.
    assert abs(y0 - t.BBOX[0]) <= 1 and abs(y1 - t.BBOX[1]) <= 2, \
        f"off the shared baseline {t.BBOX}: {(y0, y1)}"
    assert abs((x0 + x1) // 2 - t.FRAME[0] // 2) <= 1, "not horizontally centred"


def test_a_backdrop_the_character_wears_is_rejected_not_shipped():
    """Black backdrop + black hair: the failure must be loud, not a bald character."""
    im = Image.new("RGB", (200, 400), (0, 0, 0))
    ImageDraw.Draw(im).rectangle((60, 40, 140, 360), fill=(1, 0, 5))
    try:
        t.cutout(im, enclosed=False)
    except SystemExit as e:
        assert "magenta" in str(e)
        return
    raise AssertionError("keying away the whole character should raise")


def poser(head_w=40, arms_up=False, airborne=False, size=(200, 400), backdrop=(169, 27, 101)):
    """A stick figure with a measurable head, optionally with raised arms."""
    im = Image.new("RGB", size, backdrop)
    d = ImageDraw.Draw(im)
    top, skin = 60, (200, 180, 160)
    if arms_up:  # two thin runs either side of the head, reaching above it, and
                 # joined to the torso — a floating limb is not a pose, it is a bug
        d.rectangle((100 - head_w, top - 30, 100 - head_w + 8, top + 130), fill=skin)
        d.rectangle((100 + head_w - 8, top - 30, 100 + head_w, top + 130), fill=skin)
        d.rectangle((100 - head_w, top + 122, 100 + head_w, top + 130), fill=skin)
    d.ellipse((100 - head_w // 2, top, 100 + head_w // 2, top + head_w), fill=skin)
    d.rectangle((85, top + head_w, 115, 340 - (60 if airborne else 0)), fill=skin)
    return im


def test_head_width_ignores_raised_arms():
    plain = t.head_metrics(t.cutout(poser(), enclosed=True).getchannel("A"))
    raised = t.head_metrics(t.cutout(poser(arms_up=True), enclosed=True).getchannel("A"))
    assert abs(plain[0] - raised[0]) <= 2, \
        f"arms measured as head width: {plain[0]} vs {raised[0]} — a fist-to-fist span"


def test_a_frame_rendered_larger_still_registers_to_the_same_body():
    ref = t.register(t.cutout(poser(), enclosed=True))
    ref.save(TMP / "neutral.png")
    big = poser(head_w=52, size=(240, 480))  # same character, generator zoomed in
    got = t.register(t.cutout(big, enclosed=True), t.reference(TMP / "neutral.png"))
    a, b = ref.getchannel("A").getbbox(), got.getchannel("A").getbbox()
    # A few px of slop: LANCZOS leaves a faint fringe and the bbox counts it.
    assert abs((b[3] - b[1]) - (a[3] - a[1])) <= 8, "height did not match the neutral"
    assert abs(b[3] - a[3]) <= 8, "feet did not land on the neutral's floor line"


def test_fit_head_is_what_survives_an_arms_up_pose():
    ref = t.register(t.cutout(poser(), enclosed=True))
    ref.save(TMP / "neutral.png")
    art = t.cutout(poser(arms_up=True), enclosed=True)
    by_height = t.register(art, t.reference(TMP / "neutral.png"), fit="height")
    by_head = t.register(art, t.reference(TMP / "neutral.png"), fit="head")
    want = t.head_metrics(ref.getchannel("A"))[0]
    assert abs(t.head_metrics(by_head.getchannel("A"))[0] - want) <= 6, "fit=head changed head size"
    assert t.head_metrics(by_height.getchannel("A"))[0] < want - 6, \
        "fit=height should shrink an arms-up pose — that is why fit=head exists"


def test_anchor_head_leaves_an_airborne_pose_off_the_floor():
    ref = t.register(t.cutout(poser(), enclosed=True))
    ref.save(TMP / "neutral.png")
    art = t.cutout(poser(airborne=True), enclosed=True)
    # fit=head, as an airborne frame must use: fit=height would stretch her back
    # to full height and then the two anchors would agree.
    feet = t.register(art, t.reference(TMP / "neutral.png"), anchor="feet", fit="head")
    head = t.register(art, t.reference(TMP / "neutral.png"), anchor="head", fit="head")
    floor = ref.getchannel("A").getbbox()[3]
    assert abs(feet.getchannel("A").getbbox()[3] - floor) <= 8, "anchor=feet must plant her"
    assert head.getchannel("A").getbbox()[3] < floor - 10, "anchor=head must leave her airborne"


def test_nothing_is_ever_pushed_off_the_bottom_of_the_frame():
    ref = t.register(t.cutout(poser(), enclosed=True))
    ref.save(TMP / "neutral.png")
    # A head far above the body: anchoring by head would shove the feet past 1853.
    art = t.cutout(poser(head_w=20), enclosed=True)
    got = t.register(art, t.reference(TMP / "neutral.png"), anchor="head", fit="head")
    assert got.getchannel("A").getbbox()[3] <= t.FRAME[1], "a foot was amputated by the frame edge"


def test_idle_cell_matches_the_css_box():
    """The cell holds the whole 1024x1853 frame, so the feet land where CSS puts
    them — not on the cell floor. Getting this wrong makes the neutral sprite sit
    at a different height than every reaction frame, i.e. off its own shadow."""
    frame = t.register(t.cutout(figure(), enclosed=True))
    cell = t.fit_cell(frame, t.CELL)
    assert cell.size == t.CELL
    _, _, _, y1 = cell.getchannel("A").getbbox()
    want = t.BBOX[1] * (t.CELL[1] / t.FRAME[1])
    assert abs(y1 - want) <= 2, f"feet at {y1} in the cell, want ~{want:.0f}"


def test_portrait_overrides_beat_a_hat_that_defeats_the_measurement():
    """A pointy hat makes htop the cone tip and head_metrics the cone width, so
    the auto crop is a portrait of the hat. mubaba's flags must escape it."""
    hatted = t.register(t.cutout(poser(head_w=20), enclosed=True))  # narrow "cone" on top
    for name in t.PORTRAIT_ORDER:
        hatted.save(TMP / f"{name}.png")
    t.build_portrait(TMP, head=200, ptop=900)
    cell = Image.open(TMP / "portrait.png").crop((0, 0, t.PORTRAIT_CELL, t.PORTRAIT_CELL))
    side = round(200 * 1.35)
    hcx = t.head_metrics(hatted.getchannel("A"))[2]
    want = hatted.crop((hcx - side // 2, 900, hcx - side // 2 + side, 900 + side)) \
                 .resize((t.PORTRAIT_CELL, t.PORTRAIT_CELL), Image.LANCZOS)
    assert cell.tobytes() == want.tobytes(), \
        "--head/--portrait-top did not reach the crop — the sheet is still hat"


def idle_fixture():
    """A registered neutral on disk, plus two donors that differ only at the eyes."""
    base = t.register(t.cutout(poser(), enclosed=True))
    base.save(TMP / "neutral.png")
    hw, htop, hcx = t.head_metrics(base.getchannel("A"))
    eye = (hcx - 30, htop + 40, hcx + 30, htop + 90)
    donors = []
    for fill in ((255, 0, 0, 255), (0, 0, 255, 255)):
        d = base.copy()
        ImageDraw.Draw(d).rectangle((eye[0] + 6, eye[1] + 6, eye[2] - 6, eye[3] - 6), fill=fill)
        donors.append(d)
    return base, donors, eye


def test_idle_frames_share_one_body_to_the_pixel():
    """The whole point of the swap: a generated sheet redraws the body on every
    cell, and playing those as frames strobes. Only the eyes may move."""
    _, (shut, gaze), eye = idle_fixture()
    t.build_idle(TMP, shut, gaze, eye)
    strip = Image.open(TMP / "idle_strip.png")
    w = strip.width // 4
    assert (strip.width, strip.height) == (t.CELL[0] * 4, t.CELL[1])
    cells = [strip.crop((i * w, 0, (i + 1) * w, strip.height)) for i in range(4)]
    s = t.CELL[1] / t.FRAME[1]
    ox = (t.CELL[0] - round(t.FRAME[0] * s)) // 2
    box = (round(eye[0] * s) + ox - 3, round(eye[1] * s) - 3,
           round(eye[2] * s) + ox + 3, round(eye[3] * s) + 3)
    for i in (1, 2, 3):
        d = ImageChops.difference(cells[0].convert("RGB"), cells[i].convert("RGB"))
        total = sum(v * n for v, n in enumerate(d.convert("L").histogram()))
        inside = sum(v * n for v, n in enumerate(d.crop(box).convert("L").histogram()))
        assert total - inside == 0, f"cell {i} changed the body outside the eyes by {total - inside}"
        assert inside > 0, f"cell {i} is identical to the open frame — no animation"


def test_the_two_gaze_cells_are_not_the_same_frame():
    """CSS holds cell 2 and cell 3 back to back, so a duplicate reads as a stall.
    Sheets only ever come back with one look-aside; cell 2 is cell 3 mirrored."""
    _, (shut, gaze), eye = idle_fixture()
    t.build_idle(TMP, shut, gaze, eye)
    strip = Image.open(TMP / "idle_strip.png").convert("RGB")
    w = strip.width // 4
    left, right = (strip.crop((i * w, 0, (i + 1) * w, strip.height)) for i in (2, 3))
    assert ImageChops.difference(left, right).getbbox() is not None, \
        "gaze-left and gaze-right are the same image"


def contact_sheet(backdrop=(169, 27, 101)):
    """Two rows of three, the second row drawn larger — and numbered like a real one.

    The second row is what the sheet path exists to survive: a generator rarely
    holds one scale across a whole sheet, and the labels underneath are separate
    pieces that must not be mistaken for figures.
    """
    im = Image.new("RGB", (660, 900), backdrop)
    d = ImageDraw.Draw(im)
    for row, (top, h, w) in enumerate([(30, 300, 60), (480, 360, 72)]):
        for col in range(3):
            cx = 110 + col * 220
            d.ellipse((cx - w // 2, top, cx + w // 2, top + w), fill=(200, 180, 160))   # head
            d.rectangle((cx - w // 3, top + w, cx + w // 3, top + h), fill=(200, 180, 160))
            d.text((cx, top + h + 12), str(row * 3 + col + 1), fill=(0, 0, 0))
    return im


def test_split_sheet_finds_every_figure_and_drops_the_labels():
    got = t.split_sheet(t.cutout(contact_sheet(), enclosed=False, pieces=True))
    assert len(got) == 6, f"expected 6 figures, got {len(got)} — labels counted as figures?"


def test_split_sheet_returns_reading_order_not_topmost_first():
    """Row 2 is drawn taller, so sorting on y0 alone would interleave the rows."""
    got = t.split_sheet(t.cutout(contact_sheet(), enclosed=False, pieces=True))
    heads = [t.head_metrics(f.getchannel("A"))[0] for f in got]
    assert max(heads[:3]) < min(heads[3:]), \
        f"rows came back interleaved: head widths {heads}"


def test_a_sheet_row_drawn_larger_does_not_make_the_character_grow():
    """The whole point of head-fitting the cells: one size across the strip."""
    out = TMP / "sheetchar"
    out.mkdir(exist_ok=True)
    t.build_sheet_idle(out, t.cutout(contact_sheet(), enclosed=False, pieces=True),
                       [1, 2, 3, 4, 5, 6])
    strip = Image.open(out / "idle_strip.png")
    assert strip.width == t.CELL[0] * 6, f"strip is {strip.width}px, not 6 cells"
    heads = []
    for i in range(6):
        cell = strip.crop((i * t.CELL[0], 0, (i + 1) * t.CELL[0], strip.height))
        heads.append(t.head_metrics(cell.getchannel("A"))[0])
    assert max(heads) - min(heads) <= 3, \
        f"cells are not one size: head widths {heads} — the second row was drawn 20% larger"


def test_cutout_still_drops_stray_pieces_when_not_a_sheet():
    """`pieces=True` is opt-in; the single-figure path must keep discarding sparkles."""
    im = figure()
    ImageDraw.Draw(im).ellipse((170, 300, 185, 315), fill=(255, 120, 200))
    kept = t.cutout(im, enclosed=False).getchannel("A")
    assert kept.getpixel((177, 307)) == 0, "a sparkle survived the single-figure cutout"
    assert t.cutout(im, enclosed=False, pieces=True).getchannel("A").getpixel((177, 307)) == 255, \
        "pieces=True must keep it — that is the whole difference"


def clip(travel, toes):
    """A stance whose feet are planted, translated by `travel[k]` px per frame.

    `toes[k]` shortens the left boot, which is what a real clip does when she
    rolls onto a toe — the contact patch changes shape while the foot has not
    gone anywhere. It is the thing that makes a footprint centroid useless.
    """
    out = []
    for dx, toe in zip(travel, toes):
        a = Image.new("L", t.CELL, 0)
        d = ImageDraw.Draw(a)
        d.rectangle((110 + dx, 120, 180 + dx, 380), fill=255)          # body
        d.rectangle((110 + dx, 380, 135 + dx, 430 - toe), fill=255)    # left boot
        d.rectangle((155 + dx, 380, 180 + dx, 430), fill=255)          # right boot
        out.append(a)
    return out


def test_plant_measures_travel_and_not_the_contact_patch():
    travel = [0, 1, 2, 3, 4, 3, 2, 1, 0, 0]
    got = [ox for ox, _ in v.drift(clip(travel, [0, 0, 0, 40, 40, 40, 0, 0, 0, 0]))]
    mid = statistics.median_low(travel)
    assert got == [x - mid for x in travel], \
        f"travel {travel} with a toe lifting measured as {got} — a centroid would swing here"


def test_replant_puts_every_cell_back_on_one_spot():
    strip = Image.new("RGBA", (t.CELL[0] * 6, t.CELL[1]), (0, 0, 0, 0))
    for n, a in enumerate(clip([0, 1, 2, 3, 2, 1], [0, 0, 30, 30, 0, 0])):
        strip.paste(Image.merge("RGBA", (a, a, a, a)), (n * t.CELL[0], 0))
    out = TMP / "plant"
    out.mkdir(exist_ok=True)
    strip.save(out / "idle_strip.png")
    v.replant(out)
    done = Image.open(out / "idle_strip.png").getchannel("A")
    heels = {done.crop((n * t.CELL[0], 0, (n + 1) * t.CELL[0], t.CELL[1])).getbbox()[2]
             for n in range(6)}
    assert len(heels) == 1, f"the right boot ends at {sorted(heels)} — the slide is still there"


if __name__ == "__main__":
    failed = 0
    for name, fn in sorted(vars().copy().items()):
        if name.startswith("test_"):
            try:
                fn()
                print(f"ok    {name}")
            except AssertionError as e:
                failed += 1
                print(f"FAIL  {name}: {e}")
    print("all passed" if not failed else f"{failed} failed")
    sys.exit(1 if failed else 0)
