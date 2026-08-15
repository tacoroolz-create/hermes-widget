# Hermes Widget — Scope & Handoff

> **Historical. Do not read this as current.**
>
> This is the plan the widget was built from, written 2026-08-04, kept for one
> reason: **§4.1 and §4.2 are the only record of the measured sprite geometry**
> — the registration table, the alpha bboxes, the foot line — and `Sprite.swift`,
> `ChatWindow.swift` and `ProxyProcess.swift` cite its section numbers in their
> comments. Everything else here has been superseded, and three parts of it were
> simply wrong; `WIDGET.md` documents which.
>
> **For what the widget actually is, read [WIDGET.md](WIDGET.md).**

Handoff for building a macOS desktop-pet widget from the Hermes Skin web app.
§4 contains findings that change what you'd otherwise build.

**Status: built.** See `WIDGET.md` for what shipped, how to build it, and the
three places this plan met reality and lost — most importantly §4.3's area,
where a hidden `WKWebView` turns out to suspend itself, which moves proactive
push out of the page and into the host process.

---

## 1. The ask

A desktop widget on macOS (M1, Apple Silicon) where:

- The full-body sprite is on screen at all times, playing its neutral idle
  animation.
- Clicking the sprite opens a chat window beside it, in the same PS1/FF visual
  style, with a simple message box at the bottom. Clicking again closes it.
- When a message arrives while the chat is hidden, the sprite shows a
  comic-style speech bubble saying "Hey".
- There's a menu bar icon.
- The sprite keeps all the reactions and emotions it has in the web app.

### Decisions already locked

| Question | Answer |
|---|---|
| Bubble trigger | **Both** — replies that land while hidden, *and* proactive agent-initiated messages |
| Menu bar vs Dock | **Menu bar only** (`LSUIElement`, no Dock icon) |
| Relationship to web app | **Fork** — separate repo, both stay alive |
| Stack | **Swift hybrid** (see §3) |

---

## 2. What already exists

This repo is a static HTML/CSS/JS front-end plus a Python proxy. No build step,
no npm, no dependencies outside the Python stdlib.

```
index.html          168 lines   chat shell + config panel
app.js              895 lines   config, SSE streaming, markdown, expression engine
style.css          1215 lines   the entire PS1 look
serve.py            ~370 lines  static server + authenticated /v1 proxy + /api/* discovery
tools_build_video_idle.py       rebuilds idle_strip.png from a green-screen clip
tools_build_idle.py 180 lines   the older 4-cell eye swap, off the raw character sheet
body_sprites/                   9 sprite PNGs (see §6)
```

`README.md` is thorough and current. Read it too — especially the "Idle
animation" section, which explains the pixel-offset hazard that §4.1 says you
get to delete.

### What ports for free

- **The expression engine.** `detectExpression()` (app.js:166) scans streaming
  text for emoji, kaomoji, then text patterns, and returns one of 8 emotions.
  `setPortraitExpression()` (app.js:83) applies it. This logic is untouched by
  the port — only its *output side* changes from a CSS class swap to a bridge
  message.
- **Streaming, markdown rendering, slash commands, the config panel.**
- **`serve.py`.** Spawned as a child process in v1.

---

## 3. Architecture: Swift hybrid

Native AppKit shell, WKWebView for the chat only.

```
┌─ Sprite window ────────┐      ┌─ Chat window ──────────────┐
│ borderless NSWindow    │      │ opaque NSWindow            │
│ isOpaque = false       │◄────►│ WKWebView                  │
│ level = .floating      │ IPC  │   index.html (forked)      │
│ CALayer + contentsRect │      │   style.css / app.js       │
│ 8 CAKeyframeAnimations │      └────────────────────────────┘
└────────────────────────┘                    │
         │                                    ▼
   NSStatusItem                        serve.py (child proc)
   (menu bar)                                 │
                                              ▼
                                     Hermes API :8642
```

**Bridge**: `app.js` posts to
`window.webkit.messageHandlers.sprite.postMessage({expr: 'happy'})` at the point
where it currently swaps a class. Swift drives the layer. Reverse direction is
`evaluateJavaScript`.

**Speech bubble** is its own tiny borderless `NSWindow`, positioned relative to
the sprite's head — so it can float outside the sprite window's bounds, which a
DOM element could not.

### Why this stack

The sprite and the chat want opposite technologies. The sprite is four PNGs and
a step animation that needs to composite against an arbitrary desktop, 24/7,
with a non-rectangular hit region. That's trivially native. The chat is 1215
lines of hand-tuned CSS that would be miserable to rewrite. So: native sprite,
webview chat.

Three problems from the naive Electron plan stop existing:

1. **Mouse pass-through.** The sprite window is sized to the sprite, and
   per-pixel alpha hit testing is native. No `setIgnoreMouseEvents` +
   `elementFromPoint` + IPC dance.
2. **Click-vs-drag.** `window.performDrag(with: event)` — one line, OS-native
   semantics. (In a webview, `-webkit-app-region: drag` swallows clicks, so
   click-to-open and drag-to-move fight each other and you hand-roll the
   disambiguation.)
3. **The pixel-rounding shudder.** See §4.1.

Two things get better rather than merely equal: a real `NSStatusItem` template
image is correct in light/dark and in Menu Bar 2 spacing; and the bubble can
escape the parent window rect.

### Alternatives, and why they lost

| | Bundle | RAM idle | Cold start | Effort | Verdict |
|---|---|---|---|---|---|
| Electron | ~180MB | ~200MB | ~1.2s | 2–3 days | Fallback if Phase 0 fails |
| Tauri v2 | ~10MB | ~70MB | ~0.4s | 3–4 days | **Dropped** |
| **Swift hybrid** | ~3MB | ~60MB | instant | **~5 days** | **Chosen** |
| Full native rewrite | ~3MB | ~50MB | instant | 2–3 weeks | Dropped |

**Tauri was dropped** because it uses the same WKWebView that Swift would, so it
inherits every WebKit rendering question, but interposes a Rust abstraction at
exactly the moments you need direct `NSWindow` access (window level, collection
behavior, per-pixel hit testing). You'd pay a Rust ramp to get *less* control
than Swift gives free. It's the right call when you want cross-platform — you
don't.

**Full native rewrite was dropped** because it discards the markdown renderer,
SSE client, config panel, and all the CSS to gain nothing the hybrid doesn't
already have.

**Electron stays on the bench** as the known-good fallback. If Phase 0 shows the
sprite doesn't feel right natively, fall back — the phase plan is structured so
that costs one day, not a week.

---

## 4. Findings from the audit

Three things found while scoping that you need before you start.

### 4.1 The pixel-shudder hack does not need porting — it evaporates

`README.md` carries a 12-line warning about keeping sprite frame offsets as
exact pixels (`-256px`, not `33.333%`), because a 0.0026px error re-rounds
hundreds of body pixels and the character visibly shudders.

That hazard is **not inherent to the art**. It's an artifact of animating
sprites via `background-position` on a downscaled image with
`image-rendering: pixelated` — the assets are 2:1 oversized for their display
box even at Retina, so nearest-neighbor sampling amplifies subpixel offset
error.

`CALayer.contentsRect` addresses frames in normalized coordinates and samples
exactly at any scale factor. The problem doesn't get ported; it disappears.

This is the single strongest technical argument for going native, and it's
measurable rather than theoretical.

### 4.2 `flustered.png` is mis-registered — a real bug, present in the web app today

Measured alpha bounding boxes for all 9 sprite states, projected into the
256×384 on-screen box the CSS renders them at:

| state | x0 | x1 | top | bottom | w | h | centre-x |
|---|---|---|---|---|---|---|---|
| idle (cell 0) | 80.4 | 179.0 | 114.2 | 373.6 | 98.6 | 259.5 | 129.7 |
| neutral | 81.0 | 178.4 | 112.3 | 374.1 | 97.4 | 261.7 | 129.7 |
| happy | 48.8 | 211.1 | 117.5 | 379.6 | 162.3 | 262.1 | 130.0 |
| sad | 77.8 | 175.7 | 112.3 | 374.1 | 97.8 | 261.7 | 126.8 |
| surprised | 62.5 | 196.6 | 115.8 | 381.3 | 134.1 | 265.5 | 129.6 |
| angry | 81.0 | 178.4 | 111.7 | 372.8 | 97.4 | 261.1 | 129.7 |
| thinking | 81.6 | 184.8 | 105.1 | 380.5 | 103.2 | 275.4 | 133.2 |
| excited | 77.8 | 175.7 | 111.9 | 372.8 | 97.8 | 260.9 | 126.8 |
| **flustered** | **37.0** | **140.8** | **161.6** | 373.0 | 103.8 | **211.4** | **88.9** |

Good news: **idle matches neutral within ~2px** on every edge. That was measured
of the 4-cell strip, which shared neutral's body outright; the clip that
replaced it is registered to the same feet and the same total height, and holds
the figure inside ±3px of those numbers across all 40 cells. Either way the
idle→emotion transition is clean for 7 of 8 states.

Bad news: **`flustered` sits ~41px left and ~50px lower than every other
state.** When the blush emotion fires, the character jumps left and appears to
shrink. Inside the web app's dark panel this may read as "she recoiled" and go
unnoticed; on a transparent desktop overlay, with a shadow ellipse pinned to the
box bottom, she will visibly teleport off her own shadow.

Fix by re-cropping `flustered.png` to match the neutral registration, or by
carrying a per-state offset table in Swift. **Re-crop the asset** — one source
of truth beats a table of magic numbers.

Minor, probably ignorable: `thinking`, `happy`, and `surprised` have bottoms
~6px lower than neutral's 374.1. `happy` and `surprised` have jump animations
anyway.

Regenerate these numbers any time with the snippet in §6.

### 4.3 Latent bug at app.js:91 that will bite in Phase 2

```js
function setPortraitExpression(expr) {
  ...
  const el = document.getElementById('portrait-sprite');
  if (!el) return;              // ← returns before the body sprite is touched
  ...
  const body = document.getElementById('body-sprite');
```

The widget's chat window drops the small portrait frame (the full body is the
point). The moment `#portrait-sprite` is absent, every emotion stops reaching
the body sprite and it sits on neutral forever.

Two-line fix — guard the portrait block instead of early-returning — but it will
present as "the port broke the sprite" if you don't know to look.

---

## 5. Phase plan

~5 days total.

### Phase 0 — De-risk (1 day) · **GO/NO-GO**

Sprite window alone. No chat, no webview, no networking.

- Borderless `NSWindow`: `isOpaque = false`, `backgroundColor = .clear`,
  `level = .floating`,
  `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`
- `CALayer` idle animation from `idle_strip.png` via `contentsRect`
- Per-pixel alpha hit testing
- `performDrag(with:)` for repositioning
- `NSStatusItem` in the menu bar

**Exit criteria**: the idle animation looks at least as good as the web app at
1x and 2x, dragging feels native, and clicks on transparent pixels fall through
to whatever is behind. If any of those fail, stop and fall back to Electron —
you've spent one day.

### Phase 1 — Chat (1 day)

- `WKWebView` window loading the forked `index.html`
- Spawn `serve.py` as a child process; kill on quit
- Sprite click toggles the chat
- Position beside the sprite, clamped to `NSScreen.visibleFrame`, flipping side
  when it would go offscreen

### Phase 2 — Bridge (1 day)

- `WKScriptMessageHandler` for `expr` messages from `app.js`
- Port the 8 emotion animations from CSS keyframes to `CAKeyframeAnimation` on
  `transform` (~60 lines for all of them, GPU-composited)
- **Fix app.js:91** (§4.3)
- **Fix `flustered.png` registration** (§4.2)
- Verify all 8 emotions plus the idle return

### Phase 3 — Bubble + push (1–1.5 days)

- Bubble as its own borderless `NSWindow` with a comic tail, anchored to the
  sprite's head, auto-dismissing
- Fires on reply-while-hidden — no backend change needed
- Fires on proactive push — **needs a new SSE endpoint in `serve.py`**

⚠️ **The push half depends on something outside this repo**: how Hermes
originates an unprompted message. Today the app only receives text in response
to something the user sent. Confirm the Hermes-side story *before* Phase 3
starts; if it's not there, ship reply-while-hidden (which is most of the value)
and treat push as its own project.

### Phase 4 — Ship (½ day)

- `.icns` app icon, menu bar template image (16/32px, cropped from the portrait)
- `LSUIElement = true` — menu bar only, no Dock icon
- Launch at login via `SMAppService`
- arm64 build. Unsigned is fine for personal use (right-click → Open once);
  signing + notarization is ~2 extra days and only needed to hand it to someone
  else.

### Later, optional — drop the Python dependency

`WKURLSchemeHandler` serves assets from the app bundle and `URLSession` does the
Hermes proxy + SSE passthrough in Swift (~100 lines), replacing `serve.py` in
the shipped app. Result: a `.app` that runs with no "install Python 3 first."

**Do not do this in v1.** Spawn `serve.py`. Noted here so it isn't rediscovered.

---

## 6. Reference

### Fork the repo

Keeps history, no shared-CSS constraint, cherry-pick sprite fixes both ways:

```bash
git clone "/Users/clockworkwellness/Hermes Skin" ~/hermes-widget
```

### Run the web app (baseline to compare against)

```bash
python3 serve.py
```

Serves on `http://127.0.0.1:8766/`, proxies `/v1/*` to Hermes on
`http://127.0.0.1:8642`. Needs a Hermes Agent API server already running.

### Sanity-check serve.py's config discovery

```bash
python3 test_serve.py
```

### Sprite assets

| file | source px | notes |
|---|---|---|
| `idle_strip.png` | 11840×444 | 40 cells of 296×444, one whole frame each |
| `neutral.png` and 7 others | 1024×1853 | one per emotion |
| `_source_sheet.png` | 768×1390 | raw sheet, input to `tools_build_idle.py` |

All have alpha. Rendered into a 256×384 CSS box — emotions via
`background-size: contain` (fits by height → 212×384), idle via
`background-size: calc(cells * 100%) 100%` (cell fills the box → 256×384). Two
different auto-fit behaviors that happen to land in the same place; native
rendering needs explicit geometry, so use the §4.2 table.

The cell count is not fixed: it comes from the character's `idle` block in
`characters.json`, and `pip` and `mubaba` still ship the older 4-cell eye swap
(open, shut, glance-L, glance-R). Rebuild the built-in character's strip from
the clip's frames:

```bash
python3 tools_build_video_idle.py ~/Desktop/hermes_animation_frames body_sprites \
    --seconds 180 --fps 6
python3 test_idle_strip.py     # the @keyframes, the manifest and the strip agree
```

### Regenerate the §4.2 registration table

```bash
python3 -c "
from PIL import Image
BOX_W, BOX_H = 256, 384
def screen(p, box=None):
    im = Image.open(p).convert('RGBA')
    if box: im = im.crop(box)
    sw, sh = im.size
    b = im.getchannel('A').getbbox()
    s = BOX_W/sw if box else min(BOX_W/sw, BOX_H/sh)
    ox = (BOX_W - sw*s)/2
    return (ox+b[0]*s, b[1]*s, ox+b[2]*s, b[3]*s)
rows=[('idle(cell0)', screen('body_sprites/idle_strip.png',(0,0,296,444)))]
for n in ['neutral','happy','sad','surprised','angry','thinking','excited','flustered']:
    rows.append((n, screen(f'body_sprites/{n}.png')))
print(f\"{'state':12}{'x0':>7}{'x1':>7}{'top':>7}{'bottom':>8}{'w':>7}{'h':>7}\")
for n,(x0,y0,x1,y1) in rows:
    print(f'{n:12}{x0:7.1f}{x1:7.1f}{y0:7.1f}{y1:8.1f}{x1-x0:7.1f}{y1-y0:7.1f}')
"
```

### Key line numbers in the current app

| what | where |
|---|---|
| `setPortraitExpression()` — the bridge point | app.js:83 |
| The early-return bug (§4.3) | app.js:91 |
| `detectExpression()` — emoji/kaomoji/text scan | app.js:166 |
| Expression call sites | app.js:425, 486, 506, 514, 515, 673, 816 |
| `EMOTION_TO_BODY` map | app.js:66 |
| Body sprite CSS block | style.css:984–1160 |
| `@keyframes hermesIdle` | style.css:1068 |
| Emotion animations to port to Core Animation | style.css:1088–1160 |
| Body sprite markup | index.html:65–68 |

### The 8 emotions

`neutral`, `happy`, `excited`, `sad`, `surprised`, `thinking`, `blush`
(→ `flustered.png`), `annoyed` (→ `angry.png`).

Note the two name mismatches between the JS keys and the PNG filenames.

---

## 7. Open questions

1. ~~**How does Hermes originate an unprompted message?**~~ **Resolved by
   inversion.** Rather than blocking on the Hermes-side story, `serve.py` now
   exposes `POST /api/push`, which any hook, cron job or `curl` can drive.
   Wiring Hermes to it is a one-line integration, not a project.
2. ~~**Is `flustered`'s offset a mis-crop or a deliberate pose?**~~ **Mis-crop**,
   as §4.2 assumed — rendered side by side she is in the same standing pose as
   neutral, just drawn ~19% smaller and off-centre in the same canvas. Fixed by
   a registration pass (now `tools_build_char.py --state`), which aligns on the feet rather than the alpha
   bbox (arms-out poses make bbox centre-x the wrong anchor).
3. ~~**Should the chat window be resizable?**~~ **No** — fixed at 460×620, the
   lazy default, and nothing has wanted otherwise.
