# Finishing the Linux port

Companion to [PLAN.md](PLAN.md). That file is the map of the whole port; this one
covers only what is left. Read PLAN.md §2 first — it is the list of things that
look obvious and are wrong, and everything below assumes it.

**State as of commit `58334a5`:** the sprite window, the chat window and its
bridge, the proxy child, the push stream, the phrase table and the voice engine
are all written and correct. What is missing is the layer that joins them, which
is also the feature the whole thing was asked for: **`hermes.py` imports neither
`voice.py` nor `commands.py`, so nothing spoken reaches her.**

Six pieces of work, in the order they should be done. §1 is fifteen minutes and
§2 is one rule you must internalise before touching §3.

Do **not** modify `app.js`, `serve.py`, `index.html` or `style.css`. If you find
yourself editing the web app you have gone wrong — see PLAN.md §2.2.

---

## 1. Small fixes — do these first, they are unambiguous

### 1.1 Strip the demo timer

`hermes.py` `main()` ends with a `GLib.timeout_add_seconds(4, _cycle)` that walks
her through every expression forever, marked *"remove when voice is wired"*.
Delete `exprs`, `_cycle` and the `timeout_add_seconds` call. Shipping it means a
pet that pulls faces at nobody.

### 1.2 Voicebox plays WAV as raw

`voice.py` ~line 252:

```python
proc = subprocess.Popen(["paplay", "--raw", "--rate=22050",
                         "--format=s16le", "--channels=1"], ...)
```

The comment above it says "Voicebox returns WAV; paplay plays it directly" — and
then passes `--raw`, which tells paplay to skip header parsing. The 44-byte header
plays as a click, and any WAV that is not exactly 22050 Hz mono s16le plays at the
wrong pitch. Drop all four flags; `paplay` reads WAV natively:

```python
proc = subprocess.Popen(["paplay"], stdin=subprocess.PIPE, stderr=subprocess.DEVNULL)
```

The `--raw` flags are correct in `_speak_piper` — piper's `--output_raw` really is
headerless 22050 mono. Leave that one alone.

### 1.3 The installer bundles 15 MB of files it is meant to exclude

`make-installer.sh` produced a **55 MB** file against a ~5 MB budget. It tars the
working directory, which contains `*.orig.png` backups and `_source_sheet.png`.
Both `.gitignore` and `build.sh` strip those deliberately — `.gitignore` calls them
"not worth 10MB in history", and `build.sh` does
`find "$WEB/characters" -name '*.orig.png' -delete`.

Add to the `tar` in `make-installer.sh` **and** the `rsync` in `install.sh`:

```
--exclude='*.orig.png' --exclude='_source_sheet.png'
```

Also drop `claude_backend.py`, `tools_build_idle.py`, `tools_build_video_idle.py`
and `tools_build_icons.py` from the tar — `build.sh` ships none of them. Only
`tools_build_char.py` is needed, because "New Character from Image…" runs it.

Expect ~24 MB of art → ~33 MB encoded. If that is still too big to email, ship
`body_sprites/` + `portrait.png` (the default character) and make vera/pip/mubaba
an optional download. Do not go below that — a pet with no artwork is not a pet.

### 1.4 `unzip` and `rsync` are used but never installed

`install.sh` calls `unzip` (line ~103, the vosk model) and `rsync` (line ~125, the
app files), and neither is in `REQUIRED_PKGS`. A minimal Ubuntu has neither. With
`set -euo pipefail` the script dies at that line — *after* it has already taken the
user's password, which is the worst place to fail. Add both:

```sh
REQUIRED_PKGS=( … python3-venv python3-pip curl unzip rsync )
```

### 1.5 The `.desktop` file points at an icon that is never installed

Both `.desktop` files say `Icon=hermes`, but nothing ever puts a `hermes` icon
anywhere. Install one:

```sh
mkdir -p "$HOME/.local/share/icons/hicolor/256x256/apps"
cp "$SOURCE_DIR/Widget/Resources/menubar@2x.png" \
   "$HOME/.local/share/icons/hicolor/256x256/apps/hermes.png"
gtk-update-icon-cache -f -t "$HOME/.local/share/icons/hicolor" 2>/dev/null || true
```

`Widget/` is currently excluded from the tar, so either add that one file
explicitly or move a copy into `linux/`. The tray in §5 needs the same icon.

---

## 2. The threading rule — read this before writing any of §3

**GTK is not thread-safe. Every call that touches a widget must happen on the main
loop thread.**

`voice.py` fires `on_wake`, `on_command` and `on_done_speaking` from
`_listen_loop`, which runs on the daemon thread started in `Voice.start()`
(`voice.py:318`). Those callbacks want to show the bubble, show the chat, and set
the sprite's expression — all GTK. Calling GTK from that thread produces an X11
protocol error or a silent hang, usually minutes later and nowhere near the cause.

`hermes.py` currently contains **two** `GLib.idle_add` calls in 1,325 lines. That
is not enough for what §3 adds.

The rule: **every voice callback body runs inside `GLib.idle_add`.** Wrap once, at
the boundary, so the handlers below can be written as ordinary code:

```python
def on_main(fn):
    """Marshal a voice-thread callback onto the GTK main loop.

    Returning False from the idle handler is required — a truthy return
    reschedules it and the callback fires forever.
    """
    def wrapper(*args):
        GLib.idle_add(lambda: (fn(*args), False)[1])
    return wrapper

voice.on_wake    = on_main(handle_wake)
voice.on_command = on_main(handle_command)
voice.on_done_speaking = on_main(handle_done_speaking)
```

Note the `False`. `GLib.idle_add` reschedules the callback if it returns anything
truthy, and a handler that implicitly returns `None` is fine — but one that returns
the result of, say, `chat.toggle()` is not. The existing two calls in `hermes.py`
already use the `or False` idiom; be consistent.

The inverse also holds: **`voice.speak()` blocks** (it waits on the piper/espeak
subprocess) and `commands.Reader` is a loop around it. Never call `speak()` from
the main loop — it freezes the UI for the length of the sentence. Speak on a
worker thread and marshal any UI work back with `idle_add`.

---

## 3. Wire voice and commands into `hermes.py`

Add to `main()`, after the chat window exists.

### 3.1 Construct

```python
import voice as voice_mod
import commands as cmd

media     = cmd.Media()
radio     = cmd.Radio()
reader    = cmd.Reader(speak=lambda t: v.speak(t, force=True),
                       on_speaking=lambda on: setattr(v, "externally_speaking", on))
v         = voice_mod.Voice(config)
scheduler = cmd.Scheduler(on_fire=on_main(handle_fire))
```

`Reader` takes `speak` as a callable and depends on it blocking — that is why it is
a loop and not a callback chain. Mind the construction order: `reader` references
`v`, so build `v` first or bind lazily.

### 3.2 Replace the placeholder reply handler

`main()` currently has `chat.on_reply = lambda text: print(...)`. It should speak,
and bubble when the chat is not on screen:

```python
def handle_reply(text):
    threading.Thread(target=lambda: v.speak(text), daemon=True).start()
    if not chat.is_visible() and not v.background_mode:
        bubble.show(sprite.head_anchor())
chat.on_reply = handle_reply
```

Same treatment for the push handler — a pushed message is the case the bubble
exists for.

### 3.3 Wake

From `main.swift:289`. Ducking is what stops her talking over the music she is
being asked about:

```python
def handle_wake():
    if v.duck_media:
        media.pause()          # no-op if nothing is playing
        radio.pause()          # no-op if no stream is on
    if reader.is_reading:      # unconditional — she cannot be heard over narration
        reader.pause()
        state["paused_reading_on_wake"] = True
    if not v.background_mode:
        bubble.show(sprite.head_anchor(), text="…")
```

`handle_done_speaking` is the mirror: `media.resume()`, `radio.resume()`,
`reader.resume()`, and clear the flag. All three resumes are guarded internally and
will not start something that was off.

### 3.4 Command dispatch

```python
def handle_command(text):
    # "stop" during a reading means the book. Out of that context it is too
    # vague to act on and goes to the AI like anything else (main.swift:258).
    bare = text.strip().lower().strip(".,!?")
    if state.get("paused_reading_on_wake") and bare in (
            "stop", "stop it", "shut up", "enough", "never mind"):
        reader.stop()
        return

    hit = cmd.match(text)
    if hit:
        dispatch(hit)
        return

    # Not a command — send it as the user. Showing the chat is not politeness:
    # WebKit suspends a page whose window has never been shown, and a suspended
    # page queues the message instead of sending it.
    if v.background_mode:
        chat.wake()
    else:
        chat.show(_sprite_rect(sprite))
    chat.send(text)
```

Full dispatch table. `commands.match()` returns `(kind, *args)`; every kind below
must be handled, and every user-visible outcome is spoken with `force=True` so it
is heard even with voice replies off:

| kind | action |
|---|---|
| `hide_sprite` / `show_sprite` | `sprite.set_visible(False/True)` |
| `stop_talking` | `v.stop_speaking()`; `bubble.hide()` |
| `open_settings` / `open_help` | open the settings/help window (§5) |
| `reload_chat` | `chat.reload()` |
| `restart` | re-exec `sys.executable` with `sys.argv` |
| `voice_off` / `voice_on` | `v.enabled = False/True` |
| `background_on` / `background_off` | `v.background_mode = True/False` |
| `switch_backend(name)` | POST `/api/backend`, then `chat.system(f"Backend: {name}")` |
| `pause_media` / `resume_media` | `media.play_pause()` |
| `next_track` / `previous_track` | `media.next_track()` / `media.previous_track()` |
| `what_playing` | `media.now_playing()` or "Nothing is playing." |
| `play_spotify(q)` | `media.play_search(q)`; on False say Spotify isn't running |
| `play_radio(genre)` | `""` → favourites, else `radio.search(genre)` → `radio.results`, `radio.index = 0`, play first, say its name. Empty → "No stations found for {genre}." |
| `stop_radio` | `radio.stop()`; "Radio stopped." |
| `next_station` | `radio.next_station()`; None → "Search for a station first." |
| `save_station` | `radio.save_current()`; None → "Nothing is playing to save." |
| `what_station` | `radio.current["name"]` or "Nothing is playing on the radio." |
| `read_file(name)` | `reader.find(name)` → `reader.start()`. No match → say so and list `reader.files()` |
| `pause_reading` / `resume_reading` | `reader.pause()` / `reader.resume()` |
| `back_up` / `skip_ahead` | `reader.back_up()` / `reader.skip_ahead()` |
| `bookmark` | `reader.bookmark()`; "Bookmarked." |
| `stop_reading` | `reader.stop()` |
| `set_alarm(when)` | `cmd.parse_when(when)`; None → "I didn't catch when. Try 'set an alarm for 7 a.m.' or 'in ten minutes'." Else `scheduler.add(fire, "alarm", daily=daily)` and confirm the time back |
| `set_reminder(when, what)` | same, `scheduler.add(fire, "say", what, daily)` |
| `set_briefing(when)` | same, `scheduler.add(fire, "ask", …, daily)` |
| `cancel_alarms` | `scheduler.cancel_all()`; "Cancelled." |
| `list_alarms` | `scheduler.summary()` |

Always confirm a scheduled time by speaking it back. A misheard alarm that is
never read back is discovered at 3am.

### 3.5 Scheduler firing

```python
def handle_fire(entry):
    action, arg = entry["action"], entry.get("arg", "")
    if action == "alarm":
        # Repeat until told to stop — that is what makes it an alarm and not a
        # notification. "stop the alarm" is already in the phrase table.
        state["alarm_ringing"] = True
        ...
    elif action == "say":
        v.speak(arg, force=True)
    elif action == "ask":
        chat.wake(); chat.send(arg)   # the reply comes back through on_reply
```

`ask` needs no special handling for the answer — it arrives as a normal reply and
the existing `on_reply` speaks it.

### 3.6 Start it

```python
if config.get("voice.enabled", True):
    v.start()
```

and `v.stop()`, `scheduler.stop()`, `radio.stop()`, `reader.stop()` in the
`finally:` block beside the existing `push.stop()` / `proxy.stop()`.

---

## 4. The bubble window

`hermes.py` has no bubble. She currently has no way to say anything when the chat
is hidden, which is most of the time. Port `BubbleWindow.swift`.

Same window recipe as the sprite (PLAN.md §2.8) — its own `Gtk.WindowType.POPUP`
with an RGBA visual, **not** a widget inside the sprite window. It has to float
clear of the sprite's bounds and past the screen edge she is parked against, which
is the thing a DOM element in the web app could not do and half the reason the
sprite is native at all.

- 116 × 62, drawn with cairo: rounded rect, 1px border, a tail triangle
- Anchored at `sprite.head_anchor()` — the top of her head, `384 − 112 = 272` up
  from the design box's bottom edge, times `scale`
- Placed up and to the right of the head, then clamped inside the monitor work
  area; if clamping would push it across her, flip to her left instead
- Auto-hides after **6 s** (`GLib.timeout_add_seconds`; reset the timer on every
  `show`, and cancel it on `hide` or the old timer hides the new bubble)
- Click → hide, then open the chat
- Colours from `style.css` `--panel-deep` `#0a1748`, border `--accent`

Show it for: a reply while the chat is hidden, a pushed message, and the wake word
(`"…"`). Never in background mode.

---

## 5. The tray icon and the real menu

There is no `AppIndicator` import anywhere in `hermes.py`. Right-clicking the
sprite is the only way to reach a menu, and if she is hidden there is no way at
all — `hide_sprite` currently strands the user with no route back except killing
the process.

### 5.1 The indicator, with the fallback chain from PLAN.md §2.6

```python
def _make_tray(menu, icon_path):
    for lib, ver in (("AyatanaAppIndicator3", "0.1"), ("AppIndicator3", "0.1")):
        try:
            gi.require_version(lib, ver)
            mod = getattr(__import__("gi.repository", fromlist=[lib]), lib)
        except (ValueError, ImportError):
            continue
        ind = mod.Indicator.new("hermes", icon_path,
                                mod.IndicatorCategory.APPLICATION_STATUS)
        ind.set_status(mod.IndicatorStatus.ACTIVE)
        ind.set_menu(menu)
        return ind
    # Deprecated since 3.14 and still works everywhere; the alternative is no
    # tray at all, which strands a hidden sprite.
    icon = Gtk.StatusIcon.new_from_file(icon_path)
    icon.connect("popup-menu",
                 lambda i, b, t: menu.popup(None, None, None, None, b, t))
    return icon
```

Keep a reference on something long-lived. A garbage-collected indicator silently
removes itself from the tray.

### 5.2 The menu

`_build_tray_menu` is 5 items. `main.swift:499` has about 20. Build the full tree
and share the same `Gtk.Menu` between the tray and the sprite's right-click, as
macOS does:

```
Show Chat / Show Sprite                         (checkmarks, tracking real state)
─
Appearance ▸ Sprite Size ▸ 50 / 75 / 100 / 125%
            Character ▸ <from characters.json> · New Character from Image… · Import… · Reveal Folder
            Reset Position
Agent      ▸ Backend ▸ <from /api/backend> · Profile ▸ · Working Folder… · Set Up Model…
Voice      ▸ Voice Chat ☑ · Voice Replies Only ☑ · Voice Settings…
            Voice ▸ <piper voices + Voicebox profiles>
            Input Device ▸ <pactl list short sources>
            Add Reading File… · Reading List…
─
Hermes     ▸ Reload Chat · Restart Hermes · Open in Browser · Launch at Login ☑
Hermes Help
─
Quit
```

Notes that will otherwise cost you an afternoon:

- **Character switching** must call both `sprite.set_character()` *and*
  `chat.set_character(name)`, or the portrait and the desktop sprite disagree.
  `chat.set_character` goes through `app.js`'s own `applyCharacter` — that function
  already knows the `annoyed`→`angry.png` and `blush`→`flustered.png` filename
  mismatches, and duplicating that knowledge in Python is how the two drift apart.
- **Backend** and **Profile** submenus are populated from `serve.py` at menu-open
  time (`GET /api/backend`, `/api/profile`), not at launch — `main.swift:1410`
  rebuilds them in `menuNeedsUpdate`. Connect to the menu's `show` signal.
- **Input Device** comes from `pactl list short sources`; pass the chosen name to
  `parec --device=`.
- **Launch at Login** just writes or deletes
  `~/.config/autostart/hermes.desktop` — the installer already writes it.
- **Open in Browser** is `xdg-open` on `proxy.url`.
- Dropped deliberately: *Check for Updates…* (re-run the installer) and *Spotify
  Keys…* (playerctl needs none). Do not add them back.

`Voice Settings…` and `Hermes Help` are the two windows with no equivalent yet.
Neither is load-bearing — a `Gtk.MessageDialog` listing the wake word and the main
spoken commands beats nothing, and `Help.swift` has the text worth copying.

---

## 6. Verification

In this order. Each step is the cheapest thing that fails if the previous broke.

1. `python3 linux/commands.py` → `commands.py: ok` (runs on macOS too)
2. `hermes` — sprite appears, transparent, on top, draggable, position survives a
   restart. **No expression cycling** (§1.1).
3. Tray icon present. Hide the sprite from it, then bring it back — the route back
   is the thing that was missing.
4. Open the chat, send a message. Her face changes as the reply streams: that is
   the bridge working end to end.
5. Voice off, then on. `journalctl --user -f` or the terminal should show no GTK
   warnings — `Gtk-CRITICAL` or `Gdk-ERROR` here means §2 was not followed.
6. "Hey Hermes, what time is it" → spoken reply.
7. "Hey Hermes — hey Hermes, what time is it" → **one** send, not two. The last
   wake word wins; a false start must not be sent.
8. "Hey Hermes, pause the music" with Spotify playing → pauses, and does not reach
   the AI.
9. "Hey Hermes, set a timer for 1 minute" → confirms the time back, fires.
10. Play something, then "Hey Hermes" → music ducks; when she finishes, it resumes.
11. Fresh user account, full install from `hermes-linux-installer.sh`. **This is
    the only test that matters for the deliverable** — the friend has none of the
    build dependencies you accumulated while developing.

---

## 7. Do not

- Modify `app.js`, `serve.py`, `index.html`, `style.css` — PLAN.md §2.2
- Switch to GTK4 — it cannot position or stack the sprite window at all, §2.1
- Add `sounddevice` or any pip dependency beyond `vosk` — §2.4
- Add a Spotify Web API key flow — `playerctl` covers it keylessly
- Re-add Sparkle or any updater — re-running the installer is the updater
- Call GTK from the voice thread — §2
