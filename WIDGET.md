# Hermes Widget

A macOS desktop pet for the Hermes Agent. The full-body sprite lives on your
desktop playing its idle animation; clicking her opens the PS1 chat beside her;
when she has something to say while the chat is closed she puts up a speech
bubble. Menu bar only — no Dock icon.

Built from `WIDGET_HANDOFF.md`. This document covers what shipped, including the
places where the handoff's plan met reality and lost.

---

## Build and run

Needs the Xcode **Command Line Tools** (not full Xcode) and Python 3.

```bash
./build.sh run
```

That compiles `Widget/Sources/*.swift` with `swiftc`, assembles
`build/HermesWidget.app` by hand, ad-hoc signs it, and launches it. There is no
Xcode project — it is one binary plus a folder of resources, which `swiftc` and
`cp` already know how to make.

She appears bottom-right of the main screen. Everything else is on the menu bar
icon (or right-click her): show/hide the chat and the sprite, sprite size, reset
position, reload, open the chat in a real browser, launch at login, quit.

`build.sh` with no argument builds without launching.

---

## How it fits together

```
┌─ Sprite window ────────┐      ┌─ Chat window ──────────────┐
│ borderless NSWindow    │      │ WKWebView                  │
│ CALayer + contentsRect │◄────►│   index.html?widget=1      │
│ CAKeyframeAnimations   │ IPC  └────────────────────────────┘
└────────────────────────┘                    │
      │            ▲                          ▼
 NSStatusItem   PushClient ◄──────────  serve.py (child proc)
                (SSE)                         │
                                              ▼
                                       Hermes API :8642
```

**The chat window is not a fork of the web app.** It loads this repo's own
`index.html` with `?widget=1`. In that mode `app.js` routes expressions over
`window.webkit.messageHandlers.sprite` instead of swapping a CSS class, and
`style.css`'s `body.widget` block hides the portrait frame and the DOM body
sprite. One codebase, two shells — cherry-picking between this repo and the web
app stays trivial, and the 1215 lines of PS1 chrome were never touched.

`serve.py` runs as a child process on a kernel-assigned free port (**not** 8766
— your own `python3 serve.py` may be running, and it serves the other checkout's
files, which have no widget mode in them).

| File | What it owns |
|---|---|
| `Widget/Sources/Sprite.swift` | Geometry, artwork, the idle cycle and the 8 reactions |
| `Widget/Sources/SpriteWindow.swift` | The transparent window, drag/click, layers |
| `Widget/Sources/ChatWindow.swift` | The web view, the bridge, positioning |
| `Widget/Sources/BubbleWindow.swift` | The "Hey" bubble |
| `Widget/Sources/PushClient.swift` | The always-awake `/api/push` listener |
| `Widget/Sources/ProxyProcess.swift` | Spawning and reaping `serve.py` |
| `Widget/Sources/Voice.swift` | "Hey Hermes", and reading her replies out loud |

---

## Proactive push

The agent can speak first. Anything that can reach the proxy POSTs a message and
it arrives as if she had just said it — bubble included:

```bash
curl -X POST http://127.0.0.1:8766/api/push -d '{"text":"tests are green"}'
```

`GET /api/push` is the SSE side of the same endpoint; `POST` fans out to every
listener and reports how many got it. Unauthenticated on purpose: it binds to
loopback and says nothing anyone with a local shell could not already say.

The widget's port is assigned at launch, so for scripting the widget
specifically, use **Open in Browser** from the menu to see which port it got.
The example above is the port a hand-started `serve.py` uses.

This is the answer to handoff §7 Q1 — rather than blocking on how Hermes
originates an unprompted message, the widget exposes a channel that any hook,
cron job or `curl` can drive. Wiring Hermes into it is a one-line integration on
the Hermes side, not a project.

---

## Voice

**Voice Chat** in the menu turns it on (off by default, remembered across
launches). Say "Hey Hermes", then the message; about a second and a half of
silence ends it. The reply is spoken back. **Voice ▸** picks from the macOS
voices installed for your locale and previews each one as you choose it.

Both halves are the system's: `Speech` for recognition, `AVSpeechSynthesizer`
for playback. No key, no service, no dependency.

Recognition is **on-device only** — `requiresOnDeviceRecognition = true`, and
voice mode refuses to start rather than fall back. A wake word means a
microphone open all day; the server recogniser would mean streaming the room to
Apple all day, and it cuts a task off after about a minute anyway. If the model
is not installed for your language, add it under System Settings ▸ Keyboard ▸
Dictation.

Two things worth knowing:

- **A spoken command opens the chat window.** Not politeness — WebKit suspends a
  page whose window has never been on screen, so a hidden page would queue the
  message instead of sending it. Same constraint that moved push into
  `PushClient`.
- **The microphone is deaf while she talks**, otherwise she transcribes her own
  reply and answers herself. The recognition task is restarted when she stops.

Speech goes in as if typed: `send()` fills `#input` and calls `requestSubmit()`,
so slash commands, history, streaming and the expression scan all behave exactly
as they do from the keyboard.

The wake-word parser and the markdown-to-speech strip are pure functions with a
check next to them:

```bash
swiftc -o build/voice_test Widget/Sources/Voice.swift Widget/Tests/main.swift && build/voice_test
```

---

## Three things the handoff got wrong

Documented because each one cost real time to find.

### The pixel-shudder really does evaporate (§4.1 — confirmed)

The handoff predicted `CALayer.contentsRect` would delete the web app's
exact-pixel-offset hazard, and called it "measurable rather than theoretical".
It is. Sampling 28 frames of the running idle animation, the only pixels that
differ between frames are a **26×7 region at her eyes**. Body diff: zero pixels.
The CSS version had to pin every frame to an exact pixel offset to get that.

### `flustered.png` was mis-registered, and the fix needed a rescale (§4.2)

Confirmed as a mis-crop, not a deliberate pose — she is in the same standing
pose as neutral, just drawn ~19% smaller and off-centre in the same canvas
(handoff §7 Q2, answered). Fixed by `tools_register_sprites.py`, which is
re-runnable rather than a one-off binary edit:

```bash
python3 tools_register_sprites.py            # report
python3 tools_register_sprites.py flustered  # rewrite, keeping a .orig.png
```

It aligns on the **feet**, not the alpha bbox — happy and surprised have their
arms out, so bbox centre-x is not body centre-x. The other six states are left
alone: `thinking` and `happy` have taller bboxes because of a raised hand and a
kicked leg, which is pose extent, not misregistration.

### A hidden WKWebView goes to sleep — so the page cannot own push

This is the one that changes the architecture, and the handoff could not have
known it.

WebKit suspends a page whose window has never been on screen. Measured: about
five seconds after load, timers stop and SSE events queue silently. The server
happily reports `delivered: 1` while the page never runs a line. Everything
resumes the instant the window is ordered front.

That breaks the handoff's Phase 3 plan exactly where it matters — an idle hidden
chat window is *precisely* the state a proactive message exists to interrupt.

A page doing active work stays awake, though: a full chat completion streams to
completion with the window hidden the whole time (verified — `thinking` →
`excited` → the complete reply). So the split is:

- **Reply-while-hidden** still comes from the page over the sprite bridge. The
  page is busy streaming, so it is awake.
- **Proactive push** moved into `PushClient.swift`. The host process never
  sleeps. It shows the bubble itself and injects the message into the page,
  which replays it whenever it next wakes.

In browser mode the page keeps its own `EventSource` — there is no host there.

A second bite from the same area: `/api/push` now serves **HTTP/1.1 with chunked
framing**, unlike every other response `serve.py` makes. `BaseHTTPRequestHandler`
defaults to HTTP/1.0, which has no way to delimit a message inside an open-ended
body. `curl` and Chromium tolerate it; WebKit does not. `test_serve.py` covers
this, and fails if the framing is removed.

---

## What is verified, and what is not

Verified against the running app on this machine: the sprite renders with
per-pixel alpha over the desktop; the idle animation steps with a zero-pixel body
diff; all eight expressions reach the sprite over the bridge and play their
reactions and colour tints; `flustered` lands on the same foot line as the rest;
the bubble appears anchored to her head after 35s of idle; the chat window opens
beside her and flips side at the screen edge; `serve.py` is reaped on both a
clean quit and a `kill -9`.

**Not verified here: the click itself.** Posting synthetic clicks needs
Accessibility permission this shell does not have — clicking a Finder title bar
did not change focus either, so the events never left. Two things need a human:

1. Clicking her opens the chat, clicking again closes it, and dragging moves her
   without opening it.
2. Clicking a transparent pixel of her window falls through to whatever is
   behind.

Both rest on documented AppKit behaviour and neither has a fallback in place. If
(2) misbehaves, the fix is a global `NSEvent` mouse-moved monitor toggling
`window.ignoresMouseEvents` against the alpha at the cursor — noted in a comment
at the mouse-handling code in `SpriteWindow.swift`.

---

## Still open

- **Signing.** Ad-hoc signed, which is enough for personal use and for
  `SMAppService` to register a login item. Handing it to someone else needs real
  signing and notarization.
- **The Python dependency.** Still spawns `serve.py`, per the handoff's explicit
  "do not do this in v1". `WKURLSchemeHandler` + `URLSession` replaces it in
  ~100 lines when a `.app` that needs no system Python is worth it.
- **The webfont.** The bubble uses a bold monospace; 'Press Start 2P' is loaded
  from Google Fonts by the page and is not available to AppKit. Bundling the
  OFL font would make the bubble match exactly.
