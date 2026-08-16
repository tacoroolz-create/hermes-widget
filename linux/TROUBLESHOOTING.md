# When it doesn't work on Linux

**For whoever is fixing this — human or coding assistant — on the machine it is
actually running on.**

This port was written and reviewed entirely on a Mac. Every check so far was
static: syntax, path resolution, command-table coverage. **No part of it has ever
executed on Linux.** Two bugs have already been found that broke only the
installed layout while the developer's checkout worked perfectly; assume more of
that shape exist.

Read §0 before changing anything. It is short, and it will stop you fixing the
wrong layer.

---

## 0. What this is, in one screen

Two halves with a clean seam:

| Half | Files | Status |
|---|---|---|
| **The app** — chat UI, every model provider, character system | `serve.py`, `direct_backend.py`, `app.js`, `index.html`, `style.css`, `characters.json`, `body_sprites/`, `characters/` | Shared with the macOS build, in production there for months. **Platform-neutral. Almost certainly not your bug.** |
| **The shell** — sprite, bubble, tray, chat frame, voice | `linux/hermes.py`, `linux/voice.py`, `linux/commands.py` | Written for Linux, **never run on Linux**. Your bug is here. |

`hermes.py` starts `serve.py` as a child process on a random loopback port and
loads `http://127.0.0.1:<port>/?widget=1` in a WebKitGTK view. The page talks back
over `window.webkit.messageHandlers.sprite` — the same bridge the macOS build
uses, which WebKitGTK happens to implement identically.

**Do not edit `app.js`, `serve.py`, `index.html` or `style.css`.** They are shared
with the shipping macOS app; a change here breaks that and almost certainly is not
the fix. If you are convinced one is at fault, verify with §1 step 2 first.

Design rationale is in [PLAN.md](PLAN.md) — especially §2, the list of things that
look obvious and are wrong. Read it before "simplifying" anything.

---

## 1. Bring-up, cheapest first

Run these in order. Each isolates one layer, and the first that fails tells you
where to look. Do not skip ahead — the whole point is to avoid debugging the GUI
when the microphone is the problem.

**1. Pure logic, no GUI, no audio.**
```bash
python3 ~/hermes/linux/commands.py
```
Expect `commands.py: ok`. This runs the spoken-phrase table and the time parser.
A failure here is a real regression and nothing to do with Linux.

**2. The web half, alone.**
```bash
cd ~/hermes && python3 serve.py
```
Then open <http://127.0.0.1:8766/> in a browser. **The entire chat must work here
— typing, replies, the character portrait.** If it does, every later failure is
in the GTK shell, not the app. If it does not, the problem is configuration (a
model backend, an API key), not the port; `serve.py` prints its own diagnosis on
startup. Ctrl-C when done.

**3. GTK and its bindings.**
```bash
python3 -c "import gi; gi.require_version('Gtk','3.0'); from gi.repository import Gtk; print('gtk ok')"
python3 -c "import gi; gi.require_version('WebKit2','4.1'); from gi.repository import WebKit2; print('webkit ok')"
python3 -c "import cairo; print('cairo ok')"
```
GTK **must** be 3.0 — see §5. WebKit failing is survivable; see §3.

**4. Microphone in.**
```bash
parec --format=s16le --rate=16000 --channels=1 | head -c 200000 > /tmp/mic.raw && ls -l /tmp/mic.raw
```
Talk while it runs. A file of roughly 200000 bytes means capture works. Zero bytes
or a hang means no source — `pactl list short sources` to see what exists.

**5. Sound out.**
```bash
espeak-ng "testing one two three"
```
Silence here means the TTS problem is system audio, not `voice.py`.

**6. Speech recognition.**
```bash
~/.local/share/hermes/venv/bin/python -c "import vosk; print('vosk ok')"
ls ~/.local/share/hermes/models/
```
The model directory must contain `vosk-model-small-en-us-0.15`.

**7. Media control.**
```bash
playerctl status
```
`No players found` is fine if nothing is playing. `command not found` is not.

**8. The whole thing, with its output visible.**
```bash
hermes
```
This is the command that matters. It prints warnings that the desktop launcher
swallows. Everything below is about reading that output.

---

## 2. She doesn't appear at all

**Check the paths first.** Two bugs have already been this, and it is the single
most likely class of failure here — the installed layout differs from the
developer's checkout, and only the installed one is broken.

```bash
ls ~/.local/share/hermes/app/characters.json
ls ~/.local/share/hermes/app/body_sprites/ | head
python3 -c "
import os
f='$HOME/.local/share/hermes/app/hermes.py'
here=os.path.dirname(os.path.abspath(f))
app=here if os.path.exists(os.path.join(here,'characters.json')) else os.path.dirname(here)
print('resolved asset root:', app)
print('characters.json:', os.path.exists(os.path.join(app,'characters.json')))
print('body_sprites/  :', os.path.isdir(os.path.join(app,'body_sprites')))
"
```

Both must print `True`. If they do not, `_APP_DIR` in `hermes.py` is resolving
wrongly for this layout — that is the known bug pattern, fixed once already at
`hermes.py:80`. It probes for `characters.json` rather than counting directory
levels; if the installer's layout changed, that probe needs updating, **not** a
hardcoded path.

**If the paths are right but nothing is drawn**, see §5 (transparency and
always-on-top are the risky part).

---

## 3. The chat window won't open

Symptom: she appears, clicking her does nothing, and `hermes` prints a WebKit
warning.

Ubuntu is migrating from `webkit2gtk-4.1` to `webkitgtk-6.0`. **6.0 is GTK4-only
and unusable here** — see §5. If 4.1 is genuinely gone from this release:

```bash
apt-cache search gir1.2-webkit
```

If nothing usable turns up, the intended fallback is **browser mode**: open the
proxy URL in the default browser with `xdg-open` instead of hosting a WebView.
The chat works fully; what is lost is the bridge, so the sprite stops reacting to
her mood and spoken replies stop being spoken. `hermes.py` already imports WebKit
defensively (`hermes.py:942`) — extend that path rather than adding a dependency.

**Do not switch the project to GTK4 to get WebKit 6.0.** §5 explains why that
trades a working sprite for a working chat window.

---

## 4. No icon in the taskbar

GNOME Shell removed the legacy system tray, so `Gtk.StatusIcon` there is silently
a no-op — no icon, no error. The code tries Ayatana AppIndicator first for exactly
this reason (`hermes.py:1570`), falling back to `StatusIcon`, which does work on
XFCE — what Voyager is normally built on.

```bash
python3 -c "import gi; gi.require_version('AyatanaAppIndicator3','0.1'); print('ayatana ok')"
apt-cache search appindicator
```

If the package is missing or renamed in this release, install whatever
`apt-cache` reports and add it to `REQUIRED_PKGS` in `install.sh`.

On GNOME specifically, an extension such as *AppIndicator and KStatusNotifierItem
Support* may be required for any tray icon at all. That is a desktop
configuration issue, not a bug in this code.

**Meanwhile she is still usable** — clicking the sprite opens the chat, and
right-clicking her opens the same menu the tray would. The one thing that genuinely
strands a user is hiding the sprite with no tray to bring it back; if you cannot
get a tray working, remove "Hide Sprite" from the menu.

---

## 5. The sprite looks wrong

The sprite is a borderless, transparent, always-on-top window at a saved screen
position. That combination is the most environment-sensitive thing in the project.

| Symptom | Cause | Fix |
|---|---|---|
| **Black box behind her** | No compositor running, so there is no RGBA visual and the alpha channel has nowhere to go. **Common on XFCE, where compositing is off by default** | XFCE: Settings → Window Manager Tweaks → Compositor → *Enable display compositing*. Otherwise start `picom`. |
| Behind other windows, or in the wrong place | Wayland — it has no protocol for either, so the launcher routes GTK through XWayland | Check `echo $XDG_SESSION_TYPE`. The launcher sets `GDK_BACKEND=x11` only when `$DISPLAY` is set; on a pure-Wayland session with no XWayland there is no fix short of a `gtk-layer-shell` port. Logging into an X11 session is the cheap answer. |
| Squashed, or animating oddly | The idle strip is being cut into the wrong number of cells — `characters.json` was not found, so the 4-cell default is being applied to Hermes' 40-cell strip | This is §2. Fix the path, not the animation. |
| Right, but enormous or tiny | Scale | Tray menu → Appearance → Sprite Size |

**Never migrate this to GTK4 to solve any of the above.** GTK4 removed
`set_keep_above()`, `move()` and all window positioning. It cannot express this
window at all. This is PLAN.md §2.1 and it is not negotiable.

---

## 6. She can't hear me

Work down this list; §1 steps 4 and 6 come first.

1. **Wrong input source.** `pactl list short sources`, then tray → Voice → Input
   Device. A machine with a webcam usually has several, and the default is often
   not the one you talk into.
2. **Wake word not matching.** Recognition spells the name a dozen ways, so the
   matcher deliberately compares only the first four letters of the last word
   (`herm`). Say *"Hey Hermes"*, pause, then the command. Run `hermes` from a
   terminal and watch for the transcript.
3. **Model missing.** `ls ~/.local/share/hermes/models/` — expect
   `vosk-model-small-en-us-0.15`. A failed download leaves an empty directory.
4. **Recognition quality.** The small model is 40 MB and it shows. Any
   `/v1/audio/transcriptions` server (whisper.cpp, faster-whisper) can be pointed
   at instead — see PLAN.md §4.
5. **She hears herself.** The mic is gated while she speaks. If she is
   transcribing her own replies, `externally_speaking` or `_speaking` is not being
   set — `voice.py:419` is the gate.

## 7. She can't speak

`espeak-ng` is the baseline and is always installed; `piper` is better and
optional. If §1 step 5 is silent, it is system audio. If `espeak-ng` works
standalone but she is silent, check that voice replies are on — tray → Voice →
Voice Chat — and that `speak()` is not returning early on the `enabled` check
(`voice.py:349`).

Note `speak()` blocks until the audio finishes, deliberately: `commands.Reader`
is a loop around it. Never call it from the GTK main thread — see §8.

---

## 8. Crashes, freezes, and `Gtk-CRITICAL`

Almost always one thing: **GTK is not thread-safe, and speech recognition runs on
its own thread.**

Every callback out of `voice.py` (`on_wake`, `on_command`, `on_done_speaking`)
arrives on the vosk daemon thread. Every one must be marshalled onto the main loop
before it touches a widget:

```python
GLib.idle_add(lambda: do_the_thing() or False)
```

The `or False` matters — a truthy return reschedules the callback forever.

Symptoms of getting this wrong are indirect and late: an X11 protocol error
minutes after the fact, a freeze, or a `Gtk-CRITICAL` naming a widget unrelated to
what you were doing. If you add any new voice-driven behaviour, marshal it.

The reverse also holds: `voice.speak()` blocks, so calling it *on* the main loop
freezes the UI for the length of the sentence. Speak on a worker thread and
marshal any UI work back.

---

## 9. Before you conclude it's broken

- Re-run the installer. It is idempotent and re-running is the update path:
  `cd ~/hermes && git pull && bash linux/install.sh`
- Read the output of `hermes` from a terminal, not the desktop launcher, which
  discards it.
- `~/.config/hermes/config.json` holds the settings. Deleting it resets to
  first-run without touching anything else.
- Check [FINISH.md](FINISH.md) §6 — the verification list this port never got to
  run. Working through it in order is the most efficient way to find what is
  actually wrong.

## 10. Don't

- Edit `app.js`, `serve.py`, `index.html`, `style.css` — shared with the shipping
  macOS app
- Move to GTK4 — §5
- Add pip dependencies beyond `vosk` — audio capture is `parec`, deliberately
- Add a Spotify API key flow — `playerctl` already does this keylessly
- Replace `GLib.idle_add` marshalling with locks — §8
