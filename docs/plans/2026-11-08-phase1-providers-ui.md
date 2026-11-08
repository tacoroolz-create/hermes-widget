# Phase 1 — Provider Switching + Settings UI Implementation Plan

> **For Hermes:** Use subagent-driven-development skill to implement this plan task-by-task.

**Goal:** Replace the generic endpoint/key/model juggling with first-class provider presets (OpenRouter, Ollama Cloud, xAI/Grok, local Ollama, OpenAI-compatible, Anthropic), remembered per-provider credentials, live model dropdowns per provider, a quick provider/model switcher in the chat header, and a consolidated voice section in the settings panel.

**Architecture:** The proxy (`serve.py` + `direct_backend.py`) becomes the single source of truth: a provider catalog, one config slot *per provider* (not just one global slot), and a small keyring file for web-only users (native macOS users keep Keychain — written through as today). The web settings panel is rebuilt around provider cards with live status; the Swift app gains the three new provider kinds and a shared provider list from `/api/providers` so the two surfaces never drift.

**Tech Stack:** Python 3 stdlib only (`serve.py`, `direct_backend.py`), vanilla JS/CSS/HTML (`app.js`, `index.html`, `style.css`), Swift (AppKit) for the widget shell. No new dependencies.

**Key context for implementers** (from the 2026-11-08 gap analysis, all verified):
- `direct_backend.py:33` `KINDS = ("openai","ollama","anthropic")`; `:37-41` `DEFAULT_BASE`; `:49-88` `Config` holds exactly ONE mutable config (kind/base/key/model).
- `serve.py` routes: `/api/direct` GET/POST at :883 and :996-1022; `/api/direct/models` at :892; `/api/skin-config` at :821; proxy of `/v1/chat/completions` in `_direct()` at :1177.
- Web config: `index.html:109-159` config panel inputs `cfg-*`; settings in `localStorage["hermes-cfg"]`; model dropdown hydration `app.js:1607-1625`; save flow writes endpoint/key/model via POST `/api/direct` when backend is `direct`.
- Swift: `Widget/Sources/DirectProvider.swift:18-27` `kinds` array (3 generic kinds), `:36-125` presets/slots in UserDefaults + Keychain; `Widget/Sources/Onboarding.swift` first-run window; `main.swift:742-748,1854-1860` preset menu wiring.
- Tests are plain `python3 test_*.py` scripts run from repo root (no pytest). Style: doc-comments that explain *why*, not what; no new dependencies, ever.
- The widget loads the SAME `index.html`/`app.js` (`?widget=1`), so the web settings redesign lands in both.

**Non-goals (later phases, do NOT build):** check-in cadence, Spotify Web Playback SDK, image/music generation, price caps, avatar work.

---

## Task 1: Provider catalog in `direct_backend.py`

**Objective:** One declarative catalog of named providers, each mapped to a wire `kind` plus everything the UI needs to render a card (label, base URL, needsKey, key URL, default model, context default).

**Files:**
- Modify: `direct_backend.py` (after `DEFAULT_BASE`, ~line 42)
- Test: `test_direct_backend.py` (append)

**Step 1: Write failing test**

```python
def test_provider_catalog():
    import direct_backend as db
    cat = db.provider_catalog()
    ids = [p["id"] for p in cat]
    assert ids == ["openrouter", "ollama-cloud", "xai",
                   "ollama", "openai", "anthropic"], ids
    by_id = {p["id"]: p for p in cat}
    assert by_id["openrouter"]["kind"] == "openai"
    assert by_id["openrouter"]["base"] == "https://openrouter.ai/api/v1"
    assert by_id["openrouter"]["needsKey"] is True
    assert "openrouter.ai/keys" in by_id["openrouter"]["keyURL"]
    assert by_id["ollama-cloud"]["kind"] == "openai"   # cloud speaks the OpenAI wire, needs a key
    assert by_id["ollama-cloud"]["base"] == "https://ollama.com/v1"
    assert by_id["ollama-cloud"]["needsKey"] is True
    assert by_id["xai"]["base"] == "https://api.x.ai/v1"
    assert by_id["xai"]["modelsPath"] == "/models"
    assert by_id["ollama"]["needsKey"] is False        # local, keyless
    assert by_id["openai"]["base"] == ""               # generic: user supplies base
    # Nothing secret is ever in the catalog
    for p in cat:
        assert "key" not in p and "Authorization" not in str(p)
```

**Step 2: Run test to verify failure**

Run: `python3 -c "import test_direct_backend as t; t.test_provider_catalog()"`
Expected: `AttributeError: module 'direct_backend' has no attribute 'provider_catalog'`

**Step 3: Write minimal implementation**

```python
# Named providers. `kind` is the wire format above; everything else is what a
# settings panel needs to draw the card without asking the user anything but
# the key. Ollama Cloud rides the "openai" kind: its /v1 is
# OpenAI-compatible and, unlike local Ollama, it is nothing without a key.
PROVIDERS = [
    {"id": "openrouter", "label": "OpenRouter", "kind": "openai",
     "base": "https://openrouter.ai/api/v1", "needsKey": True,
     "keyURL": "https://openrouter.ai/keys", "modelsPath": "/models",
     "defaultModel": "deepseek/deepseek-chat-v3.1", "contextDefault": 131072},
    {"id": "ollama-cloud", "label": "Ollama Cloud", "kind": "openai",
     "base": "https://ollama.com/v1", "needsKey": True,
     "keyURL": "https://ollama.com/settings/keys", "modelsPath": "/models",
     "defaultModel": "gpt-oss:120b-cloud", "contextDefault": 131072},
    {"id": "xai", "label": "xAI (Grok)", "kind": "openai",
     "base": "https://api.x.ai/v1", "needsKey": True,
     "keyURL": "https://console.x.ai/", "modelsPath": "/models",
     "defaultModel": "grok-4-fast", "contextDefault": 131072},
    {"id": "ollama", "label": "Ollama (on this Mac)", "kind": "ollama",
     "base": "http://127.0.0.1:11434/v1", "needsKey": False,
     "keyURL": "", "modelsPath": "/models",
     "defaultModel": "", "contextDefault": 131072},
    {"id": "openai", "label": "OpenAI-compatible (custom)", "kind": "openai",
     "base": "", "needsKey": True,
     "keyURL": "https://platform.openai.com/api-keys", "modelsPath": "/models",
     "defaultModel": "", "contextDefault": 131072},
    {"id": "anthropic", "label": "Anthropic (Claude)", "kind": "anthropic",
     "base": "https://api.anthropic.com", "needsKey": True,
     "keyURL": "https://console.anthropic.com/settings/keys", "modelsPath": "",
     "defaultModel": "", "contextDefault": 200000},
]

def provider_catalog() -> list:
    """Copy of PROVIDERS. A list, not a dict, so the UI order is stable."""
    return [dict(p) for p in PROVIDERS]

def provider(pid: str) -> "dict | None":
    return next((dict(p) for p in PROVIDERS if p["id"] == pid), None)
```

**Step 4: Run test to verify pass**

Run: `python3 -c "import test_direct_backend as t; t.test_provider_catalog()"` and `python3 test_direct_backend.py`
Expected: new test passes; all pre-existing tests still pass.

**Step 5: Commit**

`git add direct_backend.py test_direct_backend.py && git commit -m "feat(direct): provider catalog for OpenRouter, Ollama Cloud, xAI"`

---

## Task 2: Per-provider config slots in `direct_backend.py`

**Objective:** Replace the one-global-slot `Config` with per-provider slots plus an `active` pointer, so switching providers never destroys another provider's settings. Keep the old single-slot behavior as the migration default.

**Files:**
- Modify: `direct_backend.py` (class `Config`, lines 49-88)
- Test: `test_direct_backend.py`

**Step 1: Write failing test**

```python
def test_provider_slots():
    import direct_backend as db
    c = db.Config()
    # Set up two providers independently
    c.update(provider="openrouter", key="k-or", model="deepseek/deepseek-chat-v3.1")
    c.update(provider="xai", key="k-xai", model="grok-4-fast")
    assert c.active_provider == "xai"          # update activates that provider
    snap = c.snapshot()
    assert snap["provider"] == "xai" and snap["model"] == "grok-4-fast"
    assert snap["base"] == "https://api.x.ai/v1"   # base came from the catalog
    # Switch back without resending anything
    c.update(provider="openrouter")
    snap = c.snapshot()
    assert snap["provider"] == "openrouter"
    assert snap["model"] == "deepseek/deepseek-chat-v3.1"
    assert snap["hasKey"] is True
    # Per-provider list shows both, keys never leave the class
    lst = c.providers_state()
    orr = next(p for p in lst if p["id"] == "openrouter")
    assert orr["hasKey"] is True and "key" not in orr
    # Kind/base overrides still work for the generic slot
    c.update(provider="openai", base="https://example.com/v1", key="k", model="m")
    assert c.snapshot()["base"] == "https://example.com/v1"
    # Backwards compat: old callers using kind/base/key/model with no provider
    c2 = db.Config()
    c2.update(kind="openai", base="https://x/v1", key="k", model="m")
    assert c2.snapshot()["provider"] == "openai" and c2.ready
```

**Step 2:** Run, verify `AttributeError`/`AssertionError` failure.

**Step 3: Implementation sketch** (complete the details; keep the existing class shape and thread-safety)

```python
class Config:
    """Live BYOK settings, one slot per catalog provider plus an `active`
    pointer. Backwards compatible: callers that send kind/base/key/model with
    no provider land in the generic slot for that kind (openai -> "openai",
    ollama -> "ollama", anthropic -> "anthropic"), which is the catalog id of
    the matching first-class provider, so old settings survive unchanged."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._slots: dict = {}          # pid -> {"kind","base","key","model"}
        self.active_provider = "openai"

    def _slot_pid(self, provider, kind):
        if provider and provider(provider) is not None:
            return provider
        if provider:  # unknown provider id: keep it anyway (custom)
            return provider
        return kind if kind in KINDS else self.active_provider

    def update(self, provider=None, kind=None, base=None, key=None, model=None):
        with self._lock:
            pid = self._slot_pid(provider, kind)
            slot = self._slots.setdefault(pid, self._default_slot(pid))
            if kind in KINDS:
                slot["kind"] = kind
                cat = provider(pid)
                if base is None and cat:
                    slot["base"] = cat["base"]
                elif base is None and DEFAULT_BASE.get(kind):
                    slot["base"] = DEFAULT_BASE[kind]
            if base is not None:
                slot["base"] = base.strip().rstrip("/")
            if key is not None:
                slot["key"] = key.strip()
            if model is not None:
                slot["model"] = model.strip()
            self.active_provider = pid
            return self.snapshot()

    def _default_slot(self, pid):
        cat = provider(pid) or {}
        return {"kind": cat.get("kind", "openai"),
                "base": cat.get("base", ""), "key": "",
                "model": cat.get("defaultModel", "")}

    def snapshot(self): ...   # active slot + provider + hasKey; old field names kept
    def providers_state(self): ...  # per-pid {id, label, base, model, hasKey, active} merged with catalog
```

Wire-shape functions that read `CONFIG.kind/base/key/model` become properties delegating to the active slot — same names, existing callers untouched.

**Step 4:** `python3 -c "import test_direct_backend as t; t.test_provider_slots()"` → PASS; `python3 test_direct_backend.py` and `python3 test_serve.py` → all pass.

**Step 5:** Commit: `feat(direct): per-provider config slots with active pointer`

---

## Task 3: Server-side keyring for web users (`keyring.py`)

**Objective:** Web-only users (no Swift app) get per-provider key persistence without pasting per session. macOS widget keys remain in Keychain — this file is a fallback mirror, written 0600, never served, never logged.

**Files:**
- Create: `keyring.py`
- Test: `test_keyring.py`

**Step 1: Failing test** (`test_keyring.py`, standalone `python3 test_keyring.py` like the others)

```python
import json, os, stat, tempfile, importlib
import keyring_store as _ if False else None  # placeholder; real import below

def test_roundtrip_and_perms():
    import keyring_file as kr   # module name: keyring_file.py (avoid clashing with pip 'keyring')
    d = tempfile.mkdtemp()
    path = os.path.join(d, "keys.json")
    s = kr.KeyStore(path)
    s.set("openrouter", "sk-or-123")
    assert s.get("openrouter") == "sk-or-123"
    assert mode := (stat.S_IMODE(os.stat(path).st_mode)) == 0o600
    # survives reload
    s2 = kr.KeyStore(path)
    assert s2.get("openrouter") == "sk-or-123"
    s2.delete("openrouter")
    assert s2.get("openrouter") == ""
    # corrupt file -> empty, never raises
    with open(path, "w") as f: f.write("{not json")
    assert kr.KeyStore(path).get("openrouter") == ""
```

(Finalize module name `keyring_file.py`; the placeholder line above must be removed.)

**Step 3: Implementation**

```python
"""Fallback key store for web-only users.

~/Library/Application Support is not portable and ~/.hermes is someone else's
house, so keys live at <serve.py dir>/.data/keys.json, chmod 600. The macOS
widget keeps its keys in the real Keychain and pushes them through /api/direct;
this file only ever sees keys typed into the *web* panel. It is excluded from
the static server root decisions in serve.py translate_path below.
"""
import json, os, threading

class KeyStore:
    def __init__(self, path: str) -> None:
        self.path = path
        self._lock = threading.Lock()
        self._keys = {}
        try:
            with open(path) as f:
                data = json.load(f)
            self._keys = {k: v for k, v in data.items() if isinstance(v, str)}
        except Exception:
            self._keys = {}          # missing OR corrupt: start empty

    def _flush(self) -> None:
        os.makedirs(os.path.dirname(self.path), exist_ok=True)
        tmp = self.path + ".tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(self._keys, f)
        os.replace(tmp, self.path)
        os.chmod(self.path, 0o600)

    def set(self, pid, key): ...
    def get(self, pid) -> str: ...
    def delete(self, pid): ...
    def has(self, pid) -> bool: ...
```

**Step 4-5:** green tests; commit `feat: keyring_file.py fallback key store for web users`.

---

## Task 4: `/api/providers` + upgraded `/api/direct` + `/api/voices` in `serve.py`

**Objective:** Endpoints the new UI needs.

**Files:**
- Modify: `serve.py` (do_GET ~:815-905, do_POST ~:957-1036)
- Test: extend `test_serve.py`

**Specs (each gets its own failing-test → implement → green → commit cycle):**

1. `GET /api/providers` → `{providers: provider_catalog(), state: CONFIG.providers_state()}` — merged, so the UI sees label/baseURL/needsKey **and** hasKey/model/active in one response. No keys ever in the payload.
2. `POST /api/direct` accepts the new `provider` field (Task 2 semantics). When a `key` arrives:
   - if the request came from the widget bridge header (`X-Vera-Keychain: 1` — add this header in the Swift `DirectProvider.push`), store only in memory (Keychain is the truth);
   - otherwise also persist to `keyring_file` so browser users survive restarts.
   On startup, `serve.py` seeds `CONFIG` slots from the keyring (keys only; labels/models come from the catalog / a tiny `.data/direct-state.json` that also remembers per-provider model + which provider was active).
3. `GET /api/direct/models?provider=<pid>` → fetch `base + modelsPath` for *that* provider using its stored key (not just the active one). 60s cache per provider. Errors surface as `{error: ...}` with the provider's raw message — never the key.
4. `GET /api/voices` → aggregate `{voices: [...]}`: entries `{id, label, engine}` where engine is `kokoro` / `voicebox` / `system`. Kokoro/voicebox entries come from probing the speech-server base URLs recorded in `.data/endpoints.json` (new tiny file, same pattern as keys.json — the Swift Endpoints window already manages launch commands; Phase 1 only needs the two URL fields mirrored there). System voices are browser/native-side; the API reports `{engine: "system", voices: "client"}` as a sentinel so the UI knows to enumerate locally.

**Verification:** `python3 test_serve.py` all green; manual smoke:
```
python3 serve.py &  # with HERMES_API_URL unreachable OK
curl -s localhost:8766/api/providers | python3 -m json.tool | head -30
curl -s -X POST localhost:8766/api/direct -d '{"provider":"xai","key":"test","model":"grok-4-fast"}'
curl -s localhost:8766/api/direct   # active=xai, hasKey=true, key absent
```

---

## Task 5: Settings panel markup rebuild (`index.html`)

**Objective:** Replace the raw endpoint/key/model fields with a provider-driven panel. Old `cfg-*` ids stay in the DOM (hidden advanced section) so the documented automation hooks in README.md:191-200 keep working — the new UI drives the same `hermes-cfg` keys.

**Files:**
- Modify: `index.html` (~lines 100-160, the CONFIGURATION panel body)

**New panel structure (PS1 styling hooks, classes only — CSS is Task 7):**

```html
<section id="cfg-providers">
  <h3>PROVIDER</h3>
  <div id="provider-cards" role="listbox" aria-label="LLM provider"></div>
  <!-- JS renders one .provider-card per /api/providers entry:
       name, status dot (grey=needs key, yellow=key set unverified, green=linked),
       "GET KEY ↗" link when needsKey, per-card key field shown only for the
       selected card, TEST button probing exactly what's typed. -->
</section>
<section id="cfg-model-row">
  <label for="cfg-model-select">MODEL</label>
  <select id="cfg-model-select" class="cfg-select"></select>   <!-- hydrated per selected provider -->
  <input type="text" id="cfg-model" placeholder="or type a model id">  <!-- kept: text wins -->
</section>
<section id="cfg-voice">
  <h3>VOICE</h3>
  <label for="cfg-voice-engine">ENGINE</label>
  <select id="cfg-voice-engine">
    <option value="system">System voices (free)</option>
    <option value="kokoro">Kokoro speech server</option>
    <option value="voicebox">Voicebox</option>
  </select>
  <label for="cfg-voice-id">VOICE</label>
  <select id="cfg-voice-id"></select>
  <button type="button" id="cfg-voice-test">PREVIEW</button>
</section>
<details id="cfg-advanced">
  <summary>ADVANCED (endpoint, context, system prompt, limits)</summary>
  <!-- the existing cfg-endpoint/cfg-key/cfg-context/cfg-system/cfg-maxtokens/
       cfg-activity/cfg-timestamps fields move here, unchanged -->
</details>
```

**Acceptance:** `grep -c 'cfg-' index.html` unchanged-or-greater; every old id still present in the DOM (`python3 - <<'EOF' ... EOF` check script in the task, asserting each documented id from README.md:192-193 exists).

Commit: `feat(ui): provider-driven settings panel structure`.

---

## Task 6: Settings logic in `app.js` — provider state, hydration, preview

**Objective:** Wire the new panel.

**Files:**
- Modify: `app.js` (config load/save/test: ~:957-962, :1607-1625; add a `providers.js`-sized block inside app.js — repo has no build step, no new files)

**Specs (TDD with `node test_commands.js`-style lightweight checks where pure functions emerge; the rest verified by the manual smoke below):**

1. `async function loadProviders()` — GET `/api/providers`, render cards. Selecting a card:
   - sets `endpoint`/`kind` in the in-memory cfg from the catalog entry,
   - shows the key field if `needsKey && !hasKey`, hides it otherwise (a "change key" link reveals it),
   - fires `hydrateModels(provider)`;
2. `hydrateModels(pid)` — GET `/api/direct/models?provider=pid`, fill `cfg-model-select`, select the provider's remembered model;
3. Provider + model + engine + voice persist to `localStorage["hermes-cfg"]` under the SAME keys as today plus `provider`, `voiceEngine`, `voiceId`; SAVE posts `{provider, key?, model}` to `/api/direct` when the backend is `direct` — Hermes/Claude backends untouched by this panel (provider section hidden when backend ≠ direct);
4. Voice PREVIEW: engine `system` → browser `speechSynthesis` (widget=1: route to AVSpeech via existing bridge if present); `kokoro`/`voicebox` → serve.py gains `POST /v1/audio/speech` *proxy* to the configured speech server (OpenAI-shaped), returning audio bytes — this doubles as Phase 2's spoken-checkin path for the web UI. Add `_speech_proxy()` in serve.py with a short timeout and pass-through of server errors.
5. On panel open: if the active provider's key is missing, auto-expand that card's key field and focus it. Ask once, remember; never nag.

**Manual verification (required in implementer's report):** `python3 serve.py`, open `http://127.0.0.1:8766/?widget=0`, screenshot-free checklist: select xAI → key field appears; type bogus key → TEST reports the provider's own error; select local Ollama → no key field, models list fills (or clean error if Ollama is off); reload → selections remembered.

Commit: `feat(ui): provider switching logic + voice preview`.

---

## Task 7: Panel + switcher styling (`style.css`)

**Objective:** PS1-consistent look for the new panel and header switcher. Follow the existing custom-property palette and the beveled-border idiom already in style.css; no new fonts, no new colors outside the palette.

**Files:** Modify `style.css` (append a `/* provider cards + quick switcher */` section).

Specifics: `.provider-card` grid (2 columns on wide panel, 1 on the widget's narrow width); status dot = 8px square with `image-rendering: pixelated` shadow; selected card gets the same inset treatment the active menu item uses. Verify widget width: `grep -n 'widget' style.css | head` to find the narrow-layout breakpoint and keep cards single-column there.

Commit: `feat(ui): PS1 styling for provider cards and switcher`.

---

## Task 8: Header quick switcher (`index.html` + `app.js`)

**Objective:** One-click provider/model switching without opening the panel — the headline jank-killer.

**Files:** Modify `index.html` (header row, ~:47-50 — between CLR and CFG), `app.js`.

**Spec:** A `<button id="quick-switch">` showing `provider · model` (truncated to 24 chars), opening a dropdown listing:
- one row per provider with `hasKey || !needsKey` (greyed out otherwise, tooltip "needs a key — open CFG"),
- expandable model list per provider (from the Task 4 cache),
- footer row "⚙ Settings…" opening the panel.
Selecting a row: POST `/api/direct {provider, model}`, update the header, toast via the existing status mechanism. Disabled entirely when `backend ≠ direct` (Hermes/Claude keep /backend /model).

**Acceptance:** switching xAI↔OpenRouter from the header takes ≤2 clicks and 0 keystrokes; conversation history persists (it already does per-backend — verify no regression).

Commit: `feat(ui): header quick provider/model switcher`.

---

## Task 9: Swift — new provider kinds + shared catalog

**Objective:** The native app stops duplicating the catalog.

**Files:**
- Modify: `Widget/Sources/DirectProvider.swift` (:18-27 `kinds`, :146-180 push)
- Modify: `Widget/Sources/Onboarding.swift` (provider list source)
- Test: extend `Widget/Tests/main.swift` with a decode test for the catalog JSON.

**Specs:**
1. Add `openrouter`, `ollama-cloud`, `xai` `Kind` entries (labels/placeholders/keyURLs from Task 1's catalog — same strings).
2. `DirectProvider` gains `static func syncCatalog()` — GET `/api/providers`, decode into `Kind`s, cache in UserDefaults JSON; `kinds` returns `cached ?? builtin` so offline use never breaks.
3. Onboarding and the preset menu list from the same `kinds` — no second list anywhere.
4. `DirectProvider.push` sets the `X-Vera-Keychain: 1` header from Task 4.2.

**Build + test:** `./build.sh` compiles; `swift Widget/Tests/main.swift`-equivalent per build.sh's existing test hook; manual: `./build.sh run` → first-run window shows the new providers.

Commit: `feat(widget): first-class OpenRouter/Ollama Cloud/xAI providers, shared catalog`.

---

## Task 10: Migration + docs + full suite

**Objective:** Nobody's existing settings break; the docs tell the truth.

**Steps:**
1. Migration test: simulate a pre-Phase-1 `direct-state` (kind=openai, base=openrouter URL, key, model) → after startup, snapshot shows provider `openrouter`, same model, key present (Task 2's kind→slot mapping covers this; write the test).
2. Update `README.md` (config table, screenshot-list section, troubleshooting row: "provider card grey → needs key"), `WIDGET.md` if the menu shape changed, `CHANGELOG.md` dated entry.
3. Run the whole battery: `python3 test_serve.py && python3 test_direct_backend.py && python3 test_keyring.py && python3 test_idle_strip.py && python3 test_user_characters.py && python3 test_build_char.py` (build_char/idle/characters tests must be untouched-green — this phase touches no sprites) plus `node test_commands.js` if node is present, and `./build.sh` final compile.
4. Final commit: `feat: Phase 1 — first-class providers, quick switcher, unified settings`.

---

**Done-when checklist (all verified by real command output before "done"):**
- [ ] All python test scripts green, Swift builds clean
- [ ] `curl` smoke of Task 4 endpoints shows no keys in any payload
- [ ] Header switcher changes provider with zero typing
- [ ] Voice preview speaks from the settings panel (kokoro or system)
- [ ] A pre-Phase-1 settings blob loads unchanged (migration test)
