"""Spoken commands, and the Linux services they drive.

The phrase table is a straight port of `VoiceCommands.swift` — same phrases, same
order, same fall-through to the AI when nothing matches. It is ported rather than
shared because it is the one piece of the widget with no runtime: a dict and a
handful of prefix tests, which is smaller than any mechanism for sharing it would
be.

The services underneath are where Linux is genuinely less work than macOS:

  * `Media` is `playerctl`, which speaks MPRIS — the desktop bus every Linux
    player already implements. That single binary replaces both
    `MediaController.swift` (CGEvent media-key simulation) and
    `SpotifyController.swift` (an OAuth client-credentials flow and AppleScript),
    and it does more than either: real next/previous/metadata against Spotify,
    VLC, mpv, Firefox and anything else that is playing, with no API keys to
    register and no per-app automation prompt.
  * `Radio` is `mpv`, which plays a stream URL as a subprocess. AVPlayer's job,
    minus owning the strong reference that AVPlayer needed to not dealloc.

`Scheduler` and `Reader` are ports — there was no system service doing that work
on macOS either.
"""

import json
import os
import re
import shutil
import subprocess
import threading
import time
import urllib.parse
import urllib.request

# Everything the user accumulates lives here, exactly as it does on macOS, so a
# reading list or a favourites file copied between the two machines just works.
FOLDER = os.path.expanduser("~/HermesReading")


def _folder():
    os.makedirs(FOLDER, exist_ok=True)
    return FOLDER


def _read_json(name, default):
    try:
        with open(os.path.join(FOLDER, name)) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def _write_json(name, value):
    path = os.path.join(_folder(), name)
    # Write-then-rename: an alarm file half-written by a crash is an alarm file
    # that no longer parses, and the whole schedule would silently vanish.
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(value, f, indent=2)
    os.replace(tmp, path)


# ── The phrase table ──────────────────────────────────────────────────────────
#
# A command is a tuple: (kind, *args). Tuples rather than a class because every
# consumer immediately unpacks them, and `("read_file", name)` reads the same as
# the Swift `.readFile(name)` it came from.

_EXACT = {
    "go quiet": ("hide_sprite",),
    "come back": ("show_sprite",),
    "show yourself": ("show_sprite",),
    "hide yourself": ("hide_sprite",),
    "hide": ("hide_sprite",),
    "stop talking": ("stop_talking",),
    "be quiet": ("stop_talking",),
    "open settings": ("open_settings",),
    "voice settings": ("open_settings",),
    "open help": ("open_help",),
    "help": ("open_help",),
    "reload chat": ("reload_chat",),
    "reload": ("reload_chat",),
    "restart hermes": ("restart",),
    "turn voice off": ("voice_off",),
    "stop listening": ("voice_off",),
    "turn voice on": ("voice_on",),
    "start listening": ("voice_on",),
    "background mode on": ("background_on",),
    "voice only": ("background_on",),
    "voice replies only": ("background_on",),
    "background mode off": ("background_off",),
    "show windows": ("background_off",),
    # --- Media control ---
    "pause music": ("pause_media",),
    "pause the music": ("pause_media",),
    "pause podcast": ("pause_media",),
    "pause spotify": ("pause_media",),
    "stop spotify": ("pause_media",),
    "pause the podcast": ("pause_media",),
    "play music": ("resume_media",),
    "resume music": ("resume_media",),
    "play the music": ("resume_media",),
    "play podcast": ("resume_media",),
    "play the podcast": ("resume_media",),
    "resume the podcast": ("resume_media",),
    "resume the music": ("resume_media",),
    "next track": ("next_track",),
    "skip song": ("next_track",),
    "next song": ("next_track",),
    "previous track": ("previous_track",),
    "go back a track": ("previous_track",),
    "what's playing": ("what_playing",),
    "what song is this": ("what_playing",),
    "what's this song": ("what_playing",),
    # --- Web radio ---
    "play radio": ("play_radio", ""),
    "stop the radio": ("stop_radio",),
    "stop radio": ("stop_radio",),
    "next station": ("next_station",),
    "next radio station": ("next_station",),
    "save this station": ("save_station",),
    "save station": ("save_station",),
    "what's playing on the radio": ("what_station",),
    "what station is this": ("what_station",),
    # --- Scheduler ---
    "cancel the alarm": ("cancel_alarms",),
    "cancel alarm": ("cancel_alarms",),
    "cancel the alarms": ("cancel_alarms",),
    "cancel my alarms": ("cancel_alarms",),
    "stop the alarm": ("cancel_alarms",),
    "stop alarm": ("cancel_alarms",),
    "cancel the timer": ("cancel_alarms",),
    "what alarms are set": ("list_alarms",),
    "what alarms do i have": ("list_alarms",),
    "what's scheduled": ("list_alarms",),
    "what is scheduled": ("list_alarms",),
}


def normalize(text):
    """Lowercase, trim, collapse whitespace runs to single spaces."""
    return re.sub(r"\s+", " ", text.lower().strip())


def match(text):
    """Spoken text (wake word already stripped) to a command, or None.

    None means "send it to the AI as a normal message" — the default, and the
    reason every fuzzy test below is written to be hard to trigger by accident.
    """
    s = normalize(text)

    hit = _EXACT.get(s)
    if hit:
        return hit

    # "restart" alone is ambiguous — let the AI have it.
    if s == "restart":
        return None

    # Backend switch: "switch to hermes", "use claude". The full phrase is
    # checked so "use the hermes api key" doesn't hijack the backend.
    for prefix in ("switch to ", "use "):
        if s.startswith(prefix):
            tail = s[len(prefix):].strip(" .,!?;:'\"")
            if tail in ("hermes", "claude"):
                return ("switch_backend", tail)
            break

    # Fuzzy contains, for phrases unlikely to appear inside a real question.
    if "stop talking" in s or "be quiet" in s:
        return ("stop_talking",)
    if "go quiet" in s:
        return ("hide_sprite",)
    if "come back" in s:
        return ("show_sprite",)

    # --- Scheduler (fuzzy) ---
    # Before the radio/media "play" checks: none of these start with "play", but
    # a time phrase can contain anything, so they get first refusal.
    if any(p in s for p in ("stop the alarm", "cancel the alarm",
                            "cancel my alarm", "cancel the timer")):
        return ("cancel_alarms",)
    if "what alarms" in s or "what's scheduled" in s or "what is scheduled" in s:
        return ("list_alarms",)

    if s.startswith("remind me "):
        tail = s[len("remind me "):]
        # Split at the " to " whose left half actually reads as a time, so
        # "remind me at 2 to go to the bank" keeps the whole errand. Splitting on
        # a fixed occurrence cannot do this: the first " to " is wrong for
        # "remind me to go to the bank at 2" and the last is wrong for the bank
        # errand above. Asking the time parser is the only thing that tells the
        # two apart, and it is already here.
        for m in re.finditer(" to ", tail):
            when, what = tail[:m.start()], tail[m.end():]
            if when and what and parse_when(when):
                return ("set_reminder", when, what)
        # Reversed: "remind me to call mom at 5" — the time trails instead.
        if tail.startswith("to "):
            for joiner in (" at ", " in "):
                head, sep, _ = tail.rpartition(joiner)
                if sep:
                    what = head[3:]
                    # Keep the "in"/"at" — the time parser wants it for
                    # "in 10 minutes".
                    when = tail[len(head) + 1:]
                    if when and what:
                        return ("set_reminder", when, what)
                    break

    for prefix in ("brief me ", "briefing "):
        if s.startswith(prefix):
            when = s[len(prefix):]
            if when:
                return ("set_briefing", when)

    for prefix in ("set an alarm for ", "set the alarm for ", "set alarm for ",
                   "set a timer for ", "set the timer for ", "set timer for ",
                   "wake me up ", "wake me "):
        if s.startswith(prefix):
            when = s[len(prefix):]
            if when:
                return ("set_alarm", when)

    # --- Spotify search (fuzzy) ---
    # Runs before radio and media so "play some jazz on spotify" isn't eaten by
    # the generic "play music" contains check further down.
    query = _spotify_query(s)
    if query:
        return ("play_spotify", query)

    # --- Web radio (fuzzy) ---
    if s == "play radio":
        return ("play_radio", "")
    if s.startswith("play "):
        tail = s[len("play some "):] if s.startswith("play some ") else s[len("play "):]
        if tail.endswith(" radio"):
            genre = tail[: -len(" radio")].strip()
            if genre:
                return ("play_radio", genre)
    if "next station" in s or "next radio station" in s:
        return ("next_station",)
    if "stop the radio" in s or "stop radio" in s:
        return ("stop_radio",)
    if "save this station" in s or "save station" in s:
        return ("save_station",)
    if ("what station is this" in s or "what's playing on the radio" in s
            or "what is playing on the radio" in s):
        return ("what_station",)

    # --- Media control (fuzzy) ---
    if any(p in s for p in ("pause music", "pause the music",
                            "pause podcast", "pause the podcast")):
        return ("pause_media",)
    if any(p in s for p in ("resume music", "resume the podcast",
                            "play music", "play the music", "play podcast")):
        return ("resume_media",)
    if "next track" in s or "skip song" in s or "next song" in s:
        return ("next_track",)
    if "previous track" in s or "go back a track" in s:
        return ("previous_track",)
    if any(p in s for p in ("what's playing", "what song is this",
                            "what's this song", "what is playing")):
        return ("what_playing",)

    # --- Reader (audiobook mode) ---
    # Exact phrases before the generic "read me X" prefix, so they win.
    if s in ("pause", "pause reading"):
        return ("pause_reading",)
    if s in ("resume", "resume reading", "continue reading", "continue my book"):
        return ("resume_reading",)
    if s in ("back up", "go back"):
        return ("back_up",)
    if s in ("skip ahead", "skip", "next paragraph"):
        return ("skip_ahead",)
    if s in ("bookmark this", "bookmark", "save my place", "bookmark it",
             "mark my place"):
        return ("bookmark",)
    if s in ("stop reading", "stop the book", "stop the reading"):
        return ("stop_reading",)

    if s.startswith("read me "):
        name = s[len("read me "):]
        if name:
            return ("read_file", name)
    if s.startswith("read "):
        tail = s[len("read "):]
        # "read" and "read me" alone are ambiguous — the AI can have them.
        if tail and tail != "me" and not tail.startswith("me "):
            return ("read_file", tail)

    return None


def _spotify_query(s):
    """Pull a Spotify search query out of a phrase, or None if it isn't one.

    Two shapes count: anything ending in "on spotify" (the explicit ask), and
    "play the X playlist" (unambiguous — nothing else here plays playlists).
    """
    body = s
    head, sep, _ = body.rpartition(" on spotify")
    if sep:
        body = head
    elif not (body.startswith("play ") and body.endswith(" playlist")):
        return None
        # The "playlist" wording is kept when it does match — it steers the
        # search toward one.

    for prefix in ("play some ", "play the ", "play me ", "play ", "put on the ",
                   "put on ", "start the ", "start ", "search spotify for ",
                   "search for ", "find me ", "find "):
        if body.startswith(prefix):
            body = body[len(prefix):]
            break
    body = body.strip(" .,!?;:'\"")
    return body or None


# ── Media, via MPRIS ──────────────────────────────────────────────────────────

class Media:
    """Pause, resume and track control for whatever is playing.

    `playerctl` is the whole implementation. It talks MPRIS over D-Bus, which
    Spotify, VLC, mpv, Rhythmbox, Firefox and Chromium all implement, so there is
    no app to name and no key to register — the two things that made the macOS
    version two files and an OAuth flow.

    `--ignore-player=mpv` keeps the radio out of it: the radio has its own
    controls, and "pause the music" should not stop a stream the user asked for
    separately.
    """

    def __init__(self):
        self.available = shutil.which("playerctl") is not None
        # True between a pause() and its matching resume(), so a resume() with
        # nothing paused cannot start playback in a silent room.
        self._paused = False

    def _run(self, *args):
        if not self.available:
            return ""
        try:
            out = subprocess.run(
                ["playerctl", "--ignore-player=mpv", *args],
                capture_output=True, text=True, timeout=3)
            return out.stdout.strip()
        except (OSError, subprocess.SubprocessError):
            return ""

    def _playing(self):
        return self._run("status").lower() == "playing"

    def pause(self):
        """Pause only what is actually playing, and remember that we did."""
        if self._paused or not self._playing():
            return
        self._run("pause")
        self._paused = True

    def resume(self):
        """Resume only if `pause()` actually paused something."""
        if not self._paused:
            return
        self._run("play")
        self._paused = False

    # The menu and voice paths below are unconditional — the user asked, so the
    # `_paused` bookkeeping does not apply.
    def play_pause(self):
        self._run("play-pause")
        self._paused = False

    def next_track(self):
        self._run("next")

    def previous_track(self):
        self._run("previous")

    def now_playing(self):
        """"Artist — Title", or None when nothing is playing."""
        if not self._playing():
            return None
        title = self._run("metadata", "xesam:title")
        artist = self._run("metadata", "xesam:artist")
        if not title:
            return None
        return f"{artist} — {title}" if artist else title

    def play_search(self, query):
        """Best effort "play X on Spotify" without the Web API.

        `playerctl open` hands a URI to the running player. Spotify resolves a
        `spotify:search:` URI by opening that search in its own window, which is
        as far as anything keyless goes: the Web API needs a registered client id
        and secret for even a public catalogue query, and asking a
        tech-illiterate user to register a developer app to say "play some jazz"
        is not a trade worth making.

        ponytail: returns False when Spotify isn't running rather than launching
        it — a voice command that silently opens an app is startling. Add the
        Web API client-credentials flow only if search-and-play-exactly is worth
        a key.
        """
        if not self.available:
            return False
        players = self._run("-l").splitlines()
        if not any(p.startswith("spotify") for p in players):
            return False
        uri = "spotify:search:" + urllib.parse.quote(query)
        try:
            subprocess.run(["playerctl", "-p", "spotify", "open", uri],
                           capture_output=True, timeout=3)
            return True
        except (OSError, subprocess.SubprocessError):
            return False


# ── Web radio, via mpv ────────────────────────────────────────────────────────

class Radio:
    """Internet radio from radio-browser.info, played by mpv.

    Ducking mirrors `Media`: pause on the wake word, resume when she finishes
    speaking, and only if a stream was actually running.
    """

    API = "https://de1.api.radio-browser.info/json"

    def __init__(self):
        self.available = shutil.which("mpv") is not None
        self._proc = None
        self.playing = False
        self.current = None      # {"name":…, "url":…}
        self.results = []        # last search, for "next station"
        self.index = 0
        self._paused = False

    # -- search --

    def search(self, genre):
        """Stations for a genre, best first. By tag, then by name."""
        for kind in ("bytag", "byname"):
            url = (f"{self.API}/stations/{kind}/{urllib.parse.quote(genre)}"
                   "?limit=10&order=clickcount&reverse=true")
            try:
                req = urllib.request.Request(url, headers={"User-Agent": "HermesWidget/1.0"})
                with urllib.request.urlopen(req, timeout=8) as r:
                    rows = json.load(r)
            except Exception:
                continue
            found = []
            for row in rows:
                # url_resolved has already followed the playlist redirect the
                # raw `url` often is; mpv copes with either, but the resolved
                # one starts faster.
                stream = row.get("url_resolved") or row.get("url") or ""
                if stream.startswith("http"):
                    found.append({"name": row.get("name", "").strip() or "Unknown",
                                  "url": stream})
            if found:
                return found
        return []

    # -- playback --

    def play(self, station):
        self.current = station
        self.stop(keep_current=True)
        if not self.available:
            return False
        try:
            self._proc = subprocess.Popen(
                ["mpv", "--no-video", "--really-quiet", "--no-terminal", station["url"]],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                stdin=subprocess.DEVNULL)
        except OSError:
            return False
        self.playing = True
        self._paused = False
        return True

    def dead(self):
        """True when mpv gave up on the stream — a dead URL exits within seconds."""
        return self._proc is not None and self._proc.poll() is not None

    def next_station(self):
        if not self.results:
            return None
        self.index = (self.index + 1) % len(self.results)
        station = self.results[self.index]
        self.play(station)
        return station

    def stop(self, keep_current=False):
        if self._proc and self._proc.poll() is None:
            self._proc.terminate()
            try:
                self._proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                self._proc.kill()
        self._proc = None
        self.playing = False
        self._paused = False
        if not keep_current:
            self.current = None

    # mpv has no pause over a pipe without --input-ipc-server, and ducking a
    # live stream by pausing it would only buffer. Stopping and restarting is
    # what a listener expects from a stream anyway: you rejoin live, not where
    # you left off.
    def pause(self):
        if not self.playing:
            return
        station = self.current
        self.stop(keep_current=True)
        self.current = station
        self._paused = True

    def resume(self):
        if self._paused and self.current:
            self.play(self.current)

    # -- favourites --

    def favorites(self):
        rows = _read_json(".radio-favorites.json", [])
        return [r for r in rows if isinstance(r, dict) and r.get("url")]

    def save_current(self):
        """Add the current station. Dedupes on URL."""
        if not self.current:
            return False
        favs = self.favorites()
        if any(f["url"] == self.current["url"] for f in favs):
            return True
        favs.append(self.current)
        _write_json(".radio-favorites.json", favs)
        return True


# ── Scheduler ─────────────────────────────────────────────────────────────────

class Scheduler:
    """Alarms, timers and briefings — cron by voice.

    The app already runs all day, so a JSON file checked by a timer beats a
    systemd user unit: it can speak, and it can ask the AI a question.

    ponytail: the machine must be awake to fire. Nothing here schedules a wake —
    a late entry fires as soon as the machine is back.
    """

    def __init__(self, on_fire):
        self.on_fire = on_fire
        self.entries = [e for e in _read_json(".schedule.json", []) if "fire" in e]
        # 15s granularity: nobody notices an alarm a few seconds late, and a
        # per-second timer would wake the CPU 86,400 times a day for nothing.
        self._stop = threading.Event()
        threading.Thread(target=self._loop, daemon=True).start()

    def _loop(self):
        while not self._stop.wait(15):
            now = time.time()
            due = [e for e in self.entries if e["fire"] <= now]
            if not due:
                continue
            for entry in due:
                if entry.get("repeats") == "daily":
                    # Roll forward past however many days were missed while the
                    # machine slept, so a daily alarm does not fire in a burst.
                    while entry["fire"] <= now:
                        entry["fire"] += 86400
                else:
                    self.entries.remove(entry)
                self.on_fire(entry)
            self._save()

    def add(self, fire, action, arg="", daily=False):
        self.entries.append({"fire": fire, "repeats": "daily" if daily else "once",
                             "action": action, "arg": arg})
        self.entries.sort(key=lambda e: e["fire"])
        self._save()

    def cancel_all(self):
        count = len(self.entries)
        self.entries = []
        self._save()
        return count

    def summary(self):
        if not self.entries:
            return "Nothing is scheduled."
        parts = []
        for e in self.entries[:5]:
            when = time.strftime("%-I:%M %p", time.localtime(e["fire"])).lower()
            label = {"alarm": "an alarm", "say": "a reminder",
                     "ask": "a briefing"}.get(e["action"], "something")
            parts.append(f"{label} at {when}"
                         + (", every day" if e.get("repeats") == "daily" else ""))
        return "You have " + ", and ".join(parts) + "."

    def _save(self):
        _write_json(".schedule.json", self.entries)

    def stop(self):
        self._stop.set()


def parse_when(phrase):
    """A spoken time phrase to (epoch seconds, repeats daily), or None.

    Handles the three shapes people actually say: "in ten minutes", "at 7 a.m.",
    and a bare "7:30". Anything else is refused rather than guessed at — an alarm
    that fires at the wrong time is worse than one that was never set, and the
    caller says so out loud when this returns None.
    """
    s = normalize(phrase).replace(".", "")
    daily = False
    for marker in ("every day", "everyday", "daily"):
        if marker in s:
            daily = True
            s = s.replace(marker, " ").strip()
    s = re.sub(r"\s+", " ", s).strip()

    words = {"one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
             "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11,
             "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30,
             "forty": 40, "forty five": 45, "forty-five": 45, "fifty": 50,
             "sixty": 60, "half": 30, "a": 1, "an": 1}

    # "in ten minutes" / "in 2 hours" / "in 30 seconds"
    m = re.match(r"^in ([\w\s-]+?) (second|minute|hour)s?$", s)
    if m:
        raw, unit = m.group(1).strip(), m.group(2)
        n = int(raw) if raw.isdigit() else words.get(raw)
        if n:
            scale = {"second": 1, "minute": 60, "hour": 3600}[unit]
            return time.time() + n * scale, False

    # "at 7 am", "7:30 pm", "at 7", "at seven"
    m = re.search(r"(?:^|\bat )(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$", s)
    if not m:
        spelled = re.search(r"(?:^|\bat )([a-z]+)\s*(am|pm)?$", s)
        if spelled and words.get(spelled.group(1), 0) and words[spelled.group(1)] <= 12:
            hour, minute, ampm = words[spelled.group(1)], 0, spelled.group(2)
        else:
            return None
    else:
        hour = int(m.group(1))
        minute = int(m.group(2) or 0)
        ampm = m.group(3)

    if hour > 23 or minute > 59:
        return None
    if ampm == "pm" and hour < 12:
        hour += 12
    elif ampm == "am" and hour == 12:
        hour = 0
    elif not ampm and hour < 7:
        # No meridiem and an implausible hour to be woken: "at 5" means the
        # afternoon unless someone says "a m".
        hour += 12

    now = time.localtime()
    fire = time.mktime((now.tm_year, now.tm_mon, now.tm_mday, hour, minute, 0,
                        0, 0, -1))
    if fire <= time.time():
        fire += 86400          # already gone today — mean tomorrow
    return fire, daily


# ── Reader ────────────────────────────────────────────────────────────────────

class Reader:
    """Audiobook mode for the user's own text files.

    "Hey Hermes, read me widget notes" → reads ~/HermesReading/widget_notes.txt
    paragraph by paragraph, bookmarking as it goes. It borrows the voice engine's
    synthesiser rather than owning one, and `speak` is expected to block until the
    paragraph has been spoken — that is what makes the loop below a loop instead
    of a delegate callback chain.
    """

    def __init__(self, speak, on_speaking=None):
        self._speak = speak
        self._on_speaking = on_speaking or (lambda on: None)
        self.paragraphs = []
        self.index = 0
        self.filename = ""
        self.reading = False
        self.paused = False
        self._thread = None
        self.bookmarks = _read_json(".bookmarks.json", {})

    @property
    def is_reading(self):
        """Reading and not paused — the state the wake word pauses."""
        return self.reading and not self.paused

    def files(self):
        try:
            return sorted(f for f in os.listdir(_folder())
                          if not f.startswith(".")
                          and f.lower().endswith((".txt", ".md", ".text")))
        except OSError:
            return []

    def find(self, spoken):
        """Match a spoken name to a file. "widget notes" → widget_notes.txt."""
        want = re.sub(r"[^a-z0-9]", "", spoken.lower())
        if not want:
            return None
        candidates = self.files()
        for name in candidates:
            stem = re.sub(r"[^a-z0-9]", "", os.path.splitext(name)[0].lower())
            if stem == want:
                return name
        for name in candidates:
            stem = re.sub(r"[^a-z0-9]", "", os.path.splitext(name)[0].lower())
            if want in stem or stem in want:
                return name
        return None

    def start(self, filename):
        self.stop()
        path = os.path.join(FOLDER, filename)
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                text = f.read()
        except OSError:
            return False
        # Blank-line separated, which is what a paragraph is in every plain-text
        # and Markdown file. Empty chunks drop out so a run of blank lines is not
        # a run of silent "paragraphs".
        self.paragraphs = [p.strip() for p in re.split(r"\n\s*\n", text) if p.strip()]
        if not self.paragraphs:
            return False
        self.filename = filename
        self.index = min(self.bookmarks.get(filename, 0), len(self.paragraphs) - 1)
        self.reading = True
        self.paused = False
        self._thread = threading.Thread(target=self._loop, daemon=True)
        self._thread.start()
        return True

    def _loop(self):
        while self.reading and self.index < len(self.paragraphs):
            if self.paused:
                time.sleep(0.2)
                continue
            para = self.paragraphs[self.index]
            self._on_speaking(True)
            self._speak(para)
            self._on_speaking(False)
            # `stop()` and `back_up()` both move the index underneath us; only
            # advance if nothing else did, or a skip would be undone here.
            if self.reading and not self.paused:
                self.index += 1
                self.bookmark()
        if self.reading:
            self.reading = False
            self.bookmarks.pop(self.filename, None)   # finished — start over next time
            _write_json(".bookmarks.json", self.bookmarks)

    def pause(self):
        self.paused = True

    def resume(self):
        if self.reading:
            self.paused = False

    def back_up(self):
        self.index = max(0, self.index - 2)   # -2: the one just read, then the one before

    def skip_ahead(self):
        self.index = min(len(self.paragraphs) - 1, self.index + 1)

    def bookmark(self):
        if self.filename:
            self.bookmarks[self.filename] = self.index
            _write_json(".bookmarks.json", self.bookmarks)

    def stop(self):
        if self.reading:
            self.bookmark()
        self.reading = False
        self.paused = False


# ── Self-check ────────────────────────────────────────────────────────────────

def _demo():
    """The phrase table and the time parser are the two things here with enough
    branching to break silently. Run this file directly to check both."""
    assert match("go quiet") == ("hide_sprite",)
    assert match("can you pause the music please") == ("pause_media",)
    assert match("play some jazz radio") == ("play_radio", "jazz")
    assert match("play radio") == ("play_radio", "")
    assert match("play the deep focus playlist") == ("play_spotify", "deep focus playlist")
    assert match("play some blues on spotify") == ("play_spotify", "blues")
    assert match("remind me at 2 to go to the bank") == ("set_reminder", "at 2", "go to the bank")
    assert match("remind me to call mom at 5") == ("set_reminder", "at 5", "call mom")
    assert match("set a timer for 10 minutes") == ("set_alarm", "10 minutes")
    assert match("read me widget notes") == ("read_file", "widget notes")
    assert match("switch to claude") == ("switch_backend", "claude")
    # The ones that must fall through to the AI.
    assert match("restart") is None
    assert match("use the hermes api key") is None
    assert match("read") is None
    assert match("what do you think about jazz") is None

    assert parse_when("gibberish o'clock") is None
    assert 599 < parse_when("in ten minutes")[0] - time.time() <= 600
    assert 7199 < parse_when("in 2 hours")[0] - time.time() <= 7200
    seven_am = time.localtime(parse_when("at 7 am")[0])
    assert (seven_am.tm_hour, seven_am.tm_min) == (7, 0)
    half_eight = time.localtime(parse_when("7:30 pm")[0])
    assert (half_eight.tm_hour, half_eight.tm_min) == (19, 30)
    assert parse_when("at 7 am every day")[1] is True
    # A bare small hour means the afternoon, not a 5am wake-up.
    assert time.localtime(parse_when("at 5")[0]).tm_hour == 17
    print("commands.py: ok")


if __name__ == "__main__":
    _demo()
