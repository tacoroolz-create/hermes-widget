# Character pipeline

Multiple selectable characters for the widget, each bound to a Hermes profile or
backend. One character = one directory under `characters/`.

## Asset contract

A character is not usable until all of these exist. A partial character visibly
hops when an expression replaces the idle — feet-alignment against `neutral` is
what prevents it, and `tools_build_char.py` does it on every frame it writes.

| Asset | Size | Notes |
|---|---|---|
| `neutral/happy/sad/surprised/angry/thinking/excited/flustered.png` | 1024×1853 RGBA | feet-aligned to `neutral` |
| `idle_strip.png` | 1184×444 RGBA | 4 cells: open, shut, gaze-L, gaze-R |
| `portrait.png` | 4×2 sheet, 128px cells | head crops of the 8 emotions |

## Generation approach

**Revision to the sheet plan.** The existing character came from a 4×6 sheet
(`body_sprites/_source_sheet.png`, 768×1390 — cells of only ~192×232). SDXL on a
16GB M1 cannot hold a coherent 24-cell sheet at a per-cell resolution where faces
survive; pushing the canvas to ~1.9M pixels puts it ~1.8× over native and it
starts duplicating limbs and heads. So:

1. **txt2img** one hero neutral, full body, white background, 832×1216. Iterate
   seeds until the design is right. This is the only step that needs taste.
2. **img2img @ denoise 0.35–0.45** from the hero for each expression, plus one
   closed-eye frame as the blink donor. Low denoise keeps outfit, palette and
   proportions — consistency comes from the source image, not from a shared seed.
3. **RMBG** (the `ComfyUI-BRIA_AI-RMBG` node already installed) → alpha cutout.
4. **Upscale + foot-align** into the 1024×1853 frame — `tools_build_char.py`.
5. **Idle strip** — `--idle`, compositing eyes onto one base body so everything
   below the eyes stays bit-identical.
6. **Head crops** → the 4×2 portrait sheet, written by the same run.

Step 2 is what makes the idle strip possible: `--idle` only needs a blink donor
that roughly registers against the base, and low-denoise img2img produces
exactly that.

## The tool

`tools_build_char.py` is the generalization this document once called for: the
eye box, the head width, the portrait crop and the idle donors are all arguments
now, not constants tuned to one character. Run it with no arguments for the full
usage, and read the sections below before building anything — they are what the
three existing characters cost.

`characters.json` is the roster both front ends read: `app.js` over HTTP for the
chat portrait, `Sprite.swift` straight out of the bundle for the desktop sprite.
Adding a character is a manifest edit, never a code edit.

## The three characters

| Slug | Design | Idle animation |
|---|---|---|
| `vera` | dark-skinned girl, white dress, big puffy black hair | blink + gaze; hair is the silhouette, keep it still so the eyes read |
| `pip` | shiny golden robot, one glowing red eye, cute not scary | the single eye is a gift — animate brightness and iris slide rather than lids; optional antenna twitch |
| `ember` | wild-eyed wizard, red hair | wider blink, eyebrow raise; wild eyes mean the gaze frames can travel further |

Build order: `vera` first, then check whether the method is worth repeating.

## What building `vera` actually taught

Scripts live in the session scratchpad (`gen/`): `comfy.py` (driver), `prep.py`
(matte + framing), `build_char.py`, `build_idle2.py`, `build_portrait.py`.

- **Cost is ~5 min/image on this M1**, not the 2–4 I estimated. 832×1216 at 22–28
  steps runs ~8–10 s/iter. One character is 15–20 renders including rejects, so
  **1.5–2 h of GPU time**. That is the number that decides whether this scales.
- **Generate on a chroma background, not white.** RMBG cannot separate a white
  dress from a white backdrop — it made the whole figure semi-transparent. A flat
  chroma render keys exactly and RMBG becomes unnecessary.
- **Pick a chroma hue the character does not wear.** Green backdrop + green eyes
  punched 735 holes through her irises and the global despill turned what
  survived grey. Fixed with a hole-fill pass (anything enclosed by the character
  is the character) and edge-only despill — but `pip` and `ember` should just use
  magenta and skip the whole problem.
- **img2img at denoise 0.45 is the consistency knob.** Same seed, same base
  prompt, expression tags swapped: identical girl, dress, and pose, changed face.
  Higher drifts the character; lower will not move the mouth.
- **Fix the scale once from neutral.** Scaling each frame to a fixed height
  shrinks the body on arms-up poses, because raised arms grow the alpha bbox.
  One scale from neutral + per-frame foot alignment landed all nine frames within
  2px — tighter than the original character's own set.
- **The idle slide must exclude lashes.** Selecting the iris by contrast alone
  drags the lash line with it and tears the eye open. Dropping the darkest
  decile inside the eye box fixes it.
- **Expression sprites barely need to differ.** The widget's bounce, jump and
  recoil are CSS transforms. Only the face has to change.

## What building `pip` actually took

One hand-picked hero render, no ComfyUI pass at all — `tools_build_char.py` does
the whole character from that single image.

- **The white backdrop keyed fine here** because the flood fill starts at the
  corners: only background connected to an edge is cleared, so the white chest
  panel survives. The `vera` chroma lesson does not generalise — it was about
  RMBG, and RMBG is not in this path.
- **All eight expressions are the same PNG.** The bounce, jump, shake and colour
  shifts are CSS/CATransform; a robot's face does not move. Eight copies of one
  file beat eight code paths for "this character has fewer frames".
- **`idle_strip.png` is four identical cells.** No lids to blink, so the strip
  exists only to satisfy the neutral rule, and `tools_build_idle.py` — with its
  blue-iris and black-lash tests — is never invoked.
- **The idle is the lens glow instead**: `#body-glow` in style.css and
  `glowLayer` in SpriteWindow.swift, a radial gradient in screen blend mode
  swelling over 3.4s. Position, size and colour come from the `glow` block in
  characters.json, so any future character can have one; omit the block and the
  element has no size and paints nothing. The glow is a *child* of the sprite,
  not a sibling, so it rides the reaction transforms.

Open issue on `pip`: the expression sprites are placeholders. If he ever needs a
real reaction face, img2img from `neutral.png` per the `vera` recipe and drop
the copies.

## Re-posing `vera`, and what the backdrop keeps costing

Her neutral was replaced with a hand-on-hip pose:

    python3 tools_build_char.py <render> vera --neutral-only --enclosed

Three things this confirmed, none of them new:

- **The backdrop rule now has a third casualty.** Green backdrop ate her eyes,
  black backdrop ate her hair — the afro interior reads `(1,0,5)` against a
  `(0,0,0)` field with no continuous outline, so a corner flood fill walks
  straight through it and deletes the hair. Nothing recovers that; the
  information is not in the file. Magenta keyed cleanly on the first try.
- **Connectivity is the only reliable backdrop test.** `--enclosed` also clears
  backdrop-coloured pixels the fill cannot reach, which is what the triangle
  between her arm and her hip needs. It is opt-in because pip's chest panel is
  *pure white on a pure white backdrop* — colour cannot tell them apart, and the
  flag deletes it.
- **Stray decoration silently misregisters the body.** The render came with a
  loose sparkle beside her hip. Not backdrop, so keying kept it; it widened the
  alpha bbox and pulled her off centre. `largest_piece()` keeps only the mass
  connected to the topmost opaque row, which also swept up ~100 speckles of jpeg
  noise inside pip.

The seven reaction frames were re-rendered to match, and are registered against
that neutral:

    for s in happy angry flustered sad surprised thinking; do
        python3 tools_build_char.py ~/Downloads/$s.jpg vera --state $s
    done
    python3 tools_build_char.py ~/Downloads/excited.jpg vera \
        --state excited --head 168 --fit head --anchor head
    python3 tools_build_char.py vera --portrait

What that batch taught, none of it predicted by the `vera` notes above:

- **The renders were not all at one scale.** `sad`, `surprised` and `thinking`
  came back with the character ~24% larger than `neutral`. "Fix the scale once
  from neutral" assumes a consistent generator; measure per frame instead and be
  ready for the answer to differ.
- **Fitting on height and fitting on head width are both wrong, on different
  frames.** Height keeps the silhouette from popping — which is what the eye
  catches on a 212px sprite that swaps for 0.4s — but any pose with arms above
  the head grows the bbox and gets its body shrunk to compensate. Hence `--fit`,
  defaulting to height, with `excited` the one frame that needs `head`.
- **Head width has to be the widest contiguous run**, not the span from leftmost
  to rightmost pixel. On `excited` the span measures fist to fist: 307px against
  a real head of 168. Even the run measurement merges arm-hair-arm a few rows
  lower, which is what `--head` overrides — the number to pass is the one the
  frames that agree already print.
- **An airborne pose needs `--anchor head`.** Foot-aligning a jump to the floor
  line reads as a crouch. Anchoring by the head hangs her in the air, and a
  clamp stops the trailing leg being pushed off the bottom of the frame.
- **The portrait sheet is cropped per frame, from the frame's own head**, so the
  faces match cell to cell even though the bodies were fitted to height. Cells
  whose head measurement is wildly off the set's median fall back to it.

Still outstanding: the rebuilt `idle_strip.png` is four identical cells, so
**she does not blink**. That needs a shut-eye donor — the img2img blink frame
from the original recipe. The tool side is no longer the blocker:
`tools_build_char.py --idle` (added for `mubaba`, below) needs no iris test at
all, so her green eyes are not the problem `tools_build_idle.py` made them.
`neutral.orig.png` and friends hold the pre-swap art.

Open cosmetic issues on `vera`: white speckle fringing where the afro's fuzzy
edge meets the matte, and an odd orange mouth on `excited`.

## Re-posing `vera` from a pose sheet, and what "the same size" turned out to mean

An 8-up sheet of neutral poses replaced her idle, and the reaction frames were
re-registered against it:

    python3 tools_build_char.py <sheet> vera --sheet --order 4,2,3,1,8,7,5,6
    for s in happy angry flustered sad surprised thinking; do
        python3 tools_build_char.py ~/Downloads/$s.jpg vera --state $s --fit head
    done
    python3 tools_build_char.py ~/Downloads/excited.jpg vera \
        --state excited --fit head --head 176 --anchor head
    python3 tools_build_char.py vera --portrait

- **"Fit on height" was the thing making her look bigger.** `sad` and
  `surprised` came back with a head 15% larger *relative to the body* — a
  proportion drift, not a scale one, so no single scale matches both head and
  height. Matching height held the silhouette and inflated the head and the
  mass, which reads as a bigger character standing in the same box. Matching
  head width holds her one size and lets the height fall where the pose puts it:
  `sad` lands 12% shorter, which is correct, because she is hunched with her
  arms crossed. Height variation from a pose is expected; apparent size changing
  is the bug. `--fit head` is now the default choice for a reaction frame, not
  the exception for arms-up poses.
- **A geometric mean of the two scales is not the compromise it looks like.**
  Halving both errors gives a head 7% too big *and* a body 7% too short — two
  visible faults where head-fitting has one that reads as acting.
- **`--sheet` cells are fitted on head width for the same reason.** The sheet's
  second row was drawn 9% larger with longer legs. Foot-aligned and head-fitted,
  the size holds and the difference goes into a few px of head bob, which passes
  for weight shifting.
- **The strip is no longer four cells for everyone.** `idle` in characters.json
  carries `cells` and `anim`; app.js writes them as `--idle-cells`/`--idle-anim`
  and Sprite.swift reads the same block. Omit it and nothing changes — the other
  three characters still run the 4-cell `hermesIdle`, which is what keeps their
  eye-swap strips valid.
- **A whole-frame idle animates everything the generator redrew, not just the
  pose.** Her boots change design between the sheet's two rows — flat and
  slouchy in cells 0–3, heeled in cells 5–6. Cells 4–7 are usable but that swap
  is visible; `--order 4,2,3,1` alone gives a clean blink-only strip from the
  consistent row, at the cost of the weight shift. This is the trade `--idle`
  (eye swap, rock-steady body) exists to avoid, and why both paths are kept.

Still outstanding: `excited`'s head cannot be measured — raised arms merge with
her hair into one run at every row, so `--head 176` is eyeballed off the middle
run just before it merges. The white speckle fringing on the afro's edge is
unchanged.

## Clearing trapped backdrop without the render

The sheet build ran without `--enclosed`, so every gap the pose encloses kept
its backdrop: white in the wedge between her hand on her hip and her waist, and
a solid white slab between her legs in the crossed-leg cell. Only `neutral.png`
of that build survives as a full frame — the other seven idle cells exist only
inside the strip — so it could not simply be rebuilt.

    python3 tools_build_char.py vera --enclosed

`--enclosed` with just a slug fixes the frames on disk instead (`declog`). What
made it possible without the source:

- **Warmth separates them where connectivity no longer can.** The built frame
  has no corner left to read a backdrop colour from, but trapped backdrop is
  *neutral* — near-white with the channels together — and her own whites are
  not. Her dress is cream 247,238,221 and her sclera green-tinted 239,247,235.
  This is the same warmth `cutout` leans on; it is only stated as a colour here
  rather than inferred from what a flood fill could reach.
- **Colour alone still needs a size sieve.** A matte leaves stray white pixels
  all over a body, and clearing them punches pinholes. Eroding drops them, but
  it also trims a wedge to a stump and leaves a pale sliver in the seam — the
  artefact you started from. The mask is grown back inside itself until it
  stops changing, which drops the speckles and restores the gaps whole.
- **The guard is the point.** It refuses at 5% of the body. vera's worst frame
  is `thinking` at 2.4%; a character genuinely dressed in the backdrop colour —
  pip, whose chest panel is white on white — lands far above it and gets a
  loud failure rather than a body full of holes.
- **Frames are measured before any is written.** Half a character is worse than
  none, and `save`'s one-time `.orig.png` cannot undo a second pass.

What it does not fix: a 1–2px halo where the gap's edge was anti-aliased into
the line art, softened but not removed by the final dilation. Rebuilding from
the render with `--enclosed` still gives a cleaner edge; this is the repair for
when the render is gone.

## `mubaba`, and the hat that broke the portrait

A ginger wizard, arms folded, one pose — but unlike `pip` he blinks, because the
3×2 contact sheet he arrived on is an idle animation rather than six takes of
one drawing. The white backdrop keyed on the first try (his cream stars and trim
are enclosed, so a corner fill never reaches them; `--enclosed` would have eaten
them, and was not passed).

    python3 tools_build_char.py <forward> mubaba --head 490 --portrait-top 655
    python3 tools_build_char.py <shut> <gaze> mubaba --idle --eye 400,890,660,995

The one new thing: **a tall hat defeats the portrait crop in two places at
once.** Both are the same buried assumption — that the top of the silhouette is
the top of the head — and it holds for hair and fails for a cone.

- `head_metrics` takes the widest contiguous run in the top 18% of the figure.
  For a pointy hat that band is all cone, so it measured 214px against a real
  head-and-brim of ~600, and sized the cell to a fifth of the face.
- The crop anchors at `htop`, the hat tip. Even at the right width it would have
  started 300px above the eyes.

The median fallback cannot save it the way it saves an arms-up frame, because
every state is the same PNG — the set agrees, and the set is wrong. So
`--portrait-top <y>` joins `--head` as an explicit operator override: the row of
the registered frame the crop starts at. Auto behaviour is unchanged, which is
what keeps `vera`'s portraits where they are.

Sizing came from eyeballing crop boxes against the registered neutral, not from
the render — his brim is at y≈820 in the 1024×1853 frame, the beard ends ≈1030.
Anything narrower than side 600 clips the brim; anything above top ~700 is hat.

### Reading an idle sheet, and what it will not contain

Measuring the six cells first is what made the rest cheap. Registering each
against the neutral and diffing them says plainly which is which — and says it
against a generator that will not label its own frames:

| Cell | Iris shift vs forward | Verdict |
|---|---|---|
| top-left | L +1, R +6 | forward |
| **top-middle** | reference | **forward — the base** |
| **top-right** | L +5, R +10 | **glance right** |
| bottom-left | eyes shut | blink |
| **bottom-middle** | eyes shut | **blink — the donor** |
| bottom-right | — | unusable, see below |

Three things this settled:

- **Playing the cells as frames is not an option.** The robe stars, the trim and
  the hat brim are redrawn on every cell — an alpha diff lights up the entire
  figure, not just the face. Only the eye rectangle can come from a donor. This
  is the same conclusion `tools_build_idle.py` reached for the built-in
  character, arrived at from a different sheet. It is a conclusion about
  *sheets*, not about whole frames: the built-in character's idle now does play
  frames, off a video clip where consecutive frames are consecutive renders of
  one moment rather than independent redraws (`tools_build_video_idle.py`).
- **The sheet has no leftward glance.** Six cells, and the eyes only ever sit
  forward or right. Cell 6 measures as a strong left glance until you notice its
  face is at a different scale — the alignment search runs to the end of its
  range and the composite tears. So cell 2 is cell 3 **mirrored**, about a
  measured symmetry axis (x=514, not the frame centre; a generated face is never
  quite symmetric). The CSS holds the two gaze cells back to back, so leaving
  them identical would read as a stall.
- **Alignment must exclude the eye box it is about to replace**, or a shut eye
  gets dragged sideways until it best resembles an open one. `register` gets the
  donors within a few px; the search only has to clean up the residual.

The cost of the whole character was minutes, not the 1.5–2h of GPU the `vera`
recipe needs — the art already existed. The work was measurement.
