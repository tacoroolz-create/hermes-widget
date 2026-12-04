#!/usr/bin/env python3
"""Vera Agent local server — static files + authenticated API proxy.

Serves the PS1 chat UI and proxies /v1/* to the Hermes API server so the
browser never needs CORS headers or a pasted API key.

  python3 serve.py
  open http://127.0.0.1:8766/
"""

from __future__ import annotations

import json
import os
import queue
import re
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

# Imported at module scope, unlike claude_backend: this one holds the live BYOK
# settings, which /api/direct reads and writes before any request arrives.
import direct_backend
import keyring_file
import memory_extractor

ROOT = Path(__file__).resolve().parent
HOST = os.environ.get("HERMES_SKIN_HOST", "127.0.0.1")
PORT = int(os.environ.get("HERMES_SKIN_PORT", "8766"))
UPSTREAM = os.environ.get("HERMES_API_URL", "http://127.0.0.1:8642").rstrip("/")
UPSTREAM_PINNED = bool(os.environ.get("HERMES_API_URL", "").strip())
HERMES_HOME = Path(os.environ.get("HERMES_HOME", Path.home() / ".hermes"))
# HERMES_HOME follows the active profile; profiles are always found under the
# home we started from.
HERMES_ROOT = HERMES_HOME
_profile_lock = threading.Lock()

# Characters the user added. The bundled ones live next to this file and are
# replaced by every build and every update; these are outside the bundle so they
# survive both. Served under /user-characters/ — see `translate_path`.
USER_DATA = Path(
    os.environ.get(
        "HERMES_USER_DATA", Path.home() / "Library" / "Application Support" / "Hermes"
    )
)
USER_CHARACTERS = USER_DATA / "characters"
# What the user changed about a character in the widget's Characters window:
# her name, the backend and model she answers with, and her prompt. Kept out of
# both manifests because neither is writable — the bundled one is inside the app
# bundle, an imported one is the pack as it arrived — so it is laid over the
# roster here instead. Written by the widget, same as commands.json below.
USER_CHARACTER_SETTINGS = USER_DATA / "character-settings.json"
# Commands the user wired up in the Features window: name, spoken phrase, URL.
# Written by the widget, read here so the chat window's slash commands and the
# spoken ones are one list rather than two that drift.
USER_COMMANDS = USER_DATA / "commands.json"

# ── Backend selection ─────────────────────────────────────────────────────────
#
# "hermes" is the default and its code path below is exactly what it was before
# Claude Code existed as an option. Switching is runtime, not launch-time, so
# flipping backends does not cost a restart or a lost conversation.
BACKENDS = ("hermes", "claude", "direct")
BACKEND = os.environ.get("HERMES_BACKEND", "hermes").strip().lower()
if BACKEND not in BACKENDS:
    BACKEND = "hermes"

# "direct" is bring-your-own-key: no Hermes, no Claude Code, just a provider and
# a key the user supplied. Seeded from the environment at launch and changed at
# runtime through /api/direct — see direct_backend.py.
direct_backend.CONFIG.update(
    kind=os.environ.get("HERMES_DIRECT_KIND", "openai").strip().lower(),
    base=os.environ.get("HERMES_DIRECT_URL", "").strip() or None,
    key=os.environ.get("HERMES_DIRECT_KEY", "").strip() or None,
    model=os.environ.get("HERMES_DIRECT_MODEL", "").strip() or None,
)

# ── Web-panel persistence (.data/) ───────────────────────────────────────────
# The widget keeps its keys in the macOS Keychain; a browser has none, so the
# web panel's keys restart-survive in .data/keys.json via keyring_file, and the
# non-secret half — which provider is active, per-provider model/base — in
# .data/direct-state.json. Static serving must never hand this directory out;
# the dotfile guard in SkinHandler is what stands between it and a GET.
DATA_DIR = Path(os.environ.get("VERA_DATA_DIR", str(ROOT / ".data")))
KEY_STORE = keyring_file.KeyStore(str(DATA_DIR / "keys.json"))
DIRECT_STATE_FILE = DATA_DIR / "direct-state.json"


def _load_direct_state() -> dict:
    try:
        with open(DIRECT_STATE_FILE) as fh:
            state = json.load(fh)
        return state if isinstance(state, dict) else {}
    except Exception:  # noqa: BLE001
        # Missing or corrupt state is an onboarding, not a crash.
        return {}


def _save_direct_state() -> None:
    """Atomically, and without secrets: keys live in keys.json only.

    No secrets, but the file sits right next to the keys, so it takes the
    key file's 0600 discipline rather than inviting the next state that DOES
    matter to land here at 0644.
    """
    rows = direct_backend.CONFIG.providers_state()
    payload = {
        "active": direct_backend.CONFIG.active_provider,
        "providers": {
            r["id"]: {"base": r["base"], "model": r["model"]} for r in rows
        },
    }
    DATA_DIR.mkdir(mode=0o700, parents=True, exist_ok=True)
    tmp = str(DIRECT_STATE_FILE) + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        json.dump(payload, fh)
    os.replace(tmp, DIRECT_STATE_FILE)
    # os.replace keeps the source's modes — already 0o600 — so this is belt
    # and braces for the day someone edits the tempfile call. Same as keys.
    os.chmod(DIRECT_STATE_FILE, 0o600)


def _seed_direct_config() -> None:
    """Restart survival for the web panel: keys and saved state back into slots.

    Every update() moves the active pointer, so the saved active provider is
    re-pointed last, once all the slots are already filled.

    Shape-corrupt input is skipped here, not raised over: keys.json is
    pass-through storage and keeps whatever pid a hand edit left in it, and a
    state file that parses can still be the wrong shape. A bad row is noise
    to boot past, never a reason the server does not come up.
    """
    state = _load_direct_state()
    saved = state.get("providers")
    saved = saved if isinstance(saved, dict) else {}
    keys = KEY_STORE.as_dict()
    for pid in dict.fromkeys(list(saved) + list(keys)):
        if not isinstance(pid, str) or not pid.strip():
            continue  # a blank id is not a provider, it is a corrupt row
        fields = saved.get(pid)
        # The row for a provider is its {base, model} dict — anything else
        # (a string, a list) is a corrupt row and seeds nothing.
        fields = fields if isinstance(fields, dict) else {}
        direct_backend.CONFIG.update(
            provider=pid,
            key=keys.get(pid) or None,
            base=str(fields["base"]) if fields.get("base") else None,
            model=str(fields["model"]) if fields.get("model") else None,
        )
    active = state.get("active")
    if isinstance(active, str) and active.strip():
        direct_backend.CONFIG.update(provider=active)


_seed_direct_config()


# Model lists per provider, 60s: a settings pane re-asks the same question a
# lot, and the provider charges the same answer in latency each time. Successes
# only are cached; a failure is re-attempted next request rather than remembered.
# (Distinct from _models_cache below, which is the Hermes upstream's list.)
_direct_models_lock = threading.Lock()
_direct_models_cache: "dict[str, tuple[float, list]]" = {}

# Bounds on "is this thing alive" answers. The probe is a settings-panel
# question, so it can't wait on a provider the way a chat reply can; speech
# synthesis generates before it speaks, so its number is the generous one.
# Module-level so the tests can shrink them — the suite shouldn't pay for
# real patience.
PROBE_TIMEOUT = 8.0
SPEECH_TIMEOUT = 30.0


def _provider_models(pid: str):
    """(models, None) for /api/direct/models?provider=, or (None, (status, msg)).

    Unlike the active-provider list, where a failure must fail quiet so the
    dropdown keeps what the user typed, a failure here IS the answer — the
    caller asked for one provider's models and gets that provider's own error.
    """
    now = time.time()
    with _direct_models_lock:
        hit = _direct_models_cache.get(pid)
        if hit and now - hit[0] < 60:
            return hit[1], None
    entry = direct_backend.provider(pid)
    snap = direct_backend.CONFIG.slot_snapshot(pid)
    try:
        models = direct_backend.fetch_models(snap, (entry or {}).get("modelsPath") or None)
    except direct_backend.ProviderError as e:
        return None, (e.status, str(e))
    with _direct_models_lock:
        _direct_models_cache[pid] = (now, models)
    return models, None


def _speech_engines() -> dict:
    """{engine: base URL} from .data/endpoints.json, {} when there is none.

    Two shapes get in: {"engines": {...}} (what the widget's Endpoints window
    writes) and a bare {engine: url} (the file predates the wrapper and hand
    edits happen). Non-string values are skipped rather than raised over — a
    typo in this file must not take down voice listing or speech.

    The file is re-read on every voice/speech call — hand edits to
    endpoints.json go live without a restart.
    """
    try:
        with open(DATA_DIR / "endpoints.json") as fh:
            spec = json.load(fh)
    except Exception:  # noqa: BLE001
        return {}
    if not isinstance(spec, dict):
        return {}
    engines = spec.get("engines") if isinstance(spec.get("engines"), dict) else spec
    out = {}
    if isinstance(engines, dict):
        for engine, base in engines.items():
            if isinstance(base, str) and base.strip():
                out[str(engine)] = base.strip().rstrip("/")
    return out


def _voice_rows(body):
    """[(id, label)] from either voices shape, or None to probe the next URL.

    /v1/audio/voices answers {"voices": [...]} (strings or objects) where a
    speech server has one; /v1/models answers {"data": [{"id": ...}]}, which is
    the OpenAI-shaped fallback. Any other shape means "wrong endpoint", and an
    authoritative empty list is a real answer, not a wrong shape.
    """
    if isinstance(body, dict) and isinstance(body.get("voices"), list):
        rows = body["voices"]
    elif isinstance(body, dict) and isinstance(body.get("data"), list):
        rows = body["data"]
    elif isinstance(body, list):
        rows = body
    else:
        return None
    out = []
    for row in rows:
        if isinstance(row, str):
            out.append((row, row))
        elif isinstance(row, dict):
            vid = row.get("voice_id") or row.get("id") or row.get("name")
            if vid:
                out.append((str(vid), str(row.get("label") or row.get("name") or vid)))
    return out


def _probe_speech_voices(base: str) -> list:
    """[(id, label)] from an OpenAI-shaped speech server; [] when it is down.

    A dead server contributes no voices to the list, never an exception —
    this endpoint must not 500 because a laptop-side kokoro is asleep.
    """
    for suffix in ("/v1/audio/voices", "/v1/models"):
        try:
            with urllib.request.urlopen(base + suffix, timeout=1.5) as resp:
                # A voice list is a page of data, so 64 KiB is generous — and
                # a cap is the difference between a chatty "speech server" and
                # this thread spooling whatever it is handed. Truncated JSON
                # fails to parse and the next URL is tried, same as any other
                # wrong answer.
                rows = _voice_rows(json.loads(resp.read(65536)))
        except Exception:  # noqa: BLE001
            continue
        if rows is not None:
            return rows
    return []


def _voices_payload() -> dict:
    """GET /api/voices. The "system": "client" sentinel answers even with no
    endpoints.json — the page always has its built-in voices to offer."""
    voices = []
    for engine, base in _speech_engines().items():
        for vid, label in _probe_speech_voices(base):
            voices.append({"id": vid, "label": label, "engine": engine})
    return {"voices": voices, "system": "client"}


# Where the Claude Code process is allowed to work. Pinned rather than inherited:
# the widget is launched from Finder, so an inherited cwd would be arbitrary,
# and this backend runs with permissions that make "arbitrary" the wrong answer.
#
# Home, not this directory. For the widget "this directory" is inside the .app
# bundle — the agent worked on a throwaway copy of the app's own web assets that
# the next ./build.sh deletes, and could not see a single thing the user
# actually wanted an agent for. Changeable at runtime, see set_cwd().
CLAUDE_CWD = os.path.abspath(os.path.expanduser(os.environ.get("HERMES_CLAUDE_CWD", "~")))
CLAUDE_PERMISSION_MODE = os.environ.get("HERMES_CLAUDE_PERMISSION_MODE", "bypassPermissions")
CLAUDE_MODEL_LABEL = "claude-code"

# Origins the page itself is served from. Anything else asking for a side
# effect is another site's tab talking to a server that happens to be listening.
_SELF_ORIGINS = frozenset({
    f"http://{HOST}:{PORT}",
    f"http://127.0.0.1:{PORT}",
    f"http://localhost:{PORT}",
})

# Names this server answers to. Anything else in the Host header means the
# request was addressed somewhere that merely resolves here.
_SELF_HOSTNAMES = frozenset({HOST.lower(), "127.0.0.1", "localhost", "::1", ""})

_backend_lock = threading.Lock()
_claude_proc = None  # lazily created; a hermes-only session never spawns one


def _default_hermes_model() -> str:
    models = get_available_models()
    return models[0] if models else "hermes-agent"


def get_backend() -> str:
    with _backend_lock:
        return BACKEND


def set_backend(name: str) -> bool:
    """Switch backends. Returns False for an unknown name."""
    global BACKEND
    name = (name or "").strip().lower()
    if name not in BACKENDS:
        return False
    with _backend_lock:
        BACKEND = name
    return True


def set_cwd(path: str) -> tuple[bool, str]:
    """Point the CLI at another folder. Returns (ok, detail-or-path).

    The conversation goes with the folder: a session id resumes into the
    directory it was created in, so keeping it across a move would silently
    reopen the old one somewhere it no longer means anything.
    """
    global CLAUDE_CWD
    want = os.path.abspath(os.path.expanduser((path or "").strip()))
    if not want:
        return False, "No folder given."
    if not os.path.isdir(want):
        return False, f"Not a folder: {want}"
    with _backend_lock:
        if want == CLAUDE_CWD:
            return True, want
        CLAUDE_CWD = want
        proc = _claude_proc
    if proc is not None:
        proc.stop()
        proc.cwd = want
        proc.session_id = None
    return True, want


def claude_process():
    """The one long-lived CLI process, created on first use."""
    global _claude_proc
    with _backend_lock:
        if _claude_proc is None:
            from claude_backend import ClaudeProcess
            _claude_proc = ClaudeProcess(
                cwd=CLAUDE_CWD, permission_mode=CLAUDE_PERMISSION_MODE
            )
        return _claude_proc


def stop_claude() -> None:
    """Stop the CLI but keep the object holding the session id.

    Dropping the object loses `session_id`, so the next spawn has nothing to
    --resume and the conversation is silently gone. Keeping it makes a backend
    round trip a pause rather than an erasure.
    """
    with _backend_lock:
        proc = _claude_proc
    if proc is not None:
        proc.stop()


# ── Starting the hermes gateway ──────────────────────────────────────────────
#
# The claude backend spawns its CLI on first message (claude_process()); the
# hermes backend had no equivalent, so a message sent while the gateway was down
# just came back as a 502 the user could do nothing about from inside the
# widget. Same shape as the other backend now: first message starts it.
_gateway_proc = None
_gateway_profile = None  # which profile _gateway_proc was spawned for


def _upstream_listening() -> bool:
    parts = urllib.parse.urlsplit(UPSTREAM)
    try:
        with socket.create_connection((parts.hostname or "127.0.0.1",
                                       parts.port or 80), timeout=0.5):
            return True
    except OSError:
        return False


def _find_hermes() -> str:
    """Launched from Finder the app inherits a minimal PATH, so look first."""
    env_bin = os.environ.get("HERMES_BIN", "").strip()
    candidates = [env_bin] if env_bin else []
    candidates += [
        os.path.expanduser("~/.local/bin/hermes"),
        "/opt/homebrew/bin/hermes",
        "/usr/local/bin/hermes",
    ]
    for path in candidates:
        if path and os.access(path, os.X_OK):
            return path
    from shutil import which
    return which("hermes") or ""


def ensure_upstream(timeout: float = 30.0) -> bool:
    """Start this profile's gateway if nothing is answering on its port.

    Only for the port we derived from the profile's own config: a pinned
    HERMES_API_URL points somewhere we did not choose and do not own.
    """
    global _gateway_proc, _gateway_profile
    if _upstream_listening():
        return True
    if UPSTREAM_PINNED:
        return False
    with _profile_lock:
        if (_gateway_proc is not None and _gateway_proc.poll() is None
                and _gateway_profile == ACTIVE_PROFILE):
            pass  # already starting — fall through and wait on the port
        else:
            # Find the binary before killing anything: terminating the old
            # gateway and then failing to spawn a replacement would leave the
            # profile we came from broken too.
            hermes = _find_hermes()
            if not hermes:
                return False
            # A live gateway for a *different* profile will never bind this
            # port; replace it (we only ever stop gateways we started).
            if _gateway_proc is not None and _gateway_proc.poll() is None:
                _gateway_proc.terminate()
            args = [hermes]
            if ACTIVE_PROFILE and ACTIVE_PROFILE != "default":
                args += ["--profile", ACTIVE_PROFILE]
            args += ["gateway", "run"]
            try:
                _gateway_proc = subprocess.Popen(
                    args, cwd=str(Path.home()),
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                )
            except OSError:
                return False
            _gateway_profile = ACTIVE_PROFILE
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if _upstream_listening():
            return True
        if _gateway_proc is not None and _gateway_proc.poll() is not None:
            return False  # it died; no point waiting out the clock
        time.sleep(0.4)
    return False


def stop_gateway() -> None:
    """Only ever stops a gateway *we* started — never a pre-existing one."""
    proc = _gateway_proc
    if proc is not None and proc.poll() is None:
        proc.terminate()


def load_api_key() -> str:
    env_key = os.environ.get("API_SERVER_KEY", "").strip()
    if env_key:
        return env_key
    env_path = HERMES_HOME / ".env"
    if env_path.is_file():
        for line in env_path.read_text(encoding="utf-8", errors="replace").splitlines():
            s = line.strip()
            if not s or s.startswith("#") or "=" not in s:
                continue
            k, v = s.split("=", 1)
            if k.strip() == "API_SERVER_KEY":
                return v.strip().strip('"').strip("'")
    return ""


def load_context_length() -> int:
    raw = os.environ.get("HERMES_CONTEXT_LENGTH", "").strip()
    if raw.isdigit():
        return int(raw)
    cfg = HERMES_HOME / "config.yaml"
    if cfg.is_file():
        try:
            text = cfg.read_text(encoding="utf-8", errors="replace")
            # very light parse — look for context_length under model
            for line in text.splitlines():
                if "context_length" in line and ":" in line:
                    val = line.split(":", 1)[1].strip().split("#")[0].strip()
                    if val.isdigit():
                        return int(val)
        except OSError:
            pass
    return 131072


# ── Per-model context window ──────────────────────────────────────────────────
#
# The LVL meter needs the *model's* window, not one number for every model. The
# provider knows it, so ask: Ollama's /api/show reports the trained context
# length, and num_ctx when the Modelfile pins one smaller. Anything the provider
# won't answer for falls back to CONTEXT_LENGTH and the browser remembers a
# hand-entered number per model instead.
CLAUDE_CONTEXT_LENGTH = int(os.environ.get("HERMES_CLAUDE_CONTEXT_LENGTH", "200000"))
_ctx_cache: "dict[str, int]" = {}
_ctx_lock = threading.Lock()


def _config_text() -> str:
    cfg = HERMES_HOME / "config.yaml"
    if not cfg.is_file():
        return ""
    try:
        return cfg.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def _provider_base_url() -> str:
    """The LLM provider behind Hermes — model.base_url in config.yaml."""
    m = re.search(r"^\s*base_url:\s*(\S+)", _config_text(), re.MULTILINE)
    url = m.group(1).strip().strip("'\"") if m else "http://127.0.0.1:11434/v1"
    return url.rstrip("/").removesuffix("/v1")


def _config_default_model() -> str:
    m = re.search(r"^model:\s*$.*?^\s*default:\s*(\S+)", _config_text(), re.MULTILINE | re.DOTALL)
    return m.group(1).strip().strip("'\"") if m else ""


def parse_ollama_context(show: dict) -> int:
    """Pull a context window out of an Ollama /api/show body. 0 if absent.

    num_ctx wins when set: it is what the model actually runs with, and it is
    the smaller of the two whenever they disagree.
    """
    params = show.get("parameters") or ""
    m = re.search(r"^num_ctx\s+(\d+)", params, re.MULTILINE)
    if m:
        return int(m.group(1))
    for key, val in (show.get("model_info") or {}).items():
        if key.endswith(".context_length") and isinstance(val, int):
            return val
    return 0


def _ollama_context(model: str) -> int:
    if not model:
        return 0
    try:
        req = urllib.request.Request(
            f"{_provider_base_url()}/api/show",
            data=json.dumps({"model": model}).encode(),
            headers={"Content-Type": "application/json"},
        )
        with urllib.request.urlopen(req, timeout=6) as resp:
            return parse_ollama_context(json.loads(resp.read().decode("utf-8", "replace")))
    except Exception:
        return 0


def resolve_context_length(model: str) -> tuple[int, str]:
    """(tokens, source) for `model`. Cached — /api/show is not free."""
    model = (model or "").strip()
    if model == CLAUDE_MODEL_LABEL or (not model and get_backend() == "claude"):
        return CLAUDE_CONTEXT_LENGTH, "claude"
    with _ctx_lock:
        if model in _ctx_cache:
            return _ctx_cache[model], "cache"
    # "hermes-agent" is the API's own id, not something the provider has heard
    # of — fall back to the model config.yaml says that agent actually runs.
    for name in (model, _config_default_model()):
        n = _ollama_context(name)
        if n:
            with _ctx_lock:
                _ctx_cache[model] = n
            return n, "provider"
    return CONTEXT_LENGTH, "default"


def detect_active_profile() -> str:
    """Detect the active Hermes profile by scanning running processes.

    Looks for a process like:
      hermes --profile NAME
      hermes -p NAME
    Returns 'default' if no explicit profile is found.
    """
    # 1) Check environment first (set by the shell that launched this server)
    env_profile = os.environ.get("HERMES_PROFILE", "").strip()
    if env_profile:
        return env_profile

    # 2) Scan running processes for a hermes invocation with --profile/-p
    try:
        result = subprocess.run(
            ["ps", "aux"],
            capture_output=True,
            text=True,
            timeout=3,
        )
        for line in result.stdout.splitlines():
            # Look for hermes CLI process (not our own serve.py, not the gateway)
            if "hermes" not in line.lower():
                continue
            if "serve.py" in line or "gateway" in line or "Skin" in line:
                continue
            if "/hermes" not in line:
                continue
            # Try --profile NAME
            m = re.search(r"--profile\s+(\S+)", line)
            if m:
                return m.group(1)
            # Try -p NAME (but not -p followed by another flag)
            m = re.search(r"(?<!\S)-p\s+([a-zA-Z0-9_\-]+)", line)
            if m:
                return m.group(1)
    except Exception:
        pass

    return "default"


# ── Profile selection ─────────────────────────────────────────────────────────
#
# A Hermes profile is a whole home directory: its own config.yaml, its own .env,
# and its own api_server port. So switching profile is not one setting, it is
# every setting this proxy reads — which is why HERMES_HOME is a variable rather
# than the constant it looks like.
PROFILES_DIR = HERMES_ROOT / "profiles"


def list_profiles() -> list:
    """'default' (the top-level home) plus every profile directory under it."""
    names = ["default"]
    try:
        names += sorted(p.name for p in PROFILES_DIR.iterdir()
                        if (p / "config.yaml").is_file())
    except OSError:
        pass
    return names


def _profile_home(name: str) -> Path:
    return HERMES_ROOT if name == "default" else PROFILES_DIR / name


def _profile_port(home: Path) -> int:
    """The port that profile's gateway binds `platforms.api_server` to.

    config.yaml has more than one `api_server:` key and only one of them carries
    a port, so this walks each block rather than grabbing the first `port:` in
    the file — which is how you end up talking to the dashboard.
    """
    try:
        text = (home / "config.yaml").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return 8642
    for m in re.finditer(r"^(\s*)api_server:\s*$", text, re.MULTILINE):
        indent = len(m.group(1))
        for line in text[m.end():].splitlines()[1:]:
            if line.strip() and (len(line) - len(line.lstrip())) <= indent:
                break  # dedented out of the block
            pm = re.match(r"\s*port:\s*(\d+)", line)
            if pm:
                return int(pm.group(1))
    return 8642


def set_profile(name: str) -> bool:
    """Point the proxy at another profile's home, key and port.

    Returns False for a name with no profile directory. An explicit
    HERMES_API_URL still wins — someone who pinned the upstream by hand meant it.
    """
    global HERMES_HOME, UPSTREAM, API_KEY, CONTEXT_LENGTH, ACTIVE_PROFILE, _models_cache
    name = (name or "").strip()
    if name not in list_profiles():
        return False
    with _profile_lock:
        HERMES_HOME = _profile_home(name)
        ACTIVE_PROFILE = name
        # Each profile signs with its own key; carrying the old one over is a
        # 401 that looks like the server being down.
        API_KEY = load_api_key()
        CONTEXT_LENGTH = load_context_length()
        if not UPSTREAM_PINNED:
            UPSTREAM = f"http://127.0.0.1:{_profile_port(HERMES_HOME)}"
    # Both of these describe the profile we just left.
    with _models_lock:
        _models_cache = (0.0, [])
    with _ctx_lock:
        _ctx_cache.clear()
    return True


def fetch_upstream_models() -> list:
    """Fetch available model IDs from the upstream Hermes API."""
    if not API_KEY:
        return []
    try:
        req = urllib.request.Request(
            f"{UPSTREAM}/v1/models",
            headers={"Authorization": f"Bearer {API_KEY}"},
        )
        with urllib.request.urlopen(req, timeout=5) as resp:
            data = json.loads(resp.read().decode("utf-8", "replace"))
            return [m.get("id") for m in data.get("data", []) if m.get("id")]
    except Exception:
        return []


# The scan below reads config.yaml twice and asks the upstream API, and it sits
# on the path of both /api/skin-config and /api/backend — which the widget's menu
# hits every single time it opens. With Hermes down that was a 5s upstream
# timeout per menu open. The answer does not change on that timescale.
MODELS_TTL = 30.0
_models_cache: "tuple[float, list]" = (0.0, [])
_models_lock = threading.Lock()


def get_available_models() -> list:
    global _models_cache
    with _models_lock:
        at, cached = _models_cache
    # Cached even when the scan came back empty: an unreachable upstream is
    # exactly the case where re-asking every time costs the most.
    if at and time.monotonic() - at < MODELS_TTL:
        return cached
    models = _scan_models()
    with _models_lock:
        _models_cache = (time.monotonic(), models)
    return models


def _scan_models() -> list:
    """Get available models from config.yaml providers, plus upstream API."""
    models = set()
    # From config.yaml providers
    cfg = HERMES_HOME / "config.yaml"
    if cfg.is_file():
        try:
            text = cfg.read_text(encoding="utf-8", errors="replace")
            # Look for model lists in provider configs
            for match in re.finditer(r"models:\s*\n((?:\s+-\s+.+\n?)+)", text):
                for model_line in match.group(1).splitlines():
                    model = model_line.strip().lstrip("- ").strip().strip("'\"")
                    if model and not model.startswith("#"):
                        models.add(model)
            # Also look for default_model fields
            for match in re.finditer(r"default_model:\s+(\S+)", text):
                models.add(match.group(1).strip().strip("'\""))
        except OSError:
            pass

    # From config.yaml model.default
    if cfg.is_file():
        try:
            text = cfg.read_text(encoding="utf-8", errors="replace")
            for match in re.finditer(r"^\s*default:\s+(\S+)", text, re.MULTILINE):
                val = match.group(1).strip().strip("'\"")
                if val and val not in ("true", "false", "null"):
                    models.add(val)
        except OSError:
            pass

    # From upstream API (these are the hermes-agent model IDs, not LLM models)
    upstream = fetch_upstream_models()
    models.update(upstream)

    # Filter out non-model entries (config keys, references, etc.)
    filtered = set()
    for m in models:
        # Skip entries that look like config keys or references
        if ":" not in m and not re.match(r"^[a-zA-Z0-9_\-.:]+$", m):
            continue
        # Skip obvious non-models
        if m.startswith(("provider:", "reference_models", "http://", "https://")):
            continue
        # Skip if it looks like a YAML key (no colons or dots typically means it's not a model id)
        if m in ("true", "false", "null", "none", ""):
            continue
        filtered.add(m)

    return sorted(filtered)


API_KEY = load_api_key()
CONTEXT_LENGTH = load_context_length()
ACTIVE_PROFILE = detect_active_profile()
# Adopt the detected profile's home/key/port when it really is a profile on
# disk. A name with no profile directory would otherwise haunt /api/profile
# while the proxy actually serves the default home, so drop it outright.
if not set_profile(ACTIVE_PROFILE):
    ACTIVE_PROFILE = "default"

# ── Proactive push ───────────────────────────────────────────────────────────
# The widget needs the agent to be able to speak first, which the chat API alone
# cannot express — it only ever answers. This is a plain fan-out: POST /api/push
# hands a message to every browser holding GET /api/push open.
#
#   curl -X POST http://127.0.0.1:8766/api/push -d '{"text": "tests are green"}'
#
# Deliberately unauthenticated: it binds to loopback and says nothing that
# anyone with a local shell could not already say.
_push_clients: "list[queue.SimpleQueue]" = []
_push_lock = threading.Lock()


def push_message(text: str) -> int:
    """Fan `text` out to every open SSE listener. Returns the listener count."""
    with _push_lock:
        clients = list(_push_clients)
    for q in clients:
        q.put(text)
    return len(clients)


def _provider_error(raw: bytes) -> str:
    """The human-readable half of a provider's error body.

    OpenAI and Anthropic both nest it under "error"/"message"; anything else is
    handed back as text rather than swallowed, because an unrecognised error
    body is exactly when the raw text is worth seeing.
    """
    if not raw:
        return ""
    try:
        body = json.loads(raw)
    except ValueError:
        return raw.decode("utf-8", "replace")[:400]
    if isinstance(body, dict):
        err = body.get("error")
        if isinstance(err, dict) and err.get("message"):
            return str(err["message"])
        if isinstance(err, str):
            return err
        if body.get("message"):
            return str(body["message"])
    return raw.decode("utf-8", "replace")[:400]


def user_commands() -> list:
    """The custom commands, or an empty list if there are none yet."""
    try:
        loaded = json.loads(USER_COMMANDS.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    return [c for c in loaded if isinstance(c, dict) and c.get("name") and c.get("url")]


def run_user_command(name: str, arg: str) -> tuple[bool, str]:
    """Call the command named `name` with `arg`, and find the answer in the reply.

    The URL is looked up by name and never taken from the caller: this endpoint
    is reachable from the page, and one that fetched any URL handed to it would
    be an open proxy onto everything the machine can reach.
    """
    for cmd in user_commands():
        if cmd["name"] == name:
            break
    else:
        return False, f"No command named /{name}."

    url = cmd["url"].replace("{}", urllib.parse.quote(arg.strip(), safe=""))
    if not url.startswith(("http://", "https://")):
        return False, "That command's URL isn't http."
    req = urllib.request.Request(url, headers={"User-Agent": "VeraAgent/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            body = resp.read(200_000).decode("utf-8", "replace")
    except (urllib.error.URLError, OSError, ValueError) as exc:
        return False, f"/{name} didn't answer ({exc.__class__.__name__})."
    return True, _readable(body)


def _readable(body: str) -> str:
    """The speakable part of a reply.

    JSON gets walked for the longest string in it, which is the summary, the
    definition or the joke in every keyless API worth wiring up. Anything else
    is handed back as it arrived, trimmed — a plain-text API needs no help.
    """
    try:
        data = json.loads(body)
    except ValueError:
        return body.strip()[:1200]

    best = ""

    def walk(node) -> None:
        nonlocal best
        if isinstance(node, str):
            if len(node) > len(best):
                best = node
        elif isinstance(node, dict):
            for value in node.values():
                walk(value)
        elif isinstance(node, list):
            for value in node:
                walk(value)

    walk(data)
    # Nothing but numbers in there: the raw JSON is more use than an empty
    # string, and it is short enough to read when it looks like that.
    return (best.strip() or body.strip())[:1200]


def merged_characters() -> dict:
    """The bundled roster plus every character the user added.

    A user folder needs no `character.json` at all — the folder name and an
    `idle_strip.png` are enough to draw with — so the manifest is optional
    decoration rather than a requirement for adding artwork by hand.
    """
    try:
        manifest = json.loads((ROOT / "characters.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        manifest = {"default": "mia", "characters": {}}
    roster = manifest.setdefault("characters", {})

    if USER_CHARACTERS.is_dir():
        for folder in sorted(USER_CHARACTERS.iterdir()):
            name = folder.name
            # A bundled character of the same name wins: the artwork in the app
            # is what its manifest entry describes.
            if not folder.is_dir() or name.startswith(".") or name in roster:
                continue
            if not (folder / "idle_strip.png").is_file():
                continue
            try:
                entry = json.loads((folder / "character.json").read_text(encoding="utf-8"))
            except (OSError, ValueError):
                entry = {}
            entry.setdefault("label", name.capitalize())
            entry["dir"] = f"user-characters/{name}"
            entry["portrait"] = f"user-characters/{name}/portrait.png"
            roster[name] = entry

    # The user's own edits, last, over whichever manifest the character came
    # from — the same order Character.load() applies them in on the widget side.
    try:
        overlay = json.loads(USER_CHARACTER_SETTINGS.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        overlay = {}
    if isinstance(overlay, dict):
        for name, fields in overlay.items():
            entry = roster.get(name)
            if not isinstance(entry, dict) or not isinstance(fields, dict):
                continue
            # Only the four the window edits: everything else in an entry is
            # where the artwork is, and a stray `dir` in here would point a
            # character at a folder that does not exist. Empty is "no opinion"
            # — clearing a name back to the manifest's is exactly that — so it
            # must not overwrite the value it is falling back to.
            entry.update({
                k: v
                for k, v in fields.items()
                if k in ("label", "backend", "model", "prompt")
                and isinstance(v, str)
                and v
            })
    return manifest


class SkinHandler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(ROOT), **kwargs)

    def log_message(self, fmt: str, *args) -> None:
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def translate_path(self, path: str) -> str:
        """Map /user-characters/<name>/... into the user data directory.

        Everything else is served from ROOT as before. Split out here rather
        than handled in do_GET so that HEAD, Range requests and the caching
        headers SimpleHTTPRequestHandler already gets right keep working.
        """
        clean = urllib.parse.urlparse(path).path
        if not clean.startswith("/user-characters/"):
            return super().translate_path(path)
        # Resolve against the base and confirm the result is still inside it.
        # `..` in the URL would otherwise walk out of the character directory
        # and serve any file the user can read.
        rest = urllib.parse.unquote(clean[len("/user-characters/"):])
        target = (USER_CHARACTERS / rest).resolve()
        base = USER_CHARACTERS.resolve()
        if target != base and base not in target.parents:
            return str(base / "__forbidden__")
        return str(target)

    def _send_json(self, code: int, payload: dict) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:  # noqa: N802
        # Checked on every route including static files: the page itself is
        # what a rebound name would be after.
        if self._reject_bad_host():
            return
        path = self.path.split("?", 1)[0]
        if path == "/api/skin-config":
            active = get_backend()
            if active == "claude":
                models = [CLAUDE_MODEL_LABEL]
                model = CLAUDE_MODEL_LABEL
            elif active == "direct":
                cfg = direct_backend.CONFIG.snapshot()
                model = cfg["model"]
                # Whatever the provider lists, with the chosen model guaranteed
                # present — a provider that will not enumerate its models should
                # not make the one the user typed disappear from the dropdown.
                models = direct_backend.list_models(direct_backend.CONFIG)
                if model and model not in models:
                    models = [model] + models
            else:
                models = get_available_models()
                # Same answer /api/backend gives. These disagreed, so which
                # model you got depended on which endpoint the page asked.
                model = _default_hermes_model()
            self._send_json(
                200,
                {
                    "endpoint": "/v1",
                    "model": model,
                    "contextLength": CONTEXT_LENGTH,
                    "upstream": UPSTREAM,
                    "proxyAuth": bool(API_KEY),
                    "hasKey": bool(API_KEY),
                    "profile": ACTIVE_PROFILE,
                    "profiles": list_profiles(),
                    "availableModels": models,
                    "backend": active,
                    "backends": list(BACKENDS),
                },
            )
            return
        if path == "/api/health":
            ok, detail = probe_upstream()
            self._send_json(
                200 if ok else 502,
                {"ok": ok, "upstream": UPSTREAM, "detail": detail, "proxyAuth": bool(API_KEY)},
            )
            return
        if path == "/api/context-length":
            query = urllib.parse.parse_qs(self.path.partition("?")[2])
            model = (query.get("model") or [""])[0]
            tokens, source = resolve_context_length(model)
            self._send_json(200, {"model": model, "contextLength": tokens, "source": source})
            return
        if path == "/api/models":
            models = get_available_models()
            self._send_json(200, {"models": models, "profile": ACTIVE_PROFILE})
            return
        if path == "/api/push":
            self._push_stream()
            return
        if path == "/api/backend":
            self._send_json(200, self._backend_state())
            return
        if path == "/api/profile":
            self._send_json(200, self._profile_state())
            return
        if path == "/api/direct":
            state = direct_backend.CONFIG.snapshot()
            state["ready"] = direct_backend.CONFIG.ready
            state["kinds"] = list(direct_backend.KINDS)
            # Offered during onboarding as the no-key path, so the answer has to
            # be current rather than cached from launch.
            state["ollamaRunning"] = direct_backend.ollama_running()
            self._send_json(200, state)
            return
        if path == "/api/providers":
            # Catalog merged with live state. Both halves carry hasKey flags,
            # never a key — this is the page the settings cards are drawn from.
            self._send_json(200, {
                "providers": direct_backend.provider_catalog(),
                "state": direct_backend.CONFIG.providers_state(),
            })
            return
        if path == "/api/direct/models":
            query = urllib.parse.parse_qs(self.path.partition("?")[2])
            pid = (query.get("provider") or [""])[0].strip()
            if pid:
                # A read must not write: asking about a provider that is
                # neither in the catalog nor already configured used to mint
                # a persistent custom slot as a side effect of the lookup.
                known = {p["id"] for p in direct_backend.provider_catalog()}
                known |= {r["id"] for r in direct_backend.CONFIG.providers_state()}
                if pid not in known:
                    self._send_json(404, {"error": "unknown provider"})
                    return
                models, err = _provider_models(pid)
                if err is not None:
                    self._send_json(err[0], {"error": err[1]})
                    return
                self._send_json(200, {"models": models, "provider": pid})
                return
            self._send_json(200, {"models": direct_backend.list_models(direct_backend.CONFIG)})
            return
        if path == "/api/voices":
            self._send_json(200, _voices_payload())
            return
        if path.startswith("/v1/"):
            # GET /v1/models is harmless, but the same handler serves the
            # streaming endpoints, so it is guarded with the rest.
            if self._reject_cross_site():
                return
            self._proxy()
            return
        if path == "/api/commands":
            self._send_json(200, {"commands": user_commands()})
            return
        if path == "/api/command-run":
            query = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
            ok, text = run_user_command(
                query.get("name", [""])[0], query.get("q", [""])[0]
            )
            self._send_json(200 if ok else 400, {"ok": ok, "text": text})
            return
        if path == "/characters.json":
            # Served rather than read off disk so the page sees the characters
            # the user added as well as the ones that shipped. app.js asks for
            # this exact path and needs no knowledge that the roster has two
            # halves — the merge happens here, once, for both front ends.
            self._send_json(200, merged_characters())
            return
        # The document root is the directory serve.py sits in, which in a
        # checkout is the whole repo — .git, .env files and all. Nothing the
        # page loads begins with a dot, so nothing that does is ours to hand out.
        if self._blocked_static():
            return
        super().do_GET()

    def end_headers(self) -> None:
        # Every response from this server is local, same-host, and session
        # content: sprites, pages, manifest. WebKit's disk cache (Cache.db)
        # kept stale sprite bytes across app restarts, so art edits appeared
        # "not applied" until the cache was wiped by hand. Never cache here.
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def do_HEAD(self) -> None:  # noqa: N802
        # The stock handler answers HEAD with no guard at all — a body-less
        # confirmation the file exists, plus its length. Static only: every
        # route above is GET/POST, so the guards plus super() are the whole verb.
        if self._reject_bad_host():
            return
        if self._blocked_static():
            return
        super().do_HEAD()

    def _blocked_static(self) -> bool:
        """Refuse any path under a dot-named component, whatever its encoding.

        The browser sends `/%2edata`, this check used to look at the raw path,
        and SimpleHTTPRequestHandler did the unquoting afterwards — so the
        encoded form of `.git` or `.data` sailed straight through a guard that
        had already said no to the real name. The guard now sees the decoded
        path, the same one translate_path will resolve.
        """
        decoded = urllib.parse.unquote(self.path.split("?", 1)[0])
        if any(part.startswith(".") for part in decoded.split("/")):
            self.send_error(404, "Not Found")
            return True
        return False

    def _backend_state(self) -> dict:
        active = get_backend()
        return {
            "backend": active,
            "available": list(BACKENDS),
            # Reported whichever backend is active: it is what claude *would*
            # start in, which is what someone about to switch wants to know.
            "cwd": CLAUDE_CWD,
            "permissionMode": CLAUDE_PERMISSION_MODE,
            # The Hermes model is whatever the upstream reports, not a constant.
            # Hardcoding it here meant a switch back to hermes overwrote a model
            # the user had chosen with /model.
            "model": CLAUDE_MODEL_LABEL if active == "claude" else _default_hermes_model(),
        }

    def _profile_state(self) -> dict:
        ok, detail = probe_upstream()
        return {
            "profile": ACTIVE_PROFILE,
            "available": list_profiles(),
            "upstream": UPSTREAM,
            "pinned": UPSTREAM_PINNED,
            # Not "ok": the POST reply merges this dict over its own {"ok": True},
            # and "the switch worked" and "something is listening there" are
            # different answers. Switching to a profile whose gateway is down is
            # a successful switch.
            "upstreamOk": ok,
            "detail": detail,
        }

    def do_POST(self) -> None:  # noqa: N802
        path = self.path.split("?", 1)[0]
        # Every POST here has a side effect: it talks to an agent, switches
        # which agent that is, or puts words in her mouth.
        if self._reject_bad_host() or self._reject_cross_site():
            return
        if path == "/v1/audio/speech":
            # Speech is not chat: left to the prefix rule below, this would be
            # proxied to the LLM provider like every other /v1/* call.
            self._speech_proxy()
            return
        if path == "/api/memory/extract":
            self._memory_extract()
            return
        if path == "/api/memory/phrase":
            self._memory_phrase()
            return
        if path.startswith("/v1/"):
            self._proxy()
            return
        if path == "/api/backend":
            length = int(self.headers.get("Content-Length", "0") or "0")
            raw = self.rfile.read(length).decode("utf-8", "replace") if length else ""
            # A bare string is still accepted as a backend name, so a hand-typed
            # curl works; anything structured comes as an object.
            try:
                body = json.loads(raw) if raw.lstrip().startswith("{") else {"backend": raw}
            except (json.JSONDecodeError, AttributeError):
                body = {"backend": raw}
            if not isinstance(body, dict):
                body = {"backend": str(body)}

            if body.get("cwd") is not None:
                ok, detail = set_cwd(str(body["cwd"]))
                if not ok:
                    self._send_json(400, {"ok": False, "detail": detail})
                    return

            want = body.get("backend")
            if want is not None and str(want).strip():
                if not set_backend(str(want)):
                    self._send_json(400, {"ok": False, "detail": f"unknown backend: {want!r}",
                                          "available": list(BACKENDS)})
                    return
                # Leaving the claude backend releases the CLI process; it comes
                # back with --resume and its history intact if we switch back.
                if get_backend() != "claude":
                    stop_claude()
            self._send_json(200, {"ok": True, **self._backend_state()})
            return
        if path == "/api/direct":
            length = int(self.headers.get("Content-Length", "0") or "0")
            raw = self.rfile.read(length).decode("utf-8", "replace") if length else ""
            try:
                body = json.loads(raw or "{}")
            except json.JSONDecodeError:
                self._send_json(400, {"ok": False, "detail": "body must be JSON"})
                return
            if not isinstance(body, dict):
                self._send_json(400, {"ok": False, "detail": "body must be an object"})
                return
            kind = body.get("kind")
            # The widget names its provider by catalog id ("openrouter"), not
            # wire kind ("openai"): a kind matching a catalog id selects that
            # provider, and update() below files it in the catalog slot — the
            # backend has always resolved ids this way; the gate just hadn't.
            if kind is not None and str(kind) not in direct_backend.KINDS \
                    and direct_backend.provider(str(kind)) is None:
                self._send_json(400, {"ok": False, "detail": f"unknown kind: {kind!r}",
                                      "kinds": list(direct_backend.KINDS)})
                return
            pid = None
            if body.get("provider") is not None:
                pid = str(body["provider"]).strip()
                if not pid:
                    self._send_json(400, {"error": "provider id is empty"})
                    return
            if pid is not None and kind is not None:
                # A provider and a kind that disagree is a caller bug — naming
                # both in the error beats filing config under a confusion.
                entry = direct_backend.provider(pid)
                if entry is not None and entry["kind"] != str(kind):
                    self._send_json(400, {"error":
                        f"conflict: provider {pid!r} is kind {entry['kind']!r}, "
                        f"which does not match kind {str(kind)!r}"})
                    return
            # None means "leave alone", so a settings pane can save the model
            # without resending the key it never displayed.
            try:
                state = direct_backend.CONFIG.update(
                    provider=pid,
                    kind=str(kind) if kind is not None else None,
                    base=str(body["base"]) if body.get("base") is not None else None,
                    key=str(body["key"]) if body.get("key") is not None else None,
                    model=str(body["model"]) if body.get("model") is not None else None,
                )
            except ValueError as e:
                self._send_json(400, {"error": str(e)})
                return
            if body.get("key") is not None:
                # X-Vera-Keychain: the widget already filed the key in the real
                # Keychain — the slot in memory is the whole story. A web
                # browser has no Keychain, so its keys also hit disk, or a
                # restart would strand the panel it configured.
                if self.headers.get("X-Vera-Keychain", "").strip() != "1":
                    KEY_STORE.set(state["provider"], str(body["key"]).strip())
            # A POST can change key/base, and either one changes the answer to
            # "which models does this provider have" — drop the cached list.
            with _direct_models_lock:
                _direct_models_cache.pop(state["provider"], None)
            _save_direct_state()
            state["ready"] = direct_backend.CONFIG.ready
            self._send_json(200, {"ok": True, **state})
            return
        if path == "/api/direct/probe":
            try:
                length = int(self.headers.get("Content-Length", "0") or "0")
            except ValueError:
                self._send_json(400, {"error": "Content-Length must be an integer"})
                return
            # A provider id plus maybe a key — the speech proxy's budget is
            # generous here too; more is a misdirected upload, not a probe.
            raw = self.rfile.read(min(length, 65536)).decode("utf-8", "replace") if length else ""
            try:
                body = json.loads(raw or "{}")
            except json.JSONDecodeError:
                self._send_json(400, {"error": "body must be JSON"})
                return
            if not isinstance(body, dict):
                self._send_json(400, {"error": "body must be an object"})
                return
            pid = str(body.get("provider") or "").strip()
            entry = direct_backend.provider(pid)
            if entry is None and pid not in {
                r["id"] for r in direct_backend.CONFIG.providers_state()
            }:
                self._send_json(404, {"error": "unknown provider"})
                return
            # Try-before-you-save: the probe's whole promise is saying "this
            # key works" without ever becoming the place a key gets saved. A
            # typed key overrides the stored one inside a throwaway snapshot —
            # no update(), no keyring, no state file.
            snap = direct_backend.CONFIG.slot_snapshot(pid)
            if body.get("key"):
                snap["key"] = str(body["key"]).strip()
            try:
                models = direct_backend.fetch_models(
                    snap, (entry or {}).get("modelsPath") or None,
                    timeout=PROBE_TIMEOUT)
            except direct_backend.ProviderError as e:
                # The provider's own 401/403 means "the key is wrong" — that
                # distinction is the probe's reason to exist, so it survives
                # here instead of being flattened into 502 like a chat error.
                status = e.status
                if e.http_status in (401, 403):
                    status = 401
                self._send_json(status, {"ok": False, "error": str(e)})
                return
            self._send_json(200, {"ok": True, "models": len(models)})
            return
        if path == "/api/profile":
            length = int(self.headers.get("Content-Length", "0") or "0")
            raw = self.rfile.read(length).decode("utf-8", "replace") if length else ""
            try:
                body = json.loads(raw) if raw.lstrip().startswith("{") else {"profile": raw}
            except (json.JSONDecodeError, AttributeError):
                body = {"profile": raw}
            want = body.get("profile") if isinstance(body, dict) else raw
            if not set_profile(str(want or "")):
                self._send_json(400, {"ok": False, "detail": f"unknown profile: {want!r}",
                                      "available": list_profiles()})
                return
            self._send_json(200, {"ok": True, **self._profile_state()})
            return
        if path == "/api/push":
            length = int(self.headers.get("Content-Length", "0") or "0")
            raw = self.rfile.read(length).decode("utf-8", "replace") if length else ""
            # Accept {"text": "..."} or a bare string, so a hand-typed curl works.
            try:
                text = json.loads(raw).get("text", "") if raw.lstrip().startswith("{") else raw
            except (json.JSONDecodeError, AttributeError):
                text = raw
            text = str(text).strip()
            if not text:
                self._send_json(400, {"ok": False, "detail": "empty text"})
                return
            self._send_json(200, {"ok": True, "delivered": push_message(text)})
            return
        self.send_error(404, "Not Found")

    def _push_stream(self) -> None:
        """Hold an SSE connection open, relaying whatever push_message() sends.

        Explicitly HTTP/1.1 with chunked framing, unlike every other response
        here. BaseHTTPRequestHandler defaults to HTTP/1.0, which has no way to
        delimit a message inside an open-ended body — the client is supposed to
        read until the connection closes. curl and Chromium tolerate that and
        surface events as they arrive; WebKit does not, and buffers the whole
        stream until EOF. Since WKWebView *is* the widget, an unframed stream
        means the sprite never bubbles. Each event is its own chunk, so there is
        a length prefix telling WebKit exactly where the message ends.
        """
        q: queue.SimpleQueue = queue.SimpleQueue()
        with _push_lock:
            _push_clients.append(q)

        def chunk(data: bytes) -> None:
            self.wfile.write(b"%X\r\n" % len(data) + data + b"\r\n")
            self.wfile.flush()

        try:
            self.protocol_version = "HTTP/1.1"
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            chunk(b": connected\n\n")
            while True:
                try:
                    text = q.get(timeout=25)
                    payload = json.dumps({"text": text})
                    chunk(f"event: push\ndata: {payload}\n\n".encode())
                except queue.Empty:
                    # A comment keeps the socket warm and, more importantly, is
                    # how a client that closed mid-idle gets noticed — the write
                    # raises rather than this thread leaking until process exit.
                    chunk(b": ping\n\n")
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            with _push_lock:
                if q in _push_clients:
                    _push_clients.remove(q)

    def log_request(self, *args) -> None:  # noqa: N802
        # The SSE stream and its pings would otherwise fill the log with noise.
        if not self.path.startswith("/api/push"):
            super().log_request(*args)

    def do_OPTIONS(self) -> None:  # noqa: N802
        if self._reject_bad_host():
            return
        # Reflecting the caller's Origin is the same as allowing every site, so
        # only our own is echoed. Everything here is same-origin anyway; the
        # page is served by this server.
        origin = self.headers.get("Origin", "").strip().rstrip("/")
        self.send_response(204)
        if origin in _SELF_ORIGINS:
            self.send_header("Access-Control-Allow-Origin", origin)
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.send_header(
                "Access-Control-Allow-Headers",
                "Authorization, Content-Type, X-Hermes-Session-Id",
            )
            self.send_header("Access-Control-Max-Age", "600")
        self.end_headers()

    def _cross_site(self) -> bool:
        """True when the caller is a web page belonging to somebody else.

        Loopback is not a security boundary: any page in any tab can reach this
        server. It cannot *read* the response cross-origin, but a plain-text
        body needs no preflight, so it can absolutely cause the side effect.
        That is survivable when the side effect is talking to Hermes and quite
        a lot less so now that one of the backends is a shell-capable agent
        running with permission checks bypassed.

        Browsers attach Origin to state-changing fetches — including no-cors
        ones, where it is exactly this check the request cannot pass. curl and
        the widget's own Swift code send none, and a local shell could run the
        command itself anyway, so an absent Origin stays allowed and the
        documented `curl /api/push` workflow keeps working.
        """
        site = self.headers.get("Sec-Fetch-Site", "").strip().lower()
        # "same-site" is deliberately not accepted: ports do not distinguish a
        # site, so anything on another localhost port counts as same-site and
        # would be waved through. "none" is a typed URL or a bookmark.
        if site and site not in ("same-origin", "none"):
            return True
        origin = self.headers.get("Origin", "").strip().rstrip("/")
        return bool(origin) and origin not in _SELF_ORIGINS

    def _reject_bad_host(self) -> bool:
        """Refuse a request addressed to a name that is not ours.

        Same-origin GETs carry no Origin, so the cross-site check cannot see
        them. That leaves DNS rebinding: a page on evil.com whose name is
        re-pointed at 127.0.0.1 reaches this server with `Host: evil.com` and
        reads whatever it likes — the working directory, the permission mode,
        and anything behind GET /v1/* using the Hermes key this proxy injects.

        A browser cannot forge Host, so pinning it to the names we actually
        answer to closes that without touching curl, which sends our own.
        """
        host = self.headers.get("Host", "").strip().lower()
        if not host:
            return False  # HTTP/1.0 client; not a browser, cannot be rebound
        name = host.rsplit(":", 1)[0].strip("[]") if ":" in host else host
        if name in _SELF_HOSTNAMES:
            return False
        self.send_error(421, "Misdirected Request")
        return True

    def _reject_cross_site(self) -> bool:
        """Answer and return True if this request must not proceed."""
        if not self._cross_site():
            return False
        self._send_json(403, {"error": {
            "message": "Cross-site request refused. This endpoint is for the widget itself.",
            "type": "cross_site_denied",
        }})
        return True

    def _memory_extract(self) -> None:
        """Stateless model extraction for the native Swift MemoryEngine.

        This endpoint never writes a memory. It returns validated candidates to
        the app, whose own SQLite store controls review, dedupe and scheduling.
        A distinct Hermes session id keeps extraction out of the visible chat's
        session; Claude Code is not borrowed for background turns because its
        single CLI conversation belongs to the user.
        """
        try:
            length = int(self.headers.get("Content-Length", "0") or "0")
        except ValueError:
            self._send_json(400, {"error": "Content-Length must be an integer"})
            return
        if length <= 0 or length > 65536:
            self._send_json(400, {"error": "memory extraction body must be 1–65536 bytes"})
            return
        try:
            body = json.loads(self.rfile.read(length))
        except (json.JSONDecodeError, UnicodeDecodeError):
            self._send_json(400, {"error": "body must be JSON"})
            return
        if not isinstance(body, dict):
            self._send_json(400, {"error": "body must be an object"})
            return
        user = str(body.get("user") or "").strip()
        assistant = str(body.get("assistant") or "").strip()
        if not user or not assistant:
            self._send_json(400, {"error": "user and assistant text are required"})
            return
        include_image = body.get("include_image", False)
        if not isinstance(include_image, bool):
            self._send_json(400, {"error": "include_image must be a boolean"})
            return

        content = self._memory_completion(
            memory_extractor.build_messages(
                user, assistant, include_image=include_image),
            max_tokens=1200, temperature=0, operation="memory extraction")
        if content is None:
            return
        try:
            result = memory_extractor.parse_extraction(
                content, include_image=include_image)
        except ValueError as e:
            self._send_json(502, {"error": f"memory extraction failed: {e}"})
            return
        self._send_json(200, result)

    def _memory_phrase(self) -> None:
        """Phrase one already-selected follow-up in the active character's voice."""
        try:
            length = int(self.headers.get("Content-Length", "0") or "0")
        except ValueError:
            self._send_json(400, {"error": "Content-Length must be an integer"})
            return
        if length <= 0 or length > 32768:
            self._send_json(400, {"error": "memory phrasing body must be 1–32768 bytes"})
            return
        try:
            body = json.loads(self.rfile.read(length))
        except (json.JSONDecodeError, UnicodeDecodeError):
            self._send_json(400, {"error": "body must be JSON"})
            return
        if not isinstance(body, dict):
            self._send_json(400, {"error": "body must be an object"})
            return
        question = str(body.get("question") or "").strip()
        if not question:
            self._send_json(400, {"error": "question is required"})
            return
        summary = str(body.get("summary") or "").strip()
        character = str(body.get("character") or "Vera").strip()
        persona = str(body.get("persona") or "").strip()
        content = self._memory_completion(
            memory_extractor.build_phrasing_messages(question, summary, character, persona),
            max_tokens=180, temperature=0.4, operation="memory phrasing")
        if content is None:
            return
        self._send_json(200, {"text": memory_extractor.clean_phrase(content, question)})

    def _memory_completion(self, messages: list[dict], max_tokens: int,
                           temperature: float, operation: str) -> str | None:
        """One non-streaming call through the active provider, with no storage.

        Errors are answered here and return None. The native caller's fallback
        is the canonical follow-up, so a provider outage cannot silence it.
        """
        backend = get_backend()
        if backend == "claude":
            self._send_json(503, {"error":
                f"{operation} is unavailable on Claude Code; using the stored text"})
            return None

        payload = {"model": "", "messages": messages, "stream": False,
                   "max_tokens": max_tokens, "temperature": temperature}
        if backend == "direct":
            snap = direct_backend.CONFIG.request_snapshot()
            if not (snap["base"] and (snap["key"] or snap["kind"] == "ollama")):
                self._send_json(503, {"error": "no provider configured"})
                return None
            payload["model"] = snap["model"]
            wire = direct_backend.translate_request(json.dumps(payload).encode(), snap)
            url = direct_backend.target_url(snap, "/v1/chat/completions")
            headers = direct_backend.headers_for(snap)
        else:
            snap = None
            ensure_upstream()
            payload["model"] = _default_hermes_model()
            wire = json.dumps(payload).encode()
            url = f"{UPSTREAM}/v1/chat/completions"
            headers = {"Content-Type": "application/json", "Accept": "application/json",
                       "X-Hermes-Session-Id": f"vera-memory-{time.time_ns()}"}
            if API_KEY:
                headers["Authorization"] = f"Bearer {API_KEY}"

        req = urllib.request.Request(url, data=wire, headers=headers, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=120) as response:
                answer = json.loads(response.read().decode("utf-8", "replace"))
            if snap is not None and snap["kind"] == "anthropic":
                answer = direct_backend.translate_nonstreaming(answer)
            return memory_extractor.completion_text(answer)
        except urllib.error.HTTPError as e:
            detail = e.read(65537)[:65536] if hasattr(e, "read") else b""
            self._send_json(502, {"error": _provider_error(detail) or f"provider: {e.code} {e.reason}"})
        except (TimeoutError, socket.timeout):
            self._send_json(504, {"error": f"{operation} timed out"})
        except Exception as e:  # noqa: BLE001
            self._send_json(502, {"error": f"{operation} failed: {e}"})
        return None

    def _direct(self) -> None:
        """Proxy to the user's own provider, translating for Anthropic.

        Structurally the same pass-through as the Hermes half below, with three
        differences: nothing is launched first (there is no local agent to
        start), the key and address come from direct_backend.CONFIG rather than
        from a Hermes home, and an Anthropic provider needs both the request and
        the response rewritten.

        The whole request is assembled from ONE snapshot: a provider switch
        landing between the URL build and the header build would otherwise send
        one provider's URL another provider's key.
        """
        snap = direct_backend.CONFIG.request_snapshot()
        if not (snap["base"] and (snap["key"] or snap["kind"] == "ollama")):
            self._send_json(
                503,
                {
                    "error": {
                        "message": "No provider is configured. Open the menu bar "
                        "icon ▸ Set Up Model… to paste a key, or point it at "
                        "a local Ollama.",
                        "type": "not_configured",
                    }
                },
            )
            return

        length = int(self.headers.get("Content-Length", "0") or "0")
        body = self.rfile.read(length) if length > 0 else None
        if body:
            body = direct_backend.translate_request(body, snap)

        anthropic = snap["kind"] == "anthropic"
        url = direct_backend.target_url(snap, self.path)
        req = urllib.request.Request(
            url, data=body, headers=direct_backend.headers_for(snap), method=self.command
        )
        try:
            resp = urllib.request.urlopen(req, timeout=600)
        except urllib.error.HTTPError as e:
            detail = e.read() if hasattr(e, "read") else b""
            # The provider's own error is the useful one — a bad key, a model
            # that does not exist, a rate limit. Passed through rather than
            # flattened into "proxy error", but relabelled so the page can tell
            # it came from upstream and not from here.
            self._send_json(
                e.code,
                {
                    "error": {
                        "message": _provider_error(detail) or f"{e.code} {e.reason}",
                        "type": "provider_error",
                    }
                },
            )
            return
        except Exception as e:  # noqa: BLE001
            self._send_json(
                502,
                {"error": {"message": f"Could not reach {snap['base']}: {e}",
                           "type": "proxy_error"}},
            )
            return

        with resp:
            streaming = "text/event-stream" in (resp.headers.get("Content-Type") or "")
            self.send_response(resp.status)
            self.send_header(
                "Content-Type",
                "text/event-stream" if streaming else "application/json",
            )
            self.send_header("Cache-Control", "no-store")
            self.end_headers()

            if anthropic and not streaming:
                try:
                    payload = direct_backend.translate_nonstreaming(json.loads(resp.read()))
                except ValueError:
                    payload = {"error": {"message": "unreadable provider response",
                                         "type": "provider_error"}}
                self.wfile.write(json.dumps(payload).encode("utf-8"))
                return

            stream = direct_backend.AnthropicStream(snap["model"]) if anthropic else None
            while True:
                chunk = resp.read(4096)
                if not chunk:
                    break
                if stream is not None:
                    chunk = stream.feed(chunk)
                    if not chunk:
                        continue
                try:
                    self.wfile.write(chunk)
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError):
                    return
            if stream is not None:
                try:
                    self.wfile.write(stream.finish())
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError):
                    pass

    def _claude_completions(self) -> None:
        """Answer /v1/chat/completions from the Claude Code CLI.

        Only the last user message is forwarded. The CLI owns the transcript —
        replaying the page's whole history every turn would duplicate it into a
        session that already remembers.
        """
        from claude_backend import SSE_DONE, Busy, StreamTranslator, sse

        length = int(self.headers.get("Content-Length", "0") or "0")
        try:
            body = json.loads(self.rfile.read(length) or b"{}") if length else {}
        except json.JSONDecodeError:
            self._send_json(400, {"error": {"message": "bad JSON", "type": "invalid_request"}})
            return

        messages = body.get("messages") or []
        text = ""
        for m in reversed(messages):
            if m.get("role") == "user":
                content = m.get("content")
                # Content can be a string or the array form; both reach here.
                if isinstance(content, list):
                    text = "".join(p.get("text", "") for p in content if isinstance(p, dict))
                else:
                    text = str(content or "")
                break
        if not text.strip():
            self._send_json(400, {"error": {"message": "no user message", "type": "invalid_request"}})
            return

        # Refuse a concurrent turn before committing to a 200 and an SSE body,
        # so the page gets a real status it can show rather than an error
        # smuggled into the middle of a reply.
        proc = claude_process()
        try:
            stream = proc.ask(text)
            first = next(stream)
        except Busy as e:
            self._send_json(429, {"error": {"message": str(e), "type": "busy"}})
            return
        except StopIteration:
            first = None
        except Exception as e:  # noqa: BLE001
            self._send_json(502, {"error": {"message": str(e), "type": "claude_backend"}})
            return

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()

        translator = StreamTranslator(CLAUDE_MODEL_LABEL)
        try:
            for event in ([first] if first is not None else []):
                for chunk in translator.feed(event):
                    self.wfile.write(sse(chunk))
                    self.wfile.flush()
            for event in stream:
                for chunk in translator.feed(event):
                    self.wfile.write(sse(chunk))
                    self.wfile.flush()
            self.wfile.write(SSE_DONE)
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass  # page navigated away mid-stream
        except Exception as e:  # noqa: BLE001
            # Already committed to a 200 and an SSE body, so the error has to
            # arrive as content or the chat just stops with no explanation.
            try:
                self.wfile.write(sse({
                    "id": translator.id,
                    "object": "chat.completion.chunk",
                    "created": int(time.time()),
                    "model": CLAUDE_MODEL_LABEL,
                    "choices": [{"index": 0, "delta": {"content": f"\n\n⚠ Claude Code backend: {e}"},
                                 "finish_reason": "stop"}],
                }))
                self.wfile.write(SSE_DONE)
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
        finally:
            # Closing the generator raises GeneratorExit inside the turn, which
            # is what tells it the reply was abandoned and the CLI has to be
            # killed rather than left holding unread events.
            stream.close()

    def _speech_proxy(self) -> None:
        """POST /v1/audio/speech — passthrough to a configured speech server.

        The page (PREVIEW in settings; later, spoken replies) needs TTS without
        knowing where the speech servers live. endpoints.json maps an engine
        name ("kokoro", "voicebox") to a base URL and this forwards an
        OpenAI-shaped request to <base>/v1/audio/speech, then streams the audio
        back under the server's own content-type.

        Every failure here is JSON, even "nothing is configured" — the panel
        shows the message verbatim, and the static handler's HTML error page
        would arrive as an alert full of markup. With no endpoints.json the
        exact answer is
            503 {"error": "no speech server configured for engine '<name>' —
                 set one in .data/endpoints.json"}
        """
        length = int(self.headers.get("Content-Length", "0") or "0")
        # Input text plus a voice id — 64 KiB of request is generous; more is
        # a misdirected upload, not a sentence to speak.
        raw = self.rfile.read(min(length, 65536)).decode("utf-8", "replace") if length else ""
        try:
            body = json.loads(raw or "{}")
        except json.JSONDecodeError:
            self._send_json(400, {"error": "body must be JSON"})
            return
        if not isinstance(body, dict):
            self._send_json(400, {"error": "body must be an object"})
            return
        engine = str(body.get("engine") or "").strip()
        text = str(body.get("input") or "")
        if not text.strip():
            self._send_json(400, {"error": "input is empty"})
            return
        base = _speech_engines().get(engine)
        if base is None:
            self._send_json(503, {"error":
                f"no speech server configured for engine {engine!r} — "
                f"set one in .data/endpoints.json"})
            return
        # The engine name doubles as the model: kokoro's server selects the
        # loaded synth that way, and a voicebox ignores it.
        payload = {"model": engine, "input": text}
        if body.get("voice"):
            payload["voice"] = str(body["voice"])
        req = urllib.request.Request(
            f"{base}/v1/audio/speech",
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json", "Accept": "*/*"})
        try:
            upstream = urllib.request.urlopen(req, timeout=SPEECH_TIMEOUT)
        except urllib.error.HTTPError as e:
            # The server's own status and body (capped): it knows what it
            # didn't like — a bad voice id, an over-long input — and flattening
            # that into a 502 would erase the answer.
            try:
                detail = e.read(65537)[:65536]
            except Exception:  # noqa: BLE001
                detail = b""
            ctype = "application/json"
            if e.headers is not None:
                ctype = e.headers.get("Content-Type") or ctype
            self.send_response(e.code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(detail)))
            self.end_headers()
            if detail:
                self.wfile.write(detail)
            return
        except urllib.error.URLError as e:
            reason = getattr(e, "reason", e)
            if isinstance(reason, (TimeoutError, socket.timeout)):
                self._send_json(504, {"error": "speech server timed out"})
            else:
                self._send_json(502, {"error": f"cannot reach speech server: {reason}"})
            return
        except (TimeoutError, socket.timeout):
            self._send_json(504, {"error": "speech server timed out"})
            return
        with upstream:
            self.send_response(200)
            self.send_header(
                "Content-Type",
                upstream.headers.get("Content-Type") or "application/octet-stream")
            # A length is forwarded when the server gives one; without it the
            # HTTP/1.0 close marks the end, the same deal _proxy works under.
            upstream_len = upstream.headers.get("Content-Length")
            if upstream_len:
                self.send_header("Content-Length", upstream_len)
            self.end_headers()
            while True:
                chunk = upstream.read(8192)
                if not chunk:
                    break
                try:
                    self.wfile.write(chunk)
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError):
                    return

    def _proxy(self) -> None:
        path = self.path  # keep query string
        if not path.startswith("/v1"):
            self.send_error(404, "Not Found")
            return

        # The only fork in the road. Everything past this point is the original
        # Hermes proxy, unchanged — if the backend is hermes, this line is the
        # entire cost of the feature.
        active = get_backend()
        if active == "claude" and path.split("?", 1)[0] == "/v1/chat/completions":
            self._claude_completions()
            return
        if active == "direct":
            self._direct()
            return

        # The hermes half of the same idea: the agent that answers has to be
        # running, and on the first message of a cold boot it is not.
        ensure_upstream()

        length = int(self.headers.get("Content-Length", "0") or "0")
        body = self.rfile.read(length) if length > 0 else None
        url = f"{UPSTREAM}{path}"

        headers = {
            "Content-Type": self.headers.get("Content-Type", "application/json"),
            "Accept": self.headers.get("Accept", "*/*"),
        }
        # Prefer browser-supplied key; else inject local API_SERVER_KEY
        auth = self.headers.get("Authorization", "").strip()
        if auth:
            headers["Authorization"] = auth
        elif API_KEY:
            headers["Authorization"] = f"Bearer {API_KEY}"

        session = self.headers.get("X-Hermes-Session-Id", "").strip()
        if session:
            headers["X-Hermes-Session-Id"] = session

        req = urllib.request.Request(url, data=body, headers=headers, method=self.command)
        try:
            resp = urllib.request.urlopen(req, timeout=600)

            # Stream the response body through to the browser chunk-by-chunk
            # so the browser's fetch() reader sees incremental SSE data.
            self.send_response(resp.status)
            skip = {
                "transfer-encoding",
                "connection",
                "content-encoding",
                "content-length",
            }
            for k, v in resp.headers.items():
                if k.lower() in skip:
                    continue
                self.send_header(k, v)
            self.send_header("Cache-Control", "no-store")
            self.end_headers()

            while True:
                chunk = resp.read(4096)
                if not chunk:
                    break
                try:
                    self.wfile.write(chunk)
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError):
                    break
        except urllib.error.HTTPError as e:
            err_body = e.read() if hasattr(e, "read") else b""
            self.send_response(e.code)
            self.send_header("Content-Type", e.headers.get("Content-Type", "application/json"))
            self.send_header("Content-Length", str(len(err_body)))
            self.end_headers()
            if err_body:
                self.wfile.write(err_body)
        except Exception as e:  # noqa: BLE001
            payload = json.dumps(
                {
                    "error": {
                        "message": f"Proxy failed reaching {UPSTREAM}: {e}",
                        "type": "proxy_error",
                    }
                }
            ).encode("utf-8")
            self.send_response(502)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)


def probe_upstream() -> tuple[bool, str]:
    # On the BYOK backend there is no Hermes to probe, and reporting it down
    # would put the page into its "not linked" state while the provider answers
    # perfectly well. What "healthy" means here is that a provider is configured.
    if get_backend() == "direct":
        cfg = direct_backend.CONFIG
        if not cfg.ready:
            return False, "no provider configured"
        return True, f"{cfg.kind} — {cfg.base}"
    if not API_KEY:
        return False, "API_SERVER_KEY missing in environment or ~/.hermes/.env"
    req = urllib.request.Request(
        f"{UPSTREAM}/v1/models",
        headers={"Authorization": f"Bearer {API_KEY}"},
    )
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            data = json.loads(resp.read().decode("utf-8", "replace"))
            models = [m.get("id") for m in data.get("data", [])]
            return True, f"models={models}"
    except Exception as e:  # noqa: BLE001
        return False, str(e)


def watch_parent() -> None:
    """Exit when the process that spawned us does.

    The macOS widget runs this server as a child. On a clean quit it terminates
    us; on a crash nothing would, and an orphan would sit on a port holding a
    Hermes API key until the machine rebooted. Opt-in via the env var so a
    server started by hand from a shell is unaffected.
    """
    raw = os.environ.get("HERMES_SKIN_PARENT_PID", "").strip()
    if not raw.isdigit():
        return
    parent = int(raw)

    def loop() -> None:
        while True:
            time.sleep(2)
            try:
                os.kill(parent, 0)  # signal 0 only checks for existence
            except ProcessLookupError:
                os._exit(0)
            except OSError:
                pass  # alive, just not ours to signal

    threading.Thread(target=loop, daemon=True).start()


def main() -> int:
    watch_parent()

    # The widget quits us with SIGTERM, whose default handler exits without
    # unwinding — so the `finally` below never ran and the CLI child was left
    # holding the working directory. Raise it into KeyboardInterrupt's path
    # instead, which serve_forever() already unwinds cleanly.
    def _terminate(_signum, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, _terminate)

    if not API_KEY:
        print("WARNING: No API_SERVER_KEY found — proxy cannot authenticate to Hermes.", file=sys.stderr)
        print("Set API_SERVER_KEY in ~/.hermes/.env or the environment.", file=sys.stderr)

    print(f"Backend: {get_backend()}" + (f"  (cwd {CLAUDE_CWD}, {CLAUDE_PERMISSION_MODE})"
                                         if get_backend() == "claude" else ""))
    ok, detail = probe_upstream()
    print(f"Hermes upstream: {UPSTREAM}  ({'OK' if ok else 'UNREACHABLE'} — {detail})")
    print(f"Context length default: {CONTEXT_LENGTH}")
    print(f"Active profile: {ACTIVE_PROFILE}")

    # Reuse port quickly after restart
    ThreadingHTTPServer.allow_reuse_address = True
    try:
        httpd = ThreadingHTTPServer((HOST, PORT), SkinHandler)
    except OSError as e:
        print(f"Failed to bind {HOST}:{PORT}: {e}", file=sys.stderr)
        return 1

    print(f"Vera Agent → http://{HOST}:{PORT}/")
    print("Ctrl+C to stop")
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nStopping…")
    finally:
        # The CLI is a child process; leaving it running would orphan a session
        # holding this working directory. Harmless no-op on the hermes backend.
        stop_claude()
        stop_gateway()
        httpd.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
