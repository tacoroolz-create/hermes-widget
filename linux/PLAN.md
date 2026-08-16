# Hermes Widget — Linux port

**A build plan written to be executed by someone (or something) with no prior
context on this repo.** Read §0 and §2 before writing a line of code. §2 is the
list of things that look obvious and are wrong.

Target: **Voyager 26.04 LTS** (Ubuntu 26.04 base, apt, XFCE or GNOME).
Deliverable: the friend pastes one line into a terminal and ends up with a
working desktop pet with voice.

---

## 0. The decision that shapes everything

**Do not port the Swift.** There are ~8,000 lines of it in `Widget/Sources/`, and
almost none of it is the product.

This repo is already two halves with a clean seam:

| Half | What it is | Portable? |
|---|---|---|
| `serve.py`, `direct_backend.py`, `index.html`, `app.js`, `style.css`, `characters.json`, `body_sprites/`, `characters/`, `portrait.png`, `tools_build_char.py` | The chat UI, every model provider, the character system | **Yes — verified, see below** |
| `Widget/Sources/*.swift` | The native shell: tray, sprite, bubble, chat frame, voice | No — AppKit |

I grepped the Python and JS halves for `darwin`, `sys.platform`, `osascript`,
`afplay`, `/usr/bin/say`, `open -a`, `Applications`. **Zero hits.** `serve.py` is
Python-stdlib-only and already cross-platform. It needs no changes at all.

So the job is: **rewrite the native shell in Python + GTK3, and reuse the other
half byte-for-byte.** That is roughly 1,200 lines of new code instead of 8,000
lines of porting, and it keeps one copy of the chat UI rather than two that drift.

Three Swift files get deleted rather than ported, because Linux has a better
answer already installed:

| Swift | Lines | Linux replacement |
|---|---|---|
| `MediaController.swift` + `SpotifyController.swift` | 360 | `playerctl` — one binary, speaks MPRIS. Controls Spotify, VLC, mpv, Firefox, Chromium with real next/previous/metadata, **no API keys, no OAuth, no per-app permission prompt.** The macOS version needed a Spotify developer app registration to do less. |
| `RadioController.swift` | 203 | `mpv <stream-url>` as a subprocess |
| `Keychain.swift` | 64 | `secret-tool` (libsecret), falling back to a `0600` file |
| `Updater.swift` + Sparkle (15MB framework) | 93 | Re-run the installer |

---

## 1. Status

| # | File | State |
|---|---|---|
| 1 | `linux/commands.py` | **Done and self-checking.** `python3 linux/commands.py` prints `commands.py: ok`. |
| 2 | `linux/voice.py` | To write — §4 |
| 3 | `linux/hermes.py` | To write — §5 |
| 4 | `linux/install.sh` | To write — §6 |
| 5 | `linux/make-installer.sh` | To write — §7 |

`commands.py` already contains, tested:

- the full spoken-phrase table ported from `VoiceCommands.swift` (`match(text)`
  returns a `(kind, *args)` tuple or `None` = send to the AI)
- `Media` — playerctl wrapper: `pause/resume/play_pause/next_track/previous_track/now_playing/play_search`
- `Radio` — radio-browser.info search + mpv playback + favourites
- `Scheduler` — alarms/reminders/briefings on a JSON file, 15s tick
- `parse_when(phrase)` → `(epoch, daily)` for "in ten minutes", "at 7 am", "7:30 pm"
- `Reader` — reads `~/HermesReading/*.txt` paragraph by paragraph with bookmarks

**One deliberate divergence from macOS, already implemented.** `VoiceCommands.swift`
splits "remind me …" on the *last* `" to "` (`range(of:options:.backwards)`), which
contradicts its own comment and turns *"remind me at 2 to go to the bank"* into
when=`"at 2 to go"`, what=`"the bank"`. The Python splits at the first `" to "`
**whose left half actually parses as a time**, which gets all four phrasings right.
Consider back-porting the fix to Swift; it is a one-line change.

State files match macOS exactly, so a `~/HermesReading/` folder copied between the
two machines just works:

```
~/HermesReading/                   reading files (.txt/.md)
~/HermesReading/.bookmarks.json    {"file.txt": paragraphIndex}
~/HermesReading/.schedule.json     alarms
~/HermesReading/.radio-favorites.json
```

---

## 2. Things that look obvious and are wrong

Read this section twice. Every item cost real time to establish.

### 2.1 GTK3, **never** GTK4

GTK4 **removed** `set_keep_above()`, `move()`, `set_skip_taskbar_hint()` and all
window positioning. The sprite is defined by being always-on-top, borderless,
transparent and parked at a saved screen coordinate. **GTK4 cannot express it at
all.** Use GTK3:

```python
import gi
gi.require_version("Gtk", "3.0")
```

This also decides the WebKit and tray bindings — both must be the GTK3 ones.

### 2.2 WebKitGTK gives you the macOS bridge for free — `app.js` needs **zero** changes

This is the single biggest win in the port and it is easy to miss.

`app.js:50` reads:

```js
const spriteBridge = window.webkit?.messageHandlers?.sprite ?? null;
```

That looks Apple-specific. It is not. **WebKitGTK exposes the identical API.**
Registering a handler named `sprite` creates exactly `window.webkit.messageHandlers.sprite`:

```python
ucm = WebKit2.UserContentManager()
ucm.register_script_message_handler("sprite")
ucm.connect("script-message-received::sprite", on_sprite_message)
web = WebKit2.WebView.new_with_user_content_manager(ucm)
```

So the widget's expression bridge, reply bridge and error bridge all work
untouched. **Do not modify `app.js`. Do not add a new SSE channel.** If you find
yourself editing the web app, you have gone wrong.

### 2.3 The exact bridge contract

**Page → host**, via `postMessage`. Three payload shapes, that is all:

| Payload | Meaning |
|---|---|
| `{"expr": "happy"}` | Expression changed. Sent only on *change*, not per chunk. One of: `neutral happy excited sad surprised thinking blush annoyed` |
| `{"event": "reply", "text": "…"}` | A reply finished streaming. This is what gets spoken and what fills the bubble. |
| `{"event": "error", "text": "…"}` | JS error, from a script injected at document start (see `ChatWindow.swift:30`). Log it; a silent JS error otherwise presents as a sprite that just stops reacting. |

Reading the payload in PyGObject:

```python
def on_sprite_message(ucm, result):
    payload = json.loads(result.get_js_value().to_json(0))
```

**Host → page**, via `web.run_javascript(...)`. Four calls, all already
implemented in the page — **do not reinvent them**:

| Call | Use |
|---|---|
| `window.hermesPush(text)` | Deliver a proactively-pushed message |
| `appendSystemMsg(text)` | Speak in the log as the app, not as either party |
| `applyCharacter(name)` + `localStorage.setItem('hermes-character', name)` | Switch character. Go through this function — it already knows the `annoyed`→`angry.png` and `blush`→`flustered.png` filename mismatches |
| type into `#input`, submit `#input-form` | Send as the user. **Must wait while `#send-btn` reads `STOP`** — submitting mid-stream *cancels* the running reply instead of sending. Copy the retry loop from `ChatWindow.swift:149`. |

### 2.4 Use `parec`, not `sounddevice`

`sounddevice` needs PortAudio, a pip build, and produces a fresh class of
"cannot find a device" bugs on PipeWire. Ubuntu 26.04 runs PipeWire with Pulse
compatibility, so this gets you clean 16 kHz mono PCM on stdout with no pip
dependency at all:

```
parec --format=s16le --rate=16000 --channels=1 --device=<source|omit>
```

`pactl list short sources` enumerates the input devices for the menu — that is
`AudioDevice.swift` replaced by one subprocess call. Package: `pulseaudio-utils`
(present on PipeWire systems too).

This leaves **`vosk` as the only pip dependency in the whole project.**

### 2.5 Wayland

GNOME on Wayland has no `wlr-layer-shell`, so always-on-top + positioning do not
work natively. Route GTK through XWayland instead — but only when XWayland is
actually there, or you will break a pure-Wayland session:

```sh
[ -n "$DISPLAY" ] && export GDK_BACKEND=x11
```

Put that in the launcher script. Voyager is Xubuntu-based (XFCE/X11), so this is
belt-and-braces, but GNOME variants of Voyager exist.

### 2.6 Package availability is not guaranteed — probe, do not assume

I could not verify these against a live Ubuntu 26.04 from this machine. **Treat
every one as "check, then fall back", and never let a missing optional package
abort the install.**

| Need | First choice | Fallback |
|---|---|---|
| WebView | `gir1.2-webkit2-4.1` | `gir1.2-webkit2-4.0`, then **browser mode**: `xdg-open` the chat URL. Sprite still works, expressions just stop driving it. |
| Tray | `gir1.2-ayatanaappindicator3-0.1` | `gir1.2-appindicator3-0.1`, then a plain `Gtk.StatusIcon` (deprecated but functional), then right-click on the sprite as the only menu |
| Neural TTS | `piper` | `espeak-ng` (apt, always available, robotic but works) |

`webkit2gtk-4.1` is being phased toward `webkitgtk-6.0` (GTK4-only, and therefore
unusable here per §2.1). If 4.1 is gone in 26.04, browser mode is the answer —
**do not switch the whole shell to GTK4 to chase the webview.**

### 2.7 Sprite geometry — copy these numbers, do not re-derive them

Everything is in the 256×384 "design box" the web app renders into, multiplied by
`scale` (default **0.75**, stored in the config file).

- `feetFromBottom = 10`
- `headFromBottom = 384 − 112 = 272` ← the bubble's tail points here
- Expression → PNG, note the two deliberate mismatches:
  `neutral→idle_strip, happy→happy, excited→excited, sad→sad, surprised→surprised, thinking→thinking, blush→flustered, annoyed→angry`
- Bubble window is 116×62, visible for 6s
- `idle_strip.png` is N cells wide, N from `characters.json` → `idle.cells`
  (default 4). Draw cell *i* by sourcing `x = i/N … (i+1)/N` of the strip.
- Idle timelines:
  - default 4-cell eye-swap: cells `[0,1,0,2,1,3,0,1,0]` at fractions
    `[0, .325, .34, .525, .625, .64, .7375, .95, .965, 1.0]` over **8s**
  - any other strip (`idle.anim != "hermesIdle"`): play cells `0..N-1` in order at
    `idle.fps`, cycle length `idle.seconds`
- Optional `glow` block (Pip has one): a pulsing dot at `x,y`, diameter `size`,
  colour `"r,g,b"`, opacity 0.35→1.0 and scale 0.9→1.15, 1.7s each way, ease-in-out.

### 2.8 The transparent window recipe

```python
win = Gtk.Window(type=Gtk.WindowType.POPUP)   # POPUP = no WM decoration at all
screen = win.get_screen()
visual = screen.get_rgba_visual()
if visual:
    win.set_visual(visual)                     # without this the PNG alpha is black
win.set_app_paintable(True)
win.set_keep_above(True)
win.set_skip_taskbar_hint(True)
win.set_skip_pager_hint(True)
win.stick()                                    # visible on every workspace
win.connect("draw", on_draw)                   # cairo; clear the surface first
```

In `on_draw`, start with `cr.set_operator(cairo.OPERATOR_SOURCE); cr.set_source_rgba(0,0,0,0); cr.paint()`
or the window keeps the previous frame's pixels.

---

## 3. Layout and dependencies

```
linux/
  PLAN.md            this file
  commands.py        DONE
  voice.py           §4
  hermes.py          §5
  install.sh         §6
  make-installer.sh  §7
```

Installed at runtime to:

```
~/.local/share/hermes/app/      the repo's portable half + linux/*.py
~/.local/share/hermes/venv/     vosk only
~/.local/share/hermes/models/   vosk model, piper voice
~/.config/hermes/config.json    settings (replaces UserDefaults)
~/.local/bin/hermes             launcher
~/.local/share/applications/hermes.desktop
~/.config/autostart/hermes.desktop
```

apt packages:

```
python3-gi python3-gi-cairo gir1.2-gtk-3.0    GTK3 + PyGObject
gir1.2-webkit2-4.1                             webview      (optional, §2.6)
gir1.2-ayatanaappindicator3-0.1                tray         (optional, §2.6)
pulseaudio-utils                               parec, pactl, paplay
espeak-ng                                      TTS baseline
playerctl                                      media control
mpv                                            radio
python3-venv python3-pip curl                  install machinery
```

pip (inside the venv): **`vosk`** — that is the entire list.

Downloads:
- vosk model — `https://alphacephei.com/vosk/models/vosk-model-small-en-us-0.15.zip` (~40 MB, URL stable for years)
- piper — best effort, see §2.6. If the release URL 404s, print one line and carry on with espeak-ng. Mirror `build.sh`'s Sparkle handling: *"download failed — building without the updater."*

---

## 4. `linux/voice.py`

Replaces `Voice.swift` (1,055 lines) and `SpeechService.swift`. Target ~350 lines.

### Recognition

Vosk, offline. It streams **partial** results, which is what makes the wake word
work the same way Apple's on-device recogniser did: a mic open all day with
nothing leaving the machine.

```
parec --format=s16le --rate=16000 --channels=1  →  KaldiRecognizer(model, 16000)
```

Read 4000-byte blocks on a daemon thread. `AcceptWaveform()` true → final result;
otherwise `PartialResult()`. Feed every transcript through the wake-word matcher.

### Wake word — port this exactly, the fuzziness is deliberate

From `Voice.swift:855`. Default phrase `"hey hermes"`. The recogniser spells the
name a dozen ways (Hermes, Hermès, Herme's, Hermez), so:

- strip accents and non-letters from each word, lowercase
- all cue words but the last must match **whole**
- the **last** cue word matches on its **first four letters** only (`herm`)
- the **last** occurrence in a transcript wins — a false start
  ("hey hermes — hey hermes, what time is it") must not send the false start
- return everything after the wake word, stripped of `" ,.!?"`; `None` = not addressed

Also port `stripEndPhrase` (drops a trailing "go ahead" / "over").

### End of speech

A command ends when new words stop arriving. Timer, default ~1.2s
(`endOfSpeechDelay`, configurable). Two refinements from the Swift worth keeping:

- **thinking gap** — between the wake word and the first real word, use
  `max(thinkingGap, endOfSpeechDelay)` instead, so a pause to think is not read
  as an empty command
- **"hold on"** — freezes the timer until the transcript grows past the length it
  was frozen at. Without the length check the rolling partial re-triggers the
  freeze on every word.

Gate the mic while she is speaking, or she transcribes herself.

### Speech

Three backends, tried in order of what is configured:

1. **piper** — `piper --model <voice.onnx> --output_raw` → `paplay --raw --rate=22050 --format=s16le --channels=1`
2. **espeak-ng** — `espeak-ng -v en-us -s 165 "text"`
3. **Voicebox** — already spec'd cross-platform in `Voicebox.swift`; HTTP only, so
   port it as-is if wanted. POST `/generate` with `{profile_id, text, model_size:"0.6B"}`,
   poll `history/{id}` every 0.5s until `completed`, fetch `audio/{id}`. Low priority.

`characters.json` carries a per-character `voice:` id (currently macOS voice
identifiers like `com.apple.speech.synthesis.voice.Zarvox`). Those are meaningless
on Linux — **map them to piper voices or ignore them**, and store the Linux choice
under a separate key so the same file stays valid on both platforms.

Port `Voice.plain()` verbatim (`Voice.swift:524`): strips fenced code to
`" (code) "`, unwraps links to their label, strips markdown and emoji ranges.
Markdown read aloud is unbearable without it.

`SpeechService.swift`'s OpenAI-shape option is worth keeping as an escape hatch —
POST a WAV to any `/v1/audio/transcriptions` endpoint (whisper.cpp server,
faster-whisper), read `{"text": …}` back. ~40 lines, and it is how someone
upgrades the recognition without touching this file.

### Interface `hermes.py` expects

```python
class Voice:
    on_command:      Callable[[str], None]   # full command, wake word stripped
    on_wake:         Callable[[], None]      # wake landed; duck media here
    on_done_speaking:Callable[[], None]      # resume ducked media here
    enabled:         bool
    background_mode: bool                    # voice replies, no windows
    duck_media:      bool
    externally_speaking: bool                # Reader has the mic gate

    def start(self) -> None
    def stop(self) -> None
    def speak(self, text: str, force: bool = False) -> None   # blocks until spoken
    def stop_speaking(self) -> None
```

`speak` blocking is load-bearing: `commands.Reader` is written as a loop around it.

---

## 5. `linux/hermes.py`

Replaces `main.swift`, `SpriteWindow.swift`, `BubbleWindow.swift`, `ChatWindow.swift`,
`Sprite.swift`, `ProxyProcess.swift`, `Support.swift`. Target ~600 lines.

### Startup

1. Read `~/.config/hermes/config.json` (replaces `UserDefaults`; plain dict, saved on change).
2. Pick a free port (bind `127.0.0.1:0`, read it back, close) — **not** the default
   8766, because the user may have their own `python3 serve.py` running against a
   different checkout, and sharing it silently serves a page with no widget mode.
3. Launch `serve.py` as a child with this environment — copy the list from
   `ProxyProcess.swift:33`:
   `HERMES_SKIN_PORT`, `HERMES_SKIN_HOST=127.0.0.1`, `HERMES_SKIN_PARENT_PID`
   (serve.py exits when this pid does, so a crash cannot orphan a server holding
   an API key), `HERMES_BACKEND`, `HERMES_PROFILE`, `HERMES_CLAUDE_CWD`,
   `HERMES_USER_DATA`.
4. Hold `GET /api/push` open with a `requests`-free `urllib` SSE reader on a
   thread, reconnecting after 2s on drop — this is the channel that lets her
   speak first (`PushClient.swift`). Frames are `\n\n`-separated;
   `event: push` + `data: {"text": …}`.
5. Build tray, sprite, bubble, chat.

### Windows

- **Sprite** — §2.7 + §2.8. Cairo draw of shadow ellipse + current expression cell.
  Left-drag moves it (save position); left-click without drag opens chat;
  right-click opens the same menu as the tray.
- **Bubble** — same window recipe, 116×62, tail pointing at the head anchor,
  clamped inside the monitor, flipped to her left if it would cover her. Click
  opens chat. Auto-hides after 6s.
- **Chat** — `WebKit2.WebView` at `http://127.0.0.1:<port>/?widget=1`, 460×620,
  fixed size, background `#0a1748` (`--panel-deep`) so a cold load does not flash
  white. Register the `sprite` handler per §2.2 and inject the error-reporting
  script at document start.

### Tray menu

Mirror `main.swift:499`:

```
Show Chat / Show Sprite
Appearance ▸ Sprite Size (50/75/100/125%) · Character ▸ · Reset Position
Agent      ▸ Backend ▸ · Profile ▸ · Working Folder… · Set Up Model…
Voice      ▸ Voice Chat · Voice Replies Only · Voice Settings… · Voice ▸ · Input Device ▸ · Add Reading File… · Reading List…
Hermes     ▸ Reload Chat · Restart · Open in Browser · Launch at Login
Hermes Help
Quit
```

Drop: *Check for Updates…* (§0), *Spotify Keys…* (playerctl needs none).
Input Device ▸ comes from `pactl list short sources` (§2.4).

### Wiring

Straight from `main.swift:239`:

```
chat  {"expr": …}            → sprite.set_expression()
chat  {"event": "reply"}     → voice.speak(); bubble if chat hidden and not background_mode
push  SSE message            → voice.speak(); bubble
voice.on_wake                → media.pause(), radio.pause(), reader.pause() if reading; bubble "…"
voice.on_command             → commands.match() first; if None, show chat and send as the user
voice.on_done_speaking       → media.resume(), radio.resume(), reader.resume()
scheduler.on_fire            → alarm: repeat until stopped · say: speak it · ask: send to AI, speak the reply
```

Two behaviours worth keeping verbatim:

- **"stop" during a reading** means the book. `main.swift:258` special-cases
  `stop / stop it / shut up / enough / never mind` to `stop_reading` **only** when
  the wake word paused a reading. Out of that context it is too vague and goes to
  the AI.
- **Background mode** suppresses windows and bubbles but must still poke the page
  so it stays awake.

`Onboarding.swift` (608 lines) is **not** ported — the installer asks the same
three questions in the terminal (§6). `CharacterPipeline.swift` is not ported —
`tools_build_char.py` already ships and is a CLI.

---

## 6. `linux/install.sh`

Idempotent, safe to re-run (re-running *is* the updater). Structure:

1. Refuse politely if `apt-get` is missing — name the distro assumption.
2. `sudo apt-get install -y` the §3 list. **One password prompt, announced before
   it happens** — a tech-illiterate user staring at a silent sudo prompt is the
   most likely place this fails.
3. Optional packages install individually, never `set -e` the whole run over one.
4. `python3 -m venv` → `pip install vosk`.
5. Download + unzip the vosk model. Skip if present. Show progress — it is 40 MB.
6. Piper, best effort (§2.6).
7. Copy the portable half + `linux/*.py` into `~/.local/share/hermes/app/`.
8. Write `~/.local/bin/hermes`:
   ```sh
   #!/bin/sh
   [ -n "$DISPLAY" ] && export GDK_BACKEND=x11
   exec ~/.local/share/hermes/venv/bin/python ~/.local/share/hermes/app/hermes.py "$@"
   ```
   Warn if `~/.local/bin` is not on `PATH` (it is by default on Ubuntu).
9. `.desktop` files for the menu and for autostart.
10. **Onboarding, in the terminal** — the three questions `Onboarding.swift` asks:
    which character, which model backend, may she listen. Auto-detect Ollama on
    `127.0.0.1:11434` exactly as the Mac does and offer it first; otherwise prompt
    for a provider and key. Write the answers to `~/.config/hermes/config.json`.
    Store the key with `secret-tool store` if available, else a `0600` file.
11. Launch her, and print where the tray icon is.

**Never `curl … | sudo bash`.** Ask for sudo inside the script, for the apt step
only.

---

## 7. Delivery — `linux/make-installer.sh`

`git remote -v` points at a local folder. **There is no GitHub remote and therefore
no `curl … | bash` URL to give the friend.** Two paths:

**A. Self-extracting single file (works today, no hosting).** `make-installer.sh`
tars the portable half + `linux/` and appends it, base64'd, to a stub script,
producing one `hermes-linux-installer.sh` (~5 MB, mostly sprite PNGs). Send it by
email/Drive/USB. The friend pastes exactly one line:

```bash
bash ~/Downloads/hermes-linux-installer.sh
```

Stub shape: `PAYLOAD_LINE=$(awk '/^__PAYLOAD__$/{print NR+1; exit}' "$0")`,
`tail -n +$PAYLOAD_LINE "$0" | base64 -d | tar xz -C "$tmp"`, then run
`$tmp/linux/install.sh`.

**B. If the repo gets pushed to GitHub**, `install.sh` should also work piped:

```bash
curl -fsSL https://raw.githubusercontent.com/<user>/<repo>/main/linux/install.sh | bash
```

Detect the two cases by whether `install.sh` sits next to a checkout; if not,
clone/download to a temp dir first. Support both — A is the one that works now.

---

## 8. Verification

No CI for this; it is a desktop app. Check in this order — each step is the
cheapest thing that fails if the previous one broke.

1. `python3 linux/commands.py` → `commands.py: ok` (runs on macOS too)
2. `python3 -c "import gi; gi.require_version('Gtk','3.0'); from gi.repository import Gtk"`
3. `python3 serve.py` and open `http://127.0.0.1:8766/` in a browser — the whole
   chat must work **before** any GTK code is involved. If it does not, the problem
   is not the port.
4. Sprite alone: transparent, on top, draggable, position survives a restart.
5. Chat window: does `{"expr": …}` reach the host? Log every bridge payload while
   developing — §2.2 is where a silent failure would hide.
6. `parec --format=s16le --rate=16000 --channels=1 | head -c 100000 > /tmp/t.raw`
   proves the mic before vosk is in the picture.
7. Wake word: say "hey hermes, what time is it". Then say "hey hermes — hey
   hermes, what time is it" and confirm only the second wake sends.
8. `playerctl` with Spotify running; `mpv` on a radio URL.
9. Full install on a clean VM or fresh user account. **This is the only test that
   matters for the actual deliverable** — the friend has none of the build
   dependencies you accumulated while developing.

---

## 9. Deliberately not built

State these to the user rather than silently dropping them.

| Dropped | Why | Add when |
|---|---|---|
| Sparkle auto-update | 15 MB framework, macOS-only | Re-running the installer updates. Add a `hermes --update` if it becomes annoying |
| Onboarding GUI (608 lines) | The installer asks the same three questions in the terminal, once | Someone needs to change backend without a terminal — the tray menu already covers most of it |
| Global hotkey (`Hotkey.swift`) | X11 global grabs are per-WM and fiddly | Someone actually misses it |
| Spotify Web API search | Needs a registered developer app + client secret. `playerctl` covers play/pause/next/metadata keylessly; `play X on spotify` degrades to handing Spotify a search URI | Search-and-play-exactly is worth asking a non-technical user to register a developer app — probably never |
| `CharacterPipeline.swift` | `tools_build_char.py` ships and is already a CLI | Never |
| Launch-at-login toggle in-app | The installer writes the autostart `.desktop` | Trivial to add: write/delete that one file |

---

## 10. Order of work

1. `voice.py` against a hard-coded string first — get piper/espeak speaking before
   touching a microphone.
2. `hermes.py` sprite window alone, no chat, no voice. Transparency and
   always-on-top are the highest-risk unknowns (§2.5); find out early.
3. Add the chat window and confirm the bridge (§2.2).
4. Wire voice in.
5. `install.sh`, then `make-installer.sh`.
6. Test on a clean account (§8.9).

Steps 1 and 2 are independent — do them in either order, or both.
