"""Bring-your-own-key: talk to a model provider directly, with no Hermes.

Kept out of serve.py for the same reason claude_backend.py is — the Hermes path
is the default and must not change shape because this exists. serve.py imports
`CONFIG`, `translate_request` and `AnthropicStream`; delete this file and the
Hermes proxy still runs.

Three kinds of provider, and only one of them needs real work:

  openai     Anything speaking OpenAI's /v1/chat/completions — OpenAI itself,
             OpenRouter, Groq, Together, LM Studio, vLLM. The page already
             speaks this, so the proxy is a pass-through with a key attached.
  ollama     The same wire format on 127.0.0.1:11434/v1, with no key at all.
             Separate from `openai` only so it can be auto-detected and so the
             model list can come from /api/tags.
  anthropic  A different wire format in both directions. Everything below the
             fold is that translation, and nothing else in the file is
             complicated.

The wire shapes here are from Anthropic's published streaming format: an
SSE stream of `message_start`, `content_block_start`,
`content_block_delta` (with a `text_delta`), `content_block_stop`,
`message_delta`, `message_stop`.
"""

from __future__ import annotations

import json
import socket
import threading
import urllib.error
import urllib.request

KINDS = ("openai", "ollama", "anthropic")

# Where each kind lives when the user does not say. OpenAI-compatible providers
# vary too much to guess, so that one is deliberately blank.
DEFAULT_BASE = {
    "openai": "",
    "ollama": "http://127.0.0.1:11434/v1",
    "anthropic": "https://api.anthropic.com",
}

# Named providers, so the settings page can show cards instead of a bare
# kind/base/key form. `kind` is still the wire format — the only thing the
# proxy below understands. Ollama Cloud rides the "openai" kind because its
# /v1 speaks OpenAI's dialect and, unlike Ollama on this Mac, it wants a key.
# The extra fields are display and default hints for the UI; keyURL is where
# a user gets a key, not an endpoint we ever call.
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
    """The whole catalog, copied. Callers get their own dicts so a tweak in
    a settings handler can't poison the module-level list for the next one."""
    return [dict(p) for p in PROVIDERS]


def provider(pid: str) -> dict | None:
    """One catalog entry by id, copied — or None when the id isn't known."""
    for p in PROVIDERS:
        if p["id"] == pid:
            return dict(p)
    return None


# Anthropic's Messages API requires max_tokens. The page sends 0 for "no limit",
# which is not a thing Anthropic accepts, so a number has to come from somewhere.
ANTHROPIC_DEFAULT_MAX_TOKENS = 8192
ANTHROPIC_VERSION = "2023-06-01"


# update() takes an argument named `provider`, which would shadow the catalog
# lookup above for the whole method body. Aliased here so Config can still
# reach it without importing the module back into itself.
_catalog_entry = provider


class Config:
    """The live BYOK settings: one slot per provider id, plus an active pointer.

    A single mutable config meant switching from OpenRouter to Grok and back
    destroyed the OpenRouter key and model choice, and since the settings pane
    deliberately never shows the key again it could not even send it back. Each
    provider id now keeps its own {"kind", "base", "key", "model"}; switching
    providers only moves `active_provider`, so nothing else is lost.

    Mutable at runtime — the widget's onboarding and settings both POST to
    /api/direct rather than restarting the proxy.

    The pre-catalog call shape `update(kind="ollama", ...)` still works: a
    `kind` that names a catalog provider lands in that provider's slot, which
    is also why the catalog bothers to carry an "openai" id for the generic
    OpenAI-compatible endpoint the old config implicitly was.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._slots: dict[str, dict] = {}
        # The old config started as an unconfigured generic endpoint, so the
        # (lazily seeded, still empty) "openai" slot keeps that start.
        self.active_provider = "openai"

    def _slot_for(self, pid: str) -> dict:
        """The slot for a provider id, seeded the first time it is touched.

        Caller holds _lock. A catalog provider starts from the catalog entry —
        kind and base are facts about the wire, and defaultModel gives the
        model dropdown something sane before the user picks. An unknown id is
        a custom provider: it gets the unconfigured generic shape the old
        single config started with.
        """
        slot = self._slots.get(pid)
        if slot is None:
            entry = _catalog_entry(pid)
            slot = {
                "kind": entry["kind"] if entry else "openai",
                "base": entry["base"] if entry else "",
                "key": "",
                "model": entry["defaultModel"] if entry else "",
            }
            self._slots[pid] = slot
        return slot

    def update(self, provider=None, kind=None, base=None, key=None, model=None) -> dict:
        with self._lock:
            # Where the change lands: an explicit provider id wins, unknown ids
            # kept (custom providers); a legacy `kind` lands in the same-named
            # catalog slot; nothing at all means the current one.
            if provider is not None:
                pid = str(provider).strip()
                if not pid:
                    # An empty id is a caller bug, not a provider named "" —
                    # refuse it rather than filing config under nothing.
                    raise ValueError("provider id is empty")
            elif kind is not None and _catalog_entry(kind) is not None:
                pid = kind
            else:
                pid = self.active_provider
            slot = self._slot_for(pid)
            if kind in KINDS:
                slot["kind"] = kind
                # Switching kind re-points a base URL that belonged to the old
                # one — the legacy behavior, kept for legacy calls — but only
                # when the new kind has a non-empty default: the generic
                # "openai" entry has none, and resetting to "" would wipe a
                # custom base the user already set. An explicit `base` in the
                # same call still wins below.
                if base is None:
                    entry = _catalog_entry(kind)
                    if entry is not None:
                        default_base = entry["base"]
                    else:
                        default_base = DEFAULT_BASE.get(kind, "")
                    if default_base:
                        slot["base"] = default_base
            if base is not None:
                slot["base"] = base.strip().rstrip("/")
            if key is not None:
                slot["key"] = key.strip()
            if model is not None:
                slot["model"] = model.strip()
            self.active_provider = pid
        return self.snapshot()

    def snapshot(self) -> dict:
        with self._lock:
            slot = self._slot_for(self.active_provider)
            return {"kind": slot["kind"], "base": slot["base"],
                    "model": slot["model"], "hasKey": bool(slot["key"]),
                    "provider": self.active_provider}

    def request_snapshot(self) -> dict:
        """{"kind","base","key","model"} for the active slot, in one locked read.

        Unlike snapshot() this DOES carry the key — it is the assembly view for
        a request about to leave the machine, never sent to the page. One lock
        acquisition is the point: taking kind, base and key in separate locked
        reads lets a provider switch land mid-assembly and hand one provider's
        URL another provider's key.
        """
        with self._lock:
            slot = self._slot_for(self.active_provider)
            return {"kind": slot["kind"], "base": slot["base"],
                    "key": slot["key"], "model": slot["model"]}

    def slot_snapshot(self, pid: str) -> dict:
        """request_snapshot() for a named provider, not the active one.

        /api/direct/models?provider=… lists a provider the user has not
        switched to; its base and key come from its own slot, and reading a
        slot must not move the active pointer.
        """
        with self._lock:
            slot = self._slot_for(pid.strip())
            return {"kind": slot["kind"], "base": slot["base"],
                    "key": slot["key"], "model": slot["model"]}

    def providers_state(self) -> list:
        """One row per catalog provider, plus any custom slot, for the settings
        page's provider cards.

        `hasKey` and `active` are fair game; the key itself never crosses to
        the page, same rule as snapshot() and for the same reason.
        """
        with self._lock:
            rows = []
            for entry in provider_catalog():
                pid = entry["id"]
                slot = self._slots.get(pid)
                rows.append({
                    "id": pid,
                    "label": entry["label"],
                    "base": slot["base"] if slot else entry["base"],
                    "model": slot["model"] if slot else entry["defaultModel"],
                    "hasKey": bool(slot and slot["key"]),
                    "active": pid == self.active_provider,
                })
            catalog_ids = {p["id"] for p in PROVIDERS}
            for pid, slot in self._slots.items():
                if pid not in catalog_ids:
                    rows.append({
                        "id": pid,
                        "label": pid,  # custom providers have no catalog label
                        "base": slot["base"],
                        "model": slot["model"],
                        "hasKey": bool(slot["key"]),
                        "active": pid == self.active_provider,
                    })
            return rows

    # kind/base/key/model used to be plain attributes on the single config.
    # They are now read-views of the ACTIVE slot so every pre-slot reader
    # (target_url, headers_for, the translation layer, serve.py) works
    # unchanged. All writes still go through update().
    @property
    def kind(self) -> str:
        with self._lock:
            return self._slot_for(self.active_provider)["kind"]

    @property
    def base(self) -> str:
        with self._lock:
            return self._slot_for(self.active_provider)["base"]

    @property
    def key(self) -> str:
        with self._lock:
            return self._slot_for(self.active_provider)["key"]

    @property
    def model(self) -> str:
        with self._lock:
            return self._slot_for(self.active_provider)["model"]

    @property
    def ready(self) -> bool:
        with self._lock:
            # Ollama is the one kind that legitimately has no key.
            # Reads the slot directly rather than the properties above:
            # _lock is not reentrant, so a property calling a property hangs.
            slot = self._slot_for(self.active_provider)
            return bool(slot["base"]) and (
                bool(slot["key"]) or slot["kind"] == "ollama")


CONFIG = Config()


def _snap_of(cfg) -> dict:
    """The request fields, however the caller is holding them.

    A Config is read under one lock — request_snapshot() exists because taking
    kind, base and key in separate locked reads lets a provider switch land
    mid-assembly. A plain dict (the snapshot serve.py already took for the
    request) passes straight through.
    """
    if isinstance(cfg, Config):
        return cfg.request_snapshot()
    return dict(cfg)


def target_url(cfg, path: str) -> str:
    """Where a /v1/... request from the page actually goes.

    Anthropic does not have a /v1/chat/completions, so the path is rewritten
    rather than appended; everything else keeps the path it arrived with.
    """
    snap = _snap_of(cfg)
    base = snap["base"].rstrip("/")
    if snap["kind"] == "anthropic":
        return f"{base}/v1/messages"
    # The base URL is expected to already end in /v1 ("https://api.openai.com/v1"),
    # which is how every provider documents it, so the /v1 the page sends would
    # double it up.
    if base.endswith("/v1") and path.startswith("/v1"):
        path = path[3:]
    return f"{base}{path}"


def headers_for(cfg, content_type: str = "application/json") -> dict:
    snap = _snap_of(cfg)
    h = {"Content-Type": content_type, "Accept": "*/*"}
    if snap["kind"] == "anthropic":
        # Anthropic authenticates with x-api-key, not a bearer token, and
        # refuses any request that does not pin an API version.
        if snap["key"]:
            h["x-api-key"] = snap["key"]
        h["anthropic-version"] = ANTHROPIC_VERSION
    elif snap["key"]:
        h["Authorization"] = f"Bearer {snap['key']}"
    return h


# ── OpenAI request → Anthropic request ────────────────────────────────────────


def translate_request(body: bytes, cfg) -> bytes:
    """Rewrite the page's OpenAI request body for the configured provider.

    For openai/ollama this only pins the model the user chose. For anthropic it
    is a real translation.
    """
    snap = _snap_of(cfg)
    try:
        payload = json.loads(body or b"{}")
    except ValueError:
        return body

    if snap["model"]:
        payload["model"] = snap["model"]
    if snap["kind"] != "anthropic":
        # max_tokens: 0 means "no limit" to the page and is a validation error
        # to most providers. Drop it rather than send it.
        if payload.get("max_tokens") in (0, None):
            payload.pop("max_tokens", None)
        return json.dumps(payload).encode("utf-8")

    return json.dumps(_to_anthropic(payload)).encode("utf-8")


def _to_anthropic(payload: dict) -> dict:
    """OpenAI chat-completions → Anthropic messages.

    Only the fields the page actually sends. Tool calling is not translated:
    the page's tool-activity bar is fed by the Hermes and Claude Code backends,
    which have their own paths, and a half-translated tool schema would fail at
    the provider rather than here.
    """
    system_parts: list[str] = []
    messages: list[dict] = []
    for msg in payload.get("messages") or []:
        role = msg.get("role")
        content = msg.get("content")
        if isinstance(content, list):
            # Already in block form — keep the text blocks, drop the rest.
            content = "".join(
                b.get("text", "") for b in content if isinstance(b, dict)
            )
        content = content or ""
        if role == "system":
            # Anthropic carries the system prompt beside the messages, not in
            # them. Several are concatenated rather than dropped.
            system_parts.append(content)
            continue
        if role not in ("user", "assistant"):
            continue
        # Anthropic rejects two messages of the same role in a row. The page can
        # produce that after a retry, so adjacent same-role turns are merged.
        if messages and messages[-1]["role"] == role:
            messages[-1]["content"] += "\n\n" + content
        else:
            messages.append({"role": role, "content": content})

    # A conversation must start with a user turn.
    while messages and messages[0]["role"] != "user":
        messages.pop(0)

    out = {
        "model": payload.get("model") or "",
        "messages": messages,
        "max_tokens": int(payload.get("max_tokens") or 0) or ANTHROPIC_DEFAULT_MAX_TOKENS,
        "stream": bool(payload.get("stream")),
    }
    if system_parts:
        out["system"] = "\n\n".join(p for p in system_parts if p)
    if payload.get("temperature") is not None:
        out["temperature"] = payload["temperature"]
    return out


# ── Anthropic SSE → OpenAI SSE ────────────────────────────────────────────────


class AnthropicStream:
    """Feed it Anthropic SSE bytes, get OpenAI SSE bytes out.

    Stateful because Anthropic splits `event:` and `data:` across two lines and
    because the OpenAI chunk shape needs an id and a model that only arrive in
    `message_start`.
    """

    def __init__(self, model: str = "") -> None:
        self._buf = b""
        self._event = ""
        self.id = "chatcmpl-direct"
        self.model = model
        self._done = False

    def feed(self, chunk: bytes) -> bytes:
        """Translate whatever complete lines are in `chunk`. Partial lines are
        held until the rest arrives — a 4 KiB read lands mid-line routinely."""
        self._buf += chunk
        out: list[str] = []
        while b"\n" in self._buf:
            raw, self._buf = self._buf.split(b"\n", 1)
            line = raw.decode("utf-8", "replace").strip()
            if not line:
                continue
            if line.startswith("event:"):
                self._event = line[6:].strip()
                continue
            if not line.startswith("data:"):
                continue
            payload = line[5:].strip()
            try:
                data = json.loads(payload)
            except ValueError:
                continue
            out.extend(self._translate(self._event or data.get("type", ""), data))
        return "".join(out).encode("utf-8")

    def finish(self) -> bytes:
        """The terminator, if the stream ended without a `message_stop`."""
        return b"" if self._done else b"data: [DONE]\n\n"

    def _chunk(self, delta: dict, finish_reason=None) -> str:
        body = {
            "id": self.id,
            "object": "chat.completion.chunk",
            "model": self.model,
            "choices": [{"index": 0, "delta": delta, "finish_reason": finish_reason}],
        }
        return f"data: {json.dumps(body)}\n\n"

    def _translate(self, event: str, data: dict) -> list[str]:
        if event == "message_start":
            msg = data.get("message") or {}
            self.id = msg.get("id") or self.id
            self.model = msg.get("model") or self.model
            # OpenAI streams open with a role-only delta; the page does not
            # require it, but tools that read the stream generically do.
            return [self._chunk({"role": "assistant"})]

        if event == "content_block_delta":
            delta = data.get("delta") or {}
            text = delta.get("text") or delta.get("partial_json") or ""
            return [self._chunk({"content": text})] if text else []

        if event == "message_delta":
            reason = (data.get("delta") or {}).get("stop_reason")
            if reason:
                # Anthropic's vocabulary, mapped onto OpenAI's.
                mapped = {"end_turn": "stop", "stop_sequence": "stop",
                          "max_tokens": "length", "tool_use": "tool_calls"}.get(reason, "stop")
                return [self._chunk({}, finish_reason=mapped)]
            return []

        if event == "message_stop":
            self._done = True
            return ["data: [DONE]\n\n"]

        if event == "error":
            err = data.get("error") or {}
            self._done = True
            return [
                f"data: {json.dumps({'error': {'message': err.get('message', 'provider error'), 'type': err.get('type', 'provider_error')}})}\n\n",
                "data: [DONE]\n\n",
            ]
        return []


def translate_nonstreaming(data: dict) -> dict:
    """Anthropic's non-streaming reply → OpenAI's shape.

    The page always streams, so this is for /v1/chat/completions called with
    stream:false — a health check, or someone driving the proxy by hand.
    """
    text = "".join(
        b.get("text", "") for b in (data.get("content") or []) if isinstance(b, dict)
    )
    usage = data.get("usage") or {}
    return {
        "id": data.get("id", "chatcmpl-direct"),
        "object": "chat.completion",
        "model": data.get("model", ""),
        "choices": [
            {
                "index": 0,
                "message": {"role": "assistant", "content": text},
                "finish_reason": "stop",
            }
        ],
        "usage": {
            "prompt_tokens": usage.get("input_tokens", 0),
            "completion_tokens": usage.get("output_tokens", 0),
            "total_tokens": usage.get("input_tokens", 0) + usage.get("output_tokens", 0),
        },
    }


# ── Discovery ─────────────────────────────────────────────────────────────────


class ProviderError(Exception):
    """A failed call to the provider, with the HTTP status the proxy answers.

    502 when the provider said no or could not be reached, 504 when it never
    answered. The message is ours or the provider's own error text — never the
    key, which no message here touches.

    `http_status` is the provider's own code when there was one. Chat-path
    callers want the flattening to 502 (a failed call is a failed call), but
    the settings probe exists to tell "401 — bad key" apart from "502 — the
    server is down", so the raw code rides along for whoever needs it.
    """

    def __init__(self, message: str, status: int = 502,
                 http_status: "int | None" = None) -> None:
        super().__init__(message)
        self.status = status
        self.http_status = http_status


def _error_message(detail: bytes) -> str:
    """The provider's own error text, if it sent a JSON-shaped one."""
    try:
        data = json.loads(detail or b"{}")
    except ValueError:
        return ""
    if isinstance(data, dict):
        err = data.get("error")
        if isinstance(err, dict) and err.get("message"):
            return str(err["message"])
        if data.get("message"):
            return str(data["message"])
    return ""


def ollama_running(base: str = "http://127.0.0.1:11434") -> bool:
    """Is there an Ollama on the usual port? Used to offer the zero-config path
    during onboarding, so the check is short — a slow answer is a no."""
    try:
        with urllib.request.urlopen(f"{base.rstrip('/')}/api/tags", timeout=1.0):
            return True
    except Exception:  # noqa: BLE001
        return False


def fetch_models(cfg, models_path: str | None = None, timeout: float = 6.0) -> list[str]:
    """Models a provider will admit to, or ProviderError saying why not.

    Unlike list_models() — failure-as-empty, so a flaky provider can't blank
    the dropdown — this one is for a request whose whole point was the list,
    so the failure IS the answer: the provider's own message on a 502, a
    timeout as a 504. The key rides the request headers only, never the error.
    """
    snap = _snap_of(cfg)
    base = snap["base"].rstrip("/")
    if not base:
        raise ProviderError("provider has no base URL configured", 502)
    if snap["kind"] == "anthropic":
        url = f"{base}/v1/models"
    elif models_path:
        url = f"{base}{models_path}"
    else:
        url = target_url(snap, "/v1/models")
    try:
        req = urllib.request.Request(url, headers=headers_for(snap))
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = json.loads(resp.read())
    except urllib.error.HTTPError as e:
        try:
            detail = e.read()
        except Exception:  # noqa: BLE001
            detail = b""
        raise ProviderError(
            _error_message(detail) or f"provider answered {e.code}", 502,
            http_status=e.code) from e
    except urllib.error.URLError as e:
        reason = getattr(e, "reason", e)
        if isinstance(reason, (TimeoutError, socket.timeout)):
            raise ProviderError("provider timed out", 504) from e
        raise ProviderError(f"cannot reach provider: {reason}", 502) from e
    except (TimeoutError, socket.timeout) as e:
        raise ProviderError("provider timed out", 504) from e
    except ValueError as e:
        raise ProviderError("provider's model list was not JSON", 502) from e
    rows = body.get("data") if isinstance(body, dict) else None
    if not isinstance(rows, list):
        return []
    return sorted(
        {r.get("id") for r in rows if isinstance(r, dict) and r.get("id")}
    )


def list_models(cfg, timeout: float = 6.0) -> list[str]:
    """Models the configured provider will admit to.

    Anthropic's /v1/models needs the same auth as everything else and is a
    recent addition; if it is not there the caller falls back to whatever the
    user typed, which is why a failure here is empty rather than an exception.
    """
    try:
        return fetch_models(cfg, timeout=timeout)
    except Exception:  # noqa: BLE001
        return []
