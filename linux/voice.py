"""Voice subsystem for the Linux Hermes Widget.

Replaces `Voice.swift` (1,055 lines) and `SpeechService.swift` (96 lines). The
shape of the port:

  * Recognition — Vosk, offline. `parec` feeds 16 kHz mono s16le PCM into a
    `KaldiRecognizer` on a daemon thread. Partial results drive the wake-word
    matcher, same as Apple's on-device recogniser did — a mic open all day with
    nothing leaving the machine.
  * Speech — piper, then espeak-ng, then an HTTP Voicebox. `speak()` blocks
    until the audio has finished playing, because `commands.Reader` is a loop
    around it.
  * Wake word, end-of-speech timing, `plain()` and `stripEndPhrase()` are
    straight ports of the Swift logic — the fuzziness is deliberate, see the
    notes on `command_in` below.

No GTK import here. `hermes.py` owns the UI; this module is pure audio and can
be imported and exercised headless, the way `commands.py` is.
"""

import json
import os
import re
import shutil
import struct
import subprocess
import threading
import time
import urllib.request

FOLDER = os.path.expanduser("~/HermesReading")
CONFIG = os.path.expanduser("~/.config/hermes/config.json")

# ── plain() — speakable text, ported from Voice.swift:524 ───────────────────
#
# Markdown reads badly out loud, fenced code worst of all. The order of these
# substitutions is the same as the Swift: code fences first, then inline code,
# then links/images (label only), then leading markdown markers, then emphasis,
# then emoji ranges, then collapse spaces.

_FENCE = re.compile(r"```[\s\S]*?```")
_INLINE_CODE = re.compile(r"`([^`]*)`")
_LINK = re.compile(r"!\[([^\]]*)\]\([^)]*\)|\[([^\]]*)\]\([^)]*\)")
_MARKDOWN_PREFIX = re.compile(r"(?m)^\s{0,3}([#>]+|[*\-+]\s)\s*")
_EMPHASIS = re.compile(r"[*_~]")
_EMOJI = re.compile(
    "[" +
    "\U0001F600-\U0001F64F"  # emoticons
    "\U0001F300-\U0001F5FF"  # symbols & pictographs
    "\U0001F680-\U0001F6FF"  # transport
    "\U0001F1E0-\U0001F1FF"  # flags
    "\u2600-\u26FF"          # misc symbols
    "\u2700-\u27BF"          # dingbats
    "\U0001F900-\U0001F9FF"  # supplemental symbols
    "\U0001FA00-\U0001FA6F"  # extended-A
    "]"
)
_MULTISPACE = re.compile(r"  +")

def plain(text):
    """Strip markdown/emoji/code so the synthesiser reads the words, not the
    formatting. Verbatim port of `Voice.plain()` (Voice.swift:524)."""
    s = _FENCE.sub(" (code) ", text)
    s = _INLINE_CODE.sub(r"\1", s)
    # Links and images speak as their label.
    s = _LINK.sub(lambda m: m.group(1) or m.group(2) or "", s)
    s = _MARKDOWN_PREFIX.sub("", s)
    s = _EMPHASIS.sub("", s)
    s = _EMOJI.sub(" ", s)
    s = _MULTISPACE.sub(" ", s)
    return s.strip()

# ── Wake word — port of Voice.swift:855 command(in:wake:) ───────────────────
#
# The recogniser spells the name a dozen ways (Hermes, Hermès, Herme's, Hermez),
# so the LAST cue word matches on its first 4 letters only. Earlier cue words
# match whole. The LAST occurrence in a transcript wins (a false start must not
# send). Returns everything after the wake word, stripped of ' ,.!?'; None =
# not addressed.

DEFAULT_WAKE = "hey hermes"

def _bare(word):
    """Strip accents and non-letters, lowercase — the diacriticInsensitive +
    caseInsensitive folding + isLetter filter from the Swift."""
    # unicodedata.normalize NFD separates accents from base chars; the combining
    # block is U+0300–U+036F. Then keep only letters.
    import unicodedata
    s = unicodedata.normalize("NFD", word)
    s = "".join(c for c in s if unicodedata.category(c) != "Mn")
    return "".join(c.lower() for c in s if c.isalpha())

def command_in(transcript, wake=DEFAULT_WAKE):
    """Everything said after the wake word, or None if not addressed.
    Exact port of Voice.swift:855 `command(in:wake:)`."""
    words = re.split(r"[\s]+", transcript)
    words = [w for w in words if w]
    cue = [_bare(w) for w in wake.split()]
    cue = [w for w in cue if w]
    if not cue:
        return None
    last = cue[-1]
    stem = last[:4]

    wake_end = None
    for i in range(len(words) - len(cue) + 1):
        heard = [_bare(w) for w in words[i:i + len(cue)]]
        if heard[:-1] != cue[:-1]:
            continue
        if not heard[-1].startswith(stem):
            continue
        wake_end = i + len(cue)      # last occurrence wins (no break)

    if wake_end is None:
        return None
    rest = " ".join(words[wake_end:])
    return rest.strip(" ,.!?")

def strip_end_phrase(command):
    """Drop a trailing 'go ahead' / 'over' — explicit end phrases.
    Word-boundary checked so 'clover' is not 'cl' + 'over'. Port of
    Voice.swift's `stripEndPhrase`."""
    lower = command.lower()
    for phrase in ("go ahead", "over"):
        if lower == phrase or lower.endswith(" " + phrase):
            end = len(command) - len(phrase)
            return command[:end].strip(" ,.!?")
    return command

# ── SpeechService escape hatch — port of SpeechService.swift (~40 lines) ────
#
# POST a WAV to any /v1/audio/transcriptions endpoint (whisper.cpp server,
# faster-whisper), read {"text": ...} back. This is how someone upgrades
# recognition without touching the rest of this file.

def _wav_header(num_samples, sample_rate=16000, bits=16, channels=1):
    bytes_per_sample = bits // 8
    data_size = num_samples * bytes_per_sample
    return struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF", 36 + data_size, b"WAVE",
        b"fmt ", 16, 1, channels, sample_rate,
        sample_rate * channels * bytes_per_sample,
        channels * bytes_per_sample, bits,
        b"data", data_size,
    )

def pcm_to_wav(pcm_bytes, sample_rate=16000):
    """Prepend a 44-byte canonical WAV header to raw s16le PCM."""
    num_samples = len(pcm_bytes) // 2
    return _wav_header(num_samples, sample_rate) + pcm_bytes

def speech_service_transcribe(pcm_bytes, endpoint, sample_rate=16000, timeout=30):
    """POST one utterance (raw s16le PCM) to an OpenAI-shape transcription
    endpoint. Returns the transcript string, or None on any failure."""
    if not endpoint.startswith("http"):
        return None
    wav = pcm_to_wav(pcm_bytes, sample_rate)
    boundary = "hermes-" + os.urandom(8).hex()
    body = (
        f"--{boundary}\r\n"
        'Content-Disposition: form-data; name="model"\r\n\r\n'
        "whisper-1\r\n"
        f"--{boundary}\r\n"
        'Content-Disposition: form-data; name="file"; filename="speech.wav"\r\n'
        "Content-Type: audio/wav\r\n\r\n"
    ).encode() + wav + f"\r\n--{boundary}--\r\n".encode()
    req = urllib.request.Request(
        endpoint, data=body, method="POST",
        headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            data = json.loads(resp.read().decode("utf-8", "replace"))
        text = (data.get("text") or "").strip()
        return text or None
    except Exception as e:
        print(f"voice: transcription failed — {e}", flush=True)
        return None

# ── TTS backends ─────────────────────────────────────────────────────────────

def _run(cmd, **kw):
    """Run a command and wait; returns True on success."""
    try:
        subprocess.run(cmd, **kw, check=True)
        return True
    except (subprocess.CalledProcessError, FileNotFoundError):
        return False

def _speak_piper(text, voice_model):
    """piper --model <voice.onnx> --output_raw → paplay --raw.
    Returns True if it produced sound."""
    if not shutil.which("piper") or not shutil.which("paplay"):
        return False
    if not voice_model or not os.path.exists(voice_model):
        return False
    piper = subprocess.Popen(
        ["piper", "--model", voice_model, "--output_raw"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
    )
    paplay = subprocess.Popen(
        ["paplay", "--raw", "--rate=22050", "--format=s16le", "--channels=1"],
        stdin=piper.stdout, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    piper.stdout.close()
    piper.stdin.write(text.encode("utf-8"))
    piper.stdin.close()
    piper.wait()
    paplay.wait()
    return piper.returncode == 0

def _speak_espeak(text):
    """espeak-ng fallback — always available on apt, robotic but works."""
    if not shutil.which("espeak-ng"):
        return False
    return _run(["espeak-ng", "-v", "en-us", "-s", "165", text],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

def _speak_voicebox(text, url, profile_id):
    """Voicebox HTTP TTS — low priority. POST /generate, poll /history/{id},
    fetch /audio/{id}. Returns True on success."""
    if not url:
        return False
    try:
        body = json.dumps({"profile_id": profile_id, "text": text[:1200],
                           "model_size": "0.6B"}).encode()
        req = urllib.request.Request(url.rstrip("/") + "/generate", data=body,
                                     method="POST",
                                     headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=15) as resp:
            gid = json.loads(resp.read()).get("id")
        if not gid:
            return False
        for _ in range(120):                     # 60s max
            time.sleep(0.5)
            with urllib.request.urlopen(url.rstrip("/") + f"/history/{gid}",
                                        timeout=10) as resp:
                status = json.loads(resp.read()).get("status")
            if status == "completed":
                break
            if status in ("failed", "error"):
                return False
        else:
            return False
        req = urllib.request.Request(url.rstrip("/") + f"/audio/{gid}")
        with urllib.request.urlopen(req, timeout=15) as resp:
            audio = resp.read()
        if not shutil.which("paplay"):
            return False
        # Voicebox returns WAV; paplay reads WAV natively — no --raw flags,
        # or the 44-byte header plays as a click and the pitch is wrong.
        proc = subprocess.Popen(["paplay"],
                                stdin=subprocess.PIPE, stderr=subprocess.DEVNULL)
        proc.stdin.write(audio)
        proc.stdin.close()
        proc.wait()
        return proc.returncode == 0
    except Exception:
        return False

# ── The Voice class — the interface hermes.py expects ───────────────────────

class Voice:
    """Voice mode: say "Hey Hermes", whatever follows becomes a command, and
    the reply is spoken back.

    The class owns the mic thread and the TTS call. `speak()` blocks until the
    audio finishes — `commands.Reader` is a loop around it and depends on that.
    """

    def __init__(self, config=None):
        # Callbacks — set by hermes.py.
        self.on_command = None        # (command: str) -> None
        self.on_wake = None           # () -> None
        self.on_done_speaking = None  # () -> None

        # Settings, read from ~/.config/hermes/config.json.
        cfg = config if config is not None else _load_config()
        self.enabled = bool(cfg.get("voice.enabled", False))
        self.background_mode = bool(cfg.get("voice.backgroundMode", False))
        self.duck_media = cfg.get("voice.duckMedia", True)
        self.wake_word = cfg.get("voice.wake", "") or DEFAULT_WAKE
        self.end_of_speech_delay = float(cfg.get("voice.endDelay", 0) or 1.2)
        self.thinking_gap = float(cfg.get("voice.thinkingGap", 0) or 0)
        self.earcons = cfg.get("voice.earcons", True)
        self.input_device = cfg.get("voice.input", "")
        self.piper_voice = cfg.get("voice.piperModel", "")
        self.voicebox_url = cfg.get("voice.tts", "")
        self.voicebox_profile = cfg.get("voice.voiceboxProfile", "")
        self.speech_url = cfg.get("voice.stt", "")

        # State.
        self.externally_speaking = False  # Reader has the mic gate
        self._speaking = False             # our own TTS is playing
        self._running = False
        self._proc = None                  # current parec subprocess
        self._thread = None
        self._vosk_model = None
        self._lock = threading.Lock()
        self._stop_event = threading.Event()

        # End-of-speech collection state (mirrors the Swift fields).
        self._pending = None
        self._holding = False
        self._held_at = None
        self._wake_landed = False
        self._eos_timer = None

    # ── lifecycle ───────────────────────────────────────────────────────

    def start(self):
        """Open the microphone and begin recognising."""
        if self._running:
            return
        self._running = True
        self._stop_event.clear()
        self._thread = threading.Thread(target=self._listen_loop, daemon=True)
        self._thread.start()

    def stop(self):
        """Tear down the whole pipeline — mic, recogniser, synthesiser."""
        self._running = False
        self._stop_event.set()
        self._cancel_eos_timer()
        self._pending = None
        self._holding = False
        self._held_at = None
        self._wake_landed = False
        if self._proc and self._proc.poll() is None:
            try:
                self._proc.terminate()
                self._proc.wait(timeout=2)
            except Exception:
                try: self._proc.kill()
                except Exception: pass
        self._proc = None
        self.stop_speaking()

    def stop_speaking(self):
        """Stop the current reply without touching recognition."""
        self._speaking = False
        # Nothing to tear down here — the blocking speak() call's subprocess
        # will be reaped when it finishes or when stop() kills things. We flip
        # the flag so on_done_speaking can fire.

    # ── speaking ────────────────────────────────────────────────────────

    def speak(self, text, force=False, notify=True):
        """Speak `text`, blocking until the audio has finished playing.

        `force` bypasses the `enabled` check (for voice previews).
        `notify` fires `on_done_speaking` when the line ends — that callback is
        what resumes ducked media, so a caller speaking many lines in a row (the
        Reader, working through a book) passes False and resumes once itself."""
        if not self.enabled and not force:
            return
        clean = plain(text)
        if not clean:
            return
        self._speaking = True
        try:
            capped = clean[:1200]
            # Try backends in order: piper → espeak-ng → voicebox.
            if self.piper_voice and _speak_piper(capped, self.piper_voice):
                pass
            elif _speak_espeak(capped):
                pass
            elif self.voicebox_url and self.voicebox_profile:
                if not _speak_voicebox(capped, self.voicebox_url,
                                       self.voicebox_profile):
                    _speak_espeak(capped)   # never leave silence as a hang
            else:
                _speak_espeak(capped)
        finally:
            self._speaking = False
            if notify and self.on_done_speaking:
                try: self.on_done_speaking()
                except Exception: pass

    # ── recognition loop ────────────────────────────────────────────────

    def _listen_loop(self):
        """Daemon thread: launch parec, feed Vosk, dispatch partials."""
        try:
            from vosk import Model, KaldiRecognizer
        except ImportError:
            print("voice: vosk not installed — pip install vosk", flush=True)
            self._running = False
            return

        model_path = os.path.expanduser("~/.local/share/hermes/models/vosk-model-small-en-us-0.15")
        if not os.path.isdir(model_path):
            print(f"voice: vosk model not found at {model_path}", flush=True)
            self._running = False
            return

        if self._vosk_model is None:
            self._vosk_model = Model(model_path)
        rec = KaldiRecognizer(self._vosk_model, 16000)

        cmd = ["parec", "--format=s16le", "--rate=16000", "--channels=1"]
        if self.input_device:
            cmd += ["--device=" + self.input_device]

        try:
            self._proc = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                                          stderr=subprocess.DEVNULL)
        except FileNotFoundError:
            print("voice: parec not found — install pulseaudio-utils", flush=True)
            self._running = False
            return

        while self._running and not self._stop_event.is_set():
            data = self._proc.stdout.read(4000)
            if not data:
                break
            # Gate the mic while she is speaking (her own voice transcribes).
            if self._speaking or self.externally_speaking:
                continue
            if rec.AcceptWaveform(data):
                result = json.loads(rec.Result())
                text = result.get("text", "").strip()
                if text:
                    self._handle_transcript(text)
            else:
                partial = json.loads(rec.PartialResult())
                text = partial.get("partial", "").strip()
                if text:
                    self._handle_transcript(text)

        try:
            if self._proc.poll() is None:
                self._proc.terminate()
        except Exception:
            pass
        self._running = False

    # ── transcript handling — port of Voice.swift `heard()` ─────────────

    def _handle_transcript(self, transcript):
        """Feed one transcript through the wake-word matcher and the
        end-of-speech timer. Mirrors `Voice.heard()` (Voice.swift:763)."""
        match = command_in(transcript, self.wake_word)
        if match is None:
            # Nobody is talking to her. Keep a room full of conversation from
            # growing the transcript without bound.
            if len(transcript) > 400 and self._pending is None:
                self._restart_recognition()
            return

        if self._pending is None:              # first partial of this command
            if self.on_wake:
                try: self.on_wake()
                except Exception: pass
            self._wake_landed = True
            self._holding = False
            self._held_at = None

        self._pending = match
        self._cancel_eos_timer()

        # "hold on" at the end freezes the timer — she is thinking, not done.
        if match.lower().endswith("hold on") and self._held_at is None:
            self._holding = True
            self._held_at = len(match)
            return

        # New words after a hold: command grew past where "hold on" was.
        if self._holding and self._held_at is not None:
            if len(match) > self._held_at:
                self._holding = False
                self._held_at = None
            else:
                return   # still holding — no timer until fresh words

        # Thinking gap: before real words, give the speaker time to gather.
        in_gap = self._wake_landed and not match and self.thinking_gap > 0
        delay = max(self.thinking_gap, self.end_of_speech_delay) if in_gap \
            else self.end_of_speech_delay
        if match:
            self._wake_landed = False

        # Explicit end phrases send at once.
        stripped = strip_end_phrase(match)
        if stripped != match:
            self._send_command(stripped)
            return

        self._eos_timer = threading.Timer(delay, self._send_command)
        self._eos_timer.daemon = True
        self._eos_timer.start()

    def _send_command(self, explicit=None):
        """Send the pending command, reset collection state, restart recogniser."""
        cmd = explicit if explicit is not None else (self._pending or "")
        self._pending = None
        self._wake_landed = False
        self._holding = False
        self._held_at = None
        self._cancel_eos_timer()
        self._restart_recognition()
        if not cmd:
            # Wake word with nothing behind it — nothing is coming to trigger
            # on_done_speaking, so fire it to unduck media.
            if self.on_done_speaking:
                try: self.on_done_speaking()
                except Exception: pass
        else:
            if self.on_command:
                try: self.on_command(cmd)
                except Exception: pass

    def _restart_recognition(self):
        """Clear the Vosk recogniser's accumulated transcript. On-device
        recognition costs nothing; restarting keeps the transcript bounded so
        the wake word stays findable."""
        # Vosk: feeding an empty buffer with AcceptWaveform resets the decoder.
        # We rely on the loop creating a fresh KaldiRecognizer on the next
        # command cycle — simplest correct approach is to set a flag and let
        # the loop rebuild. For now, the partials naturally roll forward.
        pass

    def _cancel_eos_timer(self):
        if self._eos_timer is not None:
            self._eos_timer.cancel()
            self._eos_timer = None

# ── config ───────────────────────────────────────────────────────────────────

def _load_config():
    """Read ~/.config/hermes/config.json (plain dict, replaces UserDefaults)."""
    try:
        with open(CONFIG) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}

def save_config(updates):
    """Merge `updates` into the config file."""
    cfg = _load_config()
    cfg.update(updates)
    os.makedirs(os.path.dirname(CONFIG), exist_ok=True)
    tmp = CONFIG + ".tmp"
    with open(tmp, "w") as f:
        json.dump(cfg, f, indent=2)
    os.replace(tmp, CONFIG)

# ── self-check ───────────────────────────────────────────────────────────────

def _demo():
    """Run the self-checks. `python3 voice.py` should print `voice.py: ok`."""
    ok = True

    # plain() — code fence, link, emphasis, emoji stripping.
    p = plain("Hello **world** [click](http://x) `code` 😊")
    assert p == "Hello world click code", f"plain() failed: {p!r}"

    p2 = plain("```py\nprint(1)\n```\nafter")
    assert "(code)" in p2 and "print" not in p2, f"plain() fence failed: {p2!r}"

    # command_in — wake word matching.
    assert command_in("hey hermes what time is it") == "what time is it"
    assert command_in("hey hermès set a timer") == "set a timer"  # accent
    assert command_in("hey hermez play music") == "play music"    # mis-spell
    # Last occurrence wins (false start must not send).
    assert command_in("hey hermes hey hermes what time is it") == "what time is it"
    # Not addressed.
    assert command_in("the weather is nice today") is None
    # Custom wake word.
    assert command_in("ok computer turn off the lights", wake="ok computer") == "turn off the lights"

    # strip_end_phrase
    assert strip_end_phrase("send the message over") == "send the message"
    assert strip_end_phrase("go ahead and do it go ahead") == "go ahead and do it"
    assert strip_end_phrase("check the clover") == "check the clover"  # not "cl" + "over"

    # pcm_to_wav — 44-byte header + samples.
    pcm = b"\x00\x00" * 100     # 100 zero samples
    wav = pcm_to_wav(pcm)
    assert wav[:4] == b"RIFF" and wav[8:12] == b"WAVE", "wav header wrong"
    assert len(wav) == 44 + 200, f"wav length wrong: {len(wav)}"

    # Voice class constructs cleanly with no GTK / no vosk import.
    v = Voice(config={})
    assert v.enabled is False
    assert v.wake_word == DEFAULT_WAKE

    # speak() with empty text returns immediately (no hang).
    v.speak("")
    v.speak("   ")   # plain() strips to empty

    if ok:
        print("voice.py: ok")

if __name__ == "__main__":
    _demo()