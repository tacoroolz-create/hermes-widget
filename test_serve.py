#!/usr/bin/env python3
"""Self-check for serve.py's config discovery — run: python3 test_serve.py

Covers the parsing a fresh clone depends on: finding the API key, the context
length, and the model list. These are regex-based and fail silently, which is
exactly the failure a new user can't diagnose.
"""

import os
import sys
import tempfile
from pathlib import Path

TMP = Path(tempfile.mkdtemp())
(TMP / ".env").write_text(
    "# comment line\n"
    "\n"
    "OTHER_KEY=ignore-me\n"
    'API_SERVER_KEY="sk-from-dotenv"\n'
)
(TMP / "config.yaml").write_text(
    "model:\n"
    "  default: hermes-agent\n"
    "  base_url: http://127.0.0.1:1/v1\n"  # dead port — keep it hermetic
    "  context_length: 65536  # trailing comment\n"
    "providers:\n"
    "  ollama:\n"
    "    models:\n"
    "      - qwen3.5:4B\n"
    "      - 'gpt-oss:120b-cloud'\n"
    "    default_model: qwen3.5:4B\n"
)

# A second profile: its own home, its own key, its own port. The decoy
# `api_server:` block is the shape the real config.yaml has — one without a
# port, one with — and taking the first `port:` in the file finds the wrong one.
BETA = TMP / "profiles" / "beta"
BETA.mkdir(parents=True)
(BETA / ".env").write_text("API_SERVER_KEY=sk-beta\n")
(BETA / "config.yaml").write_text(
    "dashboard:\n"
    "  port: 9119\n"
    "streaming:\n"
    "  api_server:\n"
    "    max_concurrent_runs: 10\n"
    "platforms:\n"
    "  api_server:\n"
    "    enabled: true\n"
    "    extra:\n"
    "      host: 127.0.0.1\n"
    "      port: 8643\n"
)

# Point serve.py at the fixture before it evaluates its module-level constants.
os.environ["HERMES_HOME"] = str(TMP)
os.environ.pop("API_SERVER_KEY", None)
os.environ.pop("HERMES_CONTEXT_LENGTH", None)
os.environ["HERMES_PROFILE"] = "testprofile"  # skips the `ps aux` scan
os.environ["HERMES_API_URL"] = "http://127.0.0.1:1"  # dead port — keep it hermetic
# The web panel's persistence dir: a test tempdir, never the repo's real .data/.
os.environ["VERA_DATA_DIR"] = str(TMP / "veradata")
sys.path.insert(0, str(Path(__file__).resolve().parent))

import serve  # noqa: E402


def main() -> int:
    key = serve.load_api_key()
    assert key == "sk-from-dotenv", f"quoted .env value not unwrapped: {key!r}"

    os.environ["API_SERVER_KEY"] = "sk-from-env"
    assert serve.load_api_key() == "sk-from-env", "environment must win over .env"
    del os.environ["API_SERVER_KEY"]

    ctx = serve.load_context_length()
    assert ctx == 65536, f"context_length not parsed past its comment: {ctx}"

    os.environ["HERMES_CONTEXT_LENGTH"] = "8192"
    assert serve.load_context_length() == 8192, "environment must win over config.yaml"
    del os.environ["HERMES_CONTEXT_LENGTH"]

    # No upstream reachable in this test, so this is the config.yaml path only.
    models = serve.get_available_models()
    for expected in ("hermes-agent", "qwen3.5:4B", "gpt-oss:120b-cloud"):
        assert expected in models, f"{expected!r} missing from {models}"
    for junk in ("true", "false", "null", ""):
        assert junk not in models, f"{junk!r} leaked into the model list"

    assert serve.detect_active_profile() == "testprofile", "HERMES_PROFILE ignored"

    check_profiles()
    check_context_resolution()
    check_push()
    check_gateway_launch()
    check_direct_api()
    check_widget_push_contract()
    check_direct_probe()
    check_voices()
    check_speech_proxy()
    check_corrupt_seeded_state()
    check_legacy_state_migration()

    print(f"ok — key, context_length={ctx}, {len(models)} models, profile switching, "
          f"push, gateway launch, direct api, widget push contract, probe, voices, "
          f"speech proxy, corrupt seeded state, legacy state migration")
    return 0


def check_profiles() -> None:
    """Switching profile has to move the home, the key and the port together.

    Any one of them left behind is a 401 or a reply from the wrong agent, and
    both look like the server being down.
    """
    assert serve.list_profiles() == ["default", "beta"], serve.list_profiles()
    assert serve._profile_port(BETA) == 8643, "took a port from the wrong block"
    assert serve._profile_port(TMP) == 8642, "no api_server block should mean the default"

    assert not serve.set_profile("nope"), "unknown profile accepted"

    pinned, serve.UPSTREAM_PINNED = serve.UPSTREAM_PINNED, False
    try:
        assert serve.set_profile("beta"), "known profile refused"
        assert serve.API_KEY == "sk-beta", f"key did not follow the profile: {serve.API_KEY!r}"
        assert serve.UPSTREAM == "http://127.0.0.1:8643", serve.UPSTREAM
        assert serve.ACTIVE_PROFILE == "beta"

        serve.set_profile("default")
        assert serve.API_KEY == "sk-from-dotenv", "key did not come back"
        assert serve.UPSTREAM == "http://127.0.0.1:8642", serve.UPSTREAM

        serve.UPSTREAM_PINNED = True
        serve.set_profile("beta")
        assert serve.UPSTREAM == "http://127.0.0.1:8642", "a pinned HERMES_API_URL must win"
    finally:
        serve.UPSTREAM_PINNED = pinned
        serve.set_profile("default")


def check_context_resolution() -> None:
    """Per-model context: the /api/show parse, and what happens without one.

    The provider is unreachable in this test (config.yaml points nowhere), so
    resolve_context_length exercises the fallback — which is the case that has
    to stay quiet rather than 500 the settings panel.
    """
    show = {
        "model_info": {"general.architecture": "qwen3.5", "qwen3.5.context_length": 262144},
        "parameters": "top_k 64\ntemperature 1\n",
    }
    assert serve.parse_ollama_context(show) == 262144, "context_length not found in model_info"

    # num_ctx is what the model is actually run with, so it wins over the
    # trained length whenever the two disagree.
    pinned = {**show, "parameters": "num_ctx 8192\ntop_k 64\n"}
    assert serve.parse_ollama_context(pinned) == 8192, "num_ctx must beat the trained length"

    assert serve.parse_ollama_context({}) == 0, "empty body should report nothing, not a guess"

    assert serve._provider_base_url() == "http://127.0.0.1:1", serve._provider_base_url()
    assert serve._config_default_model() == "hermes-agent", serve._config_default_model()

    tokens, source = serve.resolve_context_length("claude-code")
    assert (tokens, source) == (serve.CLAUDE_CONTEXT_LENGTH, "claude"), f"{tokens} {source}"

    tokens, source = serve.resolve_context_length("some-unreachable-model")
    assert source == "default" and tokens == serve.CONTEXT_LENGTH, f"{tokens} {source}"


def check_push() -> None:
    """End-to-end on /api/push: a POST reaches an open SSE listener.

    Worth a real socket rather than calling push_message() directly — the bug
    this guards against was in the framing, not the fan-out. An HTTP/1.0 reply
    with no chunk boundaries is one every client buffers differently, and the
    widget's WKWebView is the strictest of them.
    """
    import http.client
    import json
    import threading
    from http.server import ThreadingHTTPServer

    server = ThreadingHTTPServer(("127.0.0.1", 0), serve.SkinHandler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        listener = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
        listener.request("GET", "/api/push")
        stream = listener.getresponse()
        assert stream.status == 200, f"push stream status {stream.status}"
        ctype = stream.getheader("Content-Type")
        assert ctype == "text/event-stream", f"wrong content type: {ctype!r}"
        assert stream.getheader("Transfer-Encoding") == "chunked", "stream is not chunked"

        def read_frame() -> str:
            """One SSE frame, read through http.client's chunk decoder.

            Read byte by byte and stop at the blank line rather than calling
            read() with a length — the point of the exercise is that the server
            emits a *complete, delimited* frame without the connection closing.
            """
            frame = ""
            while not frame.endswith("\n\n"):
                byte = stream.read(1)
                assert byte, "stream closed before the frame was complete"
                frame += byte.decode("utf-8", "replace")
            return frame

        opening = read_frame()
        assert opening.startswith(":"), f"expected an opening comment, got {opening!r}"

        poster = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
        poster.request("POST", "/api/push", body=json.dumps({"text": "ping ✅"}))
        result = json.loads(poster.getresponse().read())
        assert result["delivered"] == 1, f"listener not registered: {result}"

        frame = read_frame()
        assert "event: push" in frame, f"missing event name: {frame!r}"
        assert json.loads(frame.split("data: ", 1)[1].strip())["text"] == "ping ✅"

        poster.request("POST", "/api/push", body=json.dumps({"text": "   "}))
        assert poster.getresponse().status == 400, "empty text should be rejected"

        listener.close()
    finally:
        server.shutdown()
        server.server_close()


def check_gateway_launch() -> None:
    """First message on a cold boot has to start the gateway itself.

    Three cases: a gateway already up is left alone, a missing one is started
    and waited for, and a pinned upstream is somebody else's to run.
    """
    import socket
    import stat
    import time

    live = socket.socket()
    live.bind(("127.0.0.1", 0))
    live.listen(1)
    serve.UPSTREAM = f"http://127.0.0.1:{live.getsockname()[1]}"
    serve.UPSTREAM_PINNED = False
    assert serve.ensure_upstream(timeout=2), "an answering upstream read as down"
    assert serve._gateway_proc is None, "spawned a second gateway over a live one"
    live.close()

    # A stand-in for the real CLI: binds the port, then sits there.
    free = socket.socket()
    free.bind(("127.0.0.1", 0))
    port = free.getsockname()[1]
    free.close()
    fake = TMP / "hermes"
    fake.write_text(
        "#!/usr/bin/env python3\n"
        "import socket, time\n"
        f"s = socket.socket(); s.bind(('127.0.0.1', {port})); s.listen(1)\n"
        "time.sleep(30)\n"
    )
    fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
    os.environ["HERMES_BIN"] = str(fake)
    serve.UPSTREAM = f"http://127.0.0.1:{port}"
    assert not serve._upstream_listening(), f"port {port} was not free after all"
    assert serve.ensure_upstream(timeout=15), "gateway was never started"
    assert serve._gateway_proc.poll() is None, "gateway exited immediately"

    serve.stop_gateway()
    time.sleep(0.5)
    serve._gateway_proc = None
    del os.environ["HERMES_BIN"]

    serve.UPSTREAM_PINNED = True
    serve.UPSTREAM = "http://127.0.0.1:1"
    assert not serve.ensure_upstream(timeout=1), "started a pinned upstream"
    assert serve._gateway_proc is None, "pinned upstream must never be spawned"


def _http(port, method, path, payload=None, headers=None):
    """(status, parsed-json) against a live SkinHandler. Body defaults to JSON
    when a dict is given; the handlers under test don't look at Content-Type."""
    import http.client
    import json

    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    body = json.dumps(payload) if isinstance(payload, dict) else payload
    conn.request(method, path, body=body, headers=headers or {})
    resp = conn.getresponse()
    status, text = resp.status, resp.read().decode("utf-8", "replace")
    conn.close()
    try:
        return status, json.loads(text)
    except ValueError:
        return status, {"_raw": text}


def check_direct_api() -> None:
    """/api/providers, provider-aware POST /api/direct, disk persistence, and
    per-provider model lists.

    A live SkinHandler plus a fake provider, same discipline as check_push.
    Nothing here touches the repo's real .data/ — VERA_DATA_DIR points into the
    test tempdir, which is also what makes the restart simulation honest.
    """
    import json
    import threading
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    class FakeProvider(BaseHTTPRequestHandler):
        authorizations = []

        def log_message(self, format, *args):
            pass

        def do_GET(self):  # noqa: N802
            FakeProvider.authorizations.append(self.headers.get("Authorization"))
            if self.path != "/v1/models":
                self.send_error(404)
                return
            body = b'{"data": [{"id": "fakemodel-1"}, {"id": "fakemodel-0"}]}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    fake = ThreadingHTTPServer(("127.0.0.1", 0), FakeProvider)
    fake_port = fake.server_address[1]
    threading.Thread(target=fake.serve_forever, daemon=True).start()

    server = ThreadingHTTPServer(("127.0.0.1", 0), serve.SkinHandler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()

    data_dir = Path(os.environ["VERA_DATA_DIR"])
    try:
        # A provider-aware POST lands in the right slot and answers without
        # ever repeating the key back.
        status, body = _http(port, "POST", "/api/direct",
                             {"provider": "xai", "key": "sk-live-test",
                              "model": "grok-4-fast"})
        assert status == 200 and body.get("ok"), (status, body)
        assert body["provider"] == "xai" and body["hasKey"] is True, body
        assert "sk-live-test" not in json.dumps(body), body

        # A: the catalog merged with live state — and no key material anywhere.
        status, body = _http(port, "GET", "/api/providers")
        assert status == 200, (status, body)
        raw = json.dumps(body)
        assert "sk-" not in raw, f"key material in /api/providers: {raw}"
        assert [p["id"] for p in body["providers"]] == [
            p["id"] for p in serve.direct_backend.provider_catalog()]
        xai_row = next(r for r in body["state"] if r["id"] == "xai")
        assert xai_row["hasKey"] is True and xai_row["active"] is True, body["state"]

        # GET /api/direct shows the same, minus the secret.
        status, body = _http(port, "GET", "/api/direct")
        assert status == 200 and body["provider"] == "xai", (status, body)
        assert body["hasKey"] is True and "sk-live-test" not in json.dumps(body), body

        # B: what the POST wrote — keys in keys.json, no secrets in state.
        keys_on_disk = json.loads((data_dir / "keys.json").read_text())
        assert keys_on_disk.get("xai") == "sk-live-test", keys_on_disk
        state_on_disk = json.loads((data_dir / "direct-state.json").read_text())
        assert state_on_disk["active"] == "xai", state_on_disk
        assert "sk-" not in json.dumps(state_on_disk), state_on_disk
        # The state file holds no keys, but it sits next to them: same 0600.
        import stat
        mode = stat.S_IMODE(os.stat(data_dir / "direct-state.json").st_mode)
        assert mode == 0o600, oct(mode)

        # F/B: whitespace around the id is noise; an all-noise id is refused.
        status, body = _http(port, "POST", "/api/direct",
                             {"provider": "  xai ", "model": "grok-4-fast"})
        assert status == 200 and body["provider"] == "xai", (status, body)
        status, body = _http(port, "POST", "/api/direct", {"provider": "   "})
        assert status == 400 and "error" in body, (status, body)

        # B: a provider and a kind that disagree are a caller bug, named so.
        status, body = _http(port, "POST", "/api/direct",
                             {"provider": "xai", "kind": "anthropic"})
        assert status == 400 and "error" in body, (status, body)
        assert "xai" in body["error"] and "anthropic" in body["error"], body

        # B: the widget's Keychain owns its keys — memory only, disk untouched.
        status, body = _http(port, "POST", "/api/direct",
                             {"provider": "openrouter", "key": "sk-mem-only"},
                             headers={"X-Vera-Keychain": "1"})
        assert status == 200, (status, body)
        keys_on_disk = json.loads((data_dir / "keys.json").read_text())
        assert "sk-mem-only" not in json.dumps(keys_on_disk), keys_on_disk
        assert serve.direct_backend.CONFIG.ready, "the key is still held in memory"

        # C: models from a named, NON-active provider, using its stored key.
        _http(port, "POST", "/api/direct",
              {"provider": "fakep", "kind": "openai",
               "base": f"http://127.0.0.1:{fake_port}/v1", "key": "sk-fake"})
        _http(port, "POST", "/api/direct", {"provider": "xai"})  # reactivate
        status, body = _http(port, "GET", "/api/direct/models?provider=fakep")
        assert status == 200 and body["models"] == ["fakemodel-0", "fakemodel-1"], \
            (status, body)
        assert "Bearer sk-fake" in FakeProvider.authorizations, \
            FakeProvider.authorizations
        assert "sk-fake" not in json.dumps(body), body
        # 60s cache: the provider can die and the answer still comes back.
        fake.shutdown()
        status, body = _http(port, "GET", "/api/direct/models?provider=fakep")
        assert status == 200 and body["models"] == ["fakemodel-0", "fakemodel-1"], \
            (status, body)

        # The restart proof: a brand-new Config, reseeded from disk alone.
        module = serve.direct_backend
        real_config = module.CONFIG
        module.CONFIG = module.Config()
        try:
            serve._seed_direct_config()
            snap = module.CONFIG.snapshot()
            assert snap["provider"] == "xai" and snap["hasKey"] is True, snap
            assert snap["model"] == "grok-4-fast", snap
        finally:
            module.CONFIG = real_config

        # C: a dead provider is its own error, 502/504, key never in it. And
        # no-arg /api/direct/models keeps behaving (failure-as-empty).
        _http(port, "POST", "/api/direct",
              {"provider": "deadp", "kind": "openai",
               "base": "http://127.0.0.1:1/v1", "key": "sk-dead"})
        status, body = _http(port, "GET", "/api/direct/models?provider=deadp")
        assert status in (502, 504), (status, body)
        assert "error" in body and "sk-dead" not in json.dumps(body), body
        status, body = _http(port, "GET", "/api/direct/models")
        assert status == 200 and "models" in body, (status, body)

        # E: a read must not write. A GET naming an unknown provider used to
        # mint a persistent custom slot as a side effect of looking; now it
        # is a 404 and nothing is filed. A catalog id still reaches its own
        # provider (unconfigured: its own error, not a 404 and not a crash).
        status, body = _http(port, "GET", "/api/direct/models?provider=nosuchp")
        assert status == 404 and body.get("error") == "unknown provider", (status, body)
        ids = [r["id"] for r in serve.direct_backend.CONFIG.providers_state()]
        assert "nosuchp" not in ids, ids
        assert "nosuchp" not in serve._direct_models_cache, "a 404 got cached"
        status, body = _http(port, "GET", "/api/direct/models?provider=openai")
        assert status == 502 and "no base URL" in body.get("error", ""), (status, body)
    finally:
        server.shutdown()
        server.server_close()
        fake.server_close()


def check_widget_push_contract() -> None:
    """The widget's own push, replayed byte-for-byte, must land.

    DirectProvider.swift names the chosen provider by CATALOG ID — its push
    is `POST /api/direct {"kind": "openrouter", "key": …, "model": …}` with
    an `X-Vera-Keychain: 1` header and no `provider` field. The /api/direct
    gate used to accept only the three wire kinds (openai/ollama/anthropic),
    so on OpenRouter, Ollama Cloud and xAI the widget's onboarding save was
    a 400 and the key never arrived, while `Config.update(kind=…)` resolved
    the same id into its catalog slot with no complaint. The HTTP gate now
    stands where the backend already did: a catalog id selects that provider
    and the wire kind and base come from the catalog entry.

    Also the reverse-direction half of the Keychain contract: the widget
    already filed the key in the real Keychain, so the proxy keeps it in
    memory and `.data/keys.json` must stay byte-identical.
    """
    import json
    import threading
    from http.server import ThreadingHTTPServer

    server = ThreadingHTTPServer(("127.0.0.1", 0), serve.SkinHandler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()

    data_dir = Path(os.environ["VERA_DATA_DIR"])
    keys_file = data_dir / "keys.json"
    keys_before = keys_file.read_text() if keys_file.exists() else ""
    try:
        for pid, key, model in (
            ("openrouter", "sk-widget", "deepseek/deepseek-chat-v3.1"),
            ("ollama-cloud", "sk-widget-cloud", "gpt-oss:120b-cloud"),
            ("xai", "sk-widget-xai", "grok-4-fast"),
        ):
            # The exact body and header DirectProvider.push() puts on the wire
            # (base omitted: empty means "the catalog's", and push() drops it).
            status, body = _http(port, "POST", "/api/direct",
                                 {"kind": pid, "key": key, "model": model},
                                 headers={"X-Vera-Keychain": "1"})
            assert status == 200 and body.get("ok") is True, (status, body)
            entry = serve.direct_backend.provider(pid)
            assert entry is not None, f"{pid} is not in the catalog"
            assert body["provider"] == pid, body
            assert body["kind"] == entry["kind"] and body["kind"] == "openai", body
            assert body["base"] == entry["base"], body
            assert body["hasKey"] is True and key not in json.dumps(body), body

            # GET shows the same active slot: catalog provider, wire kind, key
            # present — still never the key itself.
            status, body = _http(port, "GET", "/api/direct")
            assert status == 200 and body["provider"] == pid, (status, body)
            assert body["kind"] == "openai" and body["hasKey"] is True, body
            assert key not in json.dumps(body), body

            # Keychain semantics: memory only — keys.json must not move.
            keys_now = keys_file.read_text() if keys_file.exists() else ""
            assert keys_now == keys_before, f"push for {pid} wrote keys.json"
            assert serve.direct_backend.CONFIG.slot_snapshot(pid)["key"] == key

        # …but a kind that is neither a wire kind nor a catalog id is the
        # typo it always was, refused with the same message as before.
        status, body = _http(port, "POST", "/api/direct",
                             {"kind": "bogus", "key": "sk-widget"},
                             headers={"X-Vera-Keychain": "1"})
        assert status == 400 and "unknown kind" in body.get("detail", ""), \
            (status, body)
        assert serve.direct_backend.CONFIG.active_provider == "xai", \
            "a refused kind must not move the active pointer"
    finally:
        server.shutdown()
        server.server_close()


def check_direct_probe() -> None:
    """POST /api/direct/probe: TEST-without-SAVE for the provider cards.

    Two promises keep the button honest: a typed key is probed but never
    stored (not in CONFIG, not on disk — otherwise TEST is a save you can't
    undo), and the provider's own verdict — its 401 message, a refusal, a
    timeout — is the answer, not a flattened "something failed".
    """
    import json
    import threading
    import time
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    class Gatekeeper(BaseHTTPRequestHandler):
        auths = []

        def log_message(self, format, *args):
            pass

        def do_GET(self):  # noqa: N802
            Gatekeeper.auths.append(self.headers.get("Authorization"))
            if self.path != "/v1/models":
                self.send_error(404)
                return
            if self.headers.get("Authorization") == "Bearer sk-bad":
                body = b'{"error": {"message": "invalid api key"}}'
                self.send_response(401)
            else:
                body = b'{"data": [{"id": "m0"}, {"id": "m1"}, {"id": "m2"}]}'
                self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    # Slower than any probe is allowed to wait.
    class Slow(BaseHTTPRequestHandler):
        def log_message(self, format, *args):
            pass

        def do_GET(self):  # noqa: N802
            time.sleep(3)
            self.send_error(404)

    gate = ThreadingHTTPServer(("127.0.0.1", 0), Gatekeeper)
    gate_port = gate.server_address[1]
    threading.Thread(target=gate.serve_forever, daemon=True).start()
    slow = ThreadingHTTPServer(("127.0.0.1", 0), Slow)
    slow_port = slow.server_address[1]
    threading.Thread(target=slow.serve_forever, daemon=True).start()

    server = ThreadingHTTPServer(("127.0.0.1", 0), serve.SkinHandler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()

    data_dir = Path(os.environ["VERA_DATA_DIR"])
    try:
        # The probe's raw materials: providers with stored keys — one live,
        # one refused, one asleep — and (after the setups) an active pointer
        # from the last setup POST, which the probes must not move.
        _http(port, "POST", "/api/direct",
              {"provider": "probep", "kind": "openai",
               "base": f"http://127.0.0.1:{gate_port}/v1", "key": "sk-stored"})
        _http(port, "POST", "/api/direct",
              {"provider": "deadp2", "kind": "openai",
               "base": "http://127.0.0.1:1/v1", "key": "sk-dead"})
        _http(port, "POST", "/api/direct",
              {"provider": "slowp", "kind": "openai",
               "base": f"http://127.0.0.1:{slow_port}/v1", "key": "sk-slow"})
        keys_before = (data_dir / "keys.json").read_text()
        state_before = (data_dir / "direct-state.json").read_text()

        # Unknown provider: 404, and no slot minted as a side effect of asking.
        status, body = _http(port, "POST", "/api/direct/probe", {"provider": "nosuchp2"})
        assert status == 404 and "error" in body, (status, body)
        ids = [r["id"] for r in serve.direct_backend.CONFIG.providers_state()]
        assert "nosuchp2" not in ids, "a probe wrote to CONFIG"

        # Stored key, nothing typed: links, counts models, repeats nothing back.
        status, body = _http(port, "POST", "/api/direct/probe", {"provider": "probep"})
        assert status == 200 and body == {"ok": True, "models": 3}, (status, body)
        assert "sk-stored" not in json.dumps(body), body
        assert "Bearer sk-stored" in Gatekeeper.auths, Gatekeeper.auths

        # A typed key overrides the stored one for that call only…
        status, body = _http(port, "POST", "/api/direct/probe",
                             {"provider": "probep", "key": "sk-typed"})
        assert status == 200 and body.get("ok") is True, (status, body)
        assert "Bearer sk-typed" in Gatekeeper.auths, Gatekeeper.auths
        assert "sk-typed" not in json.dumps(body), body

        # …and the provider's own 401 comes back AS a 401, in its own words —
        # "bad key" is a different answer from "server is down" and the panel
        # paints them differently.
        status, body = _http(port, "POST", "/api/direct/probe",
                             {"provider": "probep", "key": "sk-bad"})
        assert status == 401 and body.get("ok") is False, (status, body)
        assert body["error"] == "invalid api key", body
        assert "sk-bad" not in json.dumps(body), body

        # Connection refused: 502. A probe that never got an answer: 504. The
        # bound is the live constant, shrunk here so the suite doesn't pay 8s.
        status, body = _http(port, "POST", "/api/direct/probe", {"provider": "deadp2"})
        assert status == 502 and body.get("ok") is False, (status, body)
        assert "sk-dead" not in json.dumps(body), body

        real_timeout = serve.PROBE_TIMEOUT
        serve.PROBE_TIMEOUT = 0.3
        try:
            status, body = _http(port, "POST", "/api/direct/probe",
                                 {"provider": "slowp"})
        finally:
            serve.PROBE_TIMEOUT = real_timeout
        assert status == 504 and body.get("ok") is False, (status, body)

        # The endpoint's reason to exist: nothing, anywhere, was saved. (The
        # active pointer moved only because the *setup POSTs* moved it.)
        assert serve.direct_backend.CONFIG.active_provider == "slowp"
        assert serve.direct_backend.CONFIG.slot_snapshot("probep")["key"] == "sk-stored"
        assert (data_dir / "keys.json").read_text() == keys_before, "probe wrote keys"
        assert (data_dir / "direct-state.json").read_text() == state_before, \
            "probe wrote state"
    finally:
        server.shutdown()
        server.server_close()
        gate.shutdown()
        gate.server_close()
        slow.shutdown()
        slow.server_close()


def check_voices() -> None:
    """GET /api/voices: the system sentinel always; engine voices only when
    endpoints.json says so — and a dead speech server is silence, not a 500."""
    import json
    import threading
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    class Kokoro(BaseHTTPRequestHandler):
        def log_message(self, format, *args):
            pass

        def do_GET(self):  # noqa: N802
            if self.path != "/v1/audio/voices":
                self.send_error(404)
                return
            body = json.dumps({"voices": [
                "af_bella", {"voice_id": "bm_george", "name": "George"}]}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    # A "speech server" that answers with far more than a voice list ever is.
    # The probe caps its read at 64 KiB rather than spooling whatever it is
    # handed; with the cap the answer no longer parses and the engine chips
    # in nothing, same as any other wrong answer.
    class Huge(BaseHTTPRequestHandler):
        def log_message(self, format, *args):
            pass

        def do_GET(self):  # noqa: N802
            if self.path != "/v1/audio/voices":
                self.send_error(404)
                return
            body = json.dumps({"voices": [f"hugevoice-{i}" for i in range(12000)]}
                              ).encode()
            assert len(body) > 65536, "fixture is supposed to exceed the read cap"
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    kokoro = ThreadingHTTPServer(("127.0.0.1", 0), Kokoro)
    kokoro_port = kokoro.server_address[1]
    threading.Thread(target=kokoro.serve_forever, daemon=True).start()

    huge = ThreadingHTTPServer(("127.0.0.1", 0), Huge)
    huge_port = huge.server_address[1]
    threading.Thread(target=huge.serve_forever, daemon=True).start()

    server = ThreadingHTTPServer(("127.0.0.1", 0), serve.SkinHandler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()

    data_dir = Path(os.environ["VERA_DATA_DIR"])
    endpoints = data_dir / "endpoints.json"
    assert not endpoints.exists(), "an earlier check left an endpoints.json"
    try:
        # Absent file: the endpoint still answers, engines just have no voices.
        status, body = _http(port, "GET", "/api/voices")
        assert status == 200 and body == {"voices": [], "system": "client"}, \
            (status, body)

        endpoints.write_text(json.dumps({"engines": {
            "kokoro": f"http://127.0.0.1:{kokoro_port}",
            "voicebox": "http://127.0.0.1:1",  # dead on purpose
            "huge": f"http://127.0.0.1:{huge_port}",
        }}))
        status, body = _http(port, "GET", "/api/voices")
        assert status == 200 and body["system"] == "client", (status, body)
        heard = {(v["id"], v["engine"]) for v in body["voices"]}
        assert ("af_bella", "kokoro") in heard, body
        assert ("bm_george", "kokoro") in heard, body
        assert all(v["engine"] != "voicebox" for v in body["voices"]), body
        # Over the read cap: nothing parsed, nothing offered.
        assert all(v["engine"] != "huge" for v in body["voices"]), body
    finally:
        server.shutdown()
        server.server_close()
        kokoro.shutdown()
        kokoro.server_close()
        huge.shutdown()
        huge.server_close()
        endpoints.unlink(missing_ok=True)


def _http_raw(port, method, path, payload=None):
    """(status, headers, body-bytes): the speech proxy's success answer is
    audio, not JSON, so the test needs the two things _http eats — the raw
    bytes and the content-type."""
    import http.client
    import json

    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    body = json.dumps(payload) if isinstance(payload, dict) else payload
    conn.request(method, path, body=body)
    resp = conn.getresponse()
    result = (resp.status, dict(resp.getheaders()), resp.read())
    conn.close()
    return result


def check_speech_proxy() -> None:
    """POST /v1/audio/speech: a passthrough to the speech server endpoints.json
    names for the engine — doubling as the spoken-reply path for the web UI.

    The failure shapes ARE the contract, because the settings panel shows them
    verbatim: endpoints.json missing or engine unconfigured → 503 with a JSON
    error (never the static handler's HTML 404 page); a server that says no →
    its own status and body back, capped at 64 KiB; a dead or asleep server →
    502/504 JSON.
    """
    import json
    import threading
    import time
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    AUDIO = b"FAKERIFF" * 64  # 512 bytes — audio, as far as the proxy cares

    class TTS(BaseHTTPRequestHandler):
        payloads = []

        def log_message(self, format, *args):
            pass

        def do_POST(self):  # noqa: N802
            length = int(self.headers.get("Content-Length", "0") or "0")
            payload = json.loads(self.rfile.read(length) or b"{}")
            if self.path != "/v1/audio/speech":
                self.send_error(404)
                return
            TTS.payloads.append(payload)
            if payload.get("voice") == "bad-voice":
                body = b'{"error": {"message": "unknown voice: bad-voice"}}'
                self.send_response(400)
                self.send_header("Content-Type", "application/json")
            elif payload.get("voice") == "verbose-error":
                # A chatty server — the proxy caps what it passes through.
                body = b'{"error": "' + b"x" * 200000 + b'"}'
                self.send_response(500)
                self.send_header("Content-Type", "application/json")
            else:
                body = AUDIO
                self.send_response(200)
                self.send_header("Content-Type", "audio/wav")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    class SlowTTS(BaseHTTPRequestHandler):
        def log_message(self, format, *args):
            pass

        def do_POST(self):  # noqa: N802
            time.sleep(3)
            self.send_error(404)

    tts = ThreadingHTTPServer(("127.0.0.1", 0), TTS)
    tts_port = tts.server_address[1]
    threading.Thread(target=tts.serve_forever, daemon=True).start()
    slow_tts = ThreadingHTTPServer(("127.0.0.1", 0), SlowTTS)
    slow_tts_port = slow_tts.server_address[1]
    threading.Thread(target=slow_tts.serve_forever, daemon=True).start()

    server = ThreadingHTTPServer(("127.0.0.1", 0), serve.SkinHandler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()

    data_dir = Path(os.environ["VERA_DATA_DIR"])
    endpoints = data_dir / "endpoints.json"
    assert not endpoints.exists(), "an earlier check left an endpoints.json"
    try:
        # No endpoints.json at all: a JSON 503, not an HTML error page — the
        # panel's job is hard enough without markup in an alert.
        status, headers, raw = _http_raw(port, "POST", "/v1/audio/speech",
                                         {"engine": "kokoro", "input": "hi"})
        assert status == 503, (status, raw)
        assert headers.get("Content-Type") == "application/json", headers
        assert json.loads(raw)["error"], raw

        endpoints.write_text(json.dumps(
            {"engines": {"kokoro": f"http://127.0.0.1:{tts_port}"}}))

        # Happy path: forwarded OpenAI-shaped (engine doubles as model) and the
        # audio comes back with the server's own content-type.
        status, headers, raw = _http_raw(port, "POST", "/v1/audio/speech",
            {"engine": "kokoro", "input": "This is how I sound.",
             "voice": "af_bella"})
        assert status == 200 and raw == AUDIO, (status, len(raw))
        assert headers.get("Content-Type") == "audio/wav", headers
        assert TTS.payloads[-1] == {"model": "kokoro",
                                    "input": "This is how I sound.",
                                    "voice": "af_bella"}, TTS.payloads

        # The engine picks the server; one with no server configured is a 503.
        status, body = _http(port, "POST", "/v1/audio/speech",
                             {"engine": "voicebox", "input": "x"})
        assert status == 503 and "error" in body, (status, body)

        # A server that says no: its status AND its words pass through…
        status, headers, raw = _http_raw(port, "POST", "/v1/audio/speech",
            {"engine": "kokoro", "input": "x", "voice": "bad-voice"})
        assert status == 400, (status, raw)
        assert json.loads(raw)["error"]["message"] == "unknown voice: bad-voice", raw

        # …but never more than the cap's worth of them.
        status, headers, raw = _http_raw(port, "POST", "/v1/audio/speech",
            {"engine": "kokoro", "input": "x", "voice": "verbose-error"})
        assert status == 500 and len(raw) <= 65536, (status, len(raw))

        # Nothing to say is refused here, before any upstream call.
        n_before = len(TTS.payloads)
        status, body = _http(port, "POST", "/v1/audio/speech",
                             {"engine": "kokoro", "input": "   "})
        assert status == 400 and "error" in body, (status, body)
        assert len(TTS.payloads) == n_before, "empty input reached the server"

        # Dead server: 502. Asleep server (timeout shrunk for the suite): 504.
        endpoints.write_text(json.dumps(
            {"engines": {"kokoro": "http://127.0.0.1:1"}}))
        status, body = _http(port, "POST", "/v1/audio/speech",
                             {"engine": "kokoro", "input": "x"})
        assert status == 502 and "error" in body, (status, body)

        endpoints.write_text(json.dumps(
            {"engines": {"kokoro": f"http://127.0.0.1:{slow_tts_port}"}}))
        real_timeout = serve.SPEECH_TIMEOUT
        serve.SPEECH_TIMEOUT = 0.3
        try:
            status, body = _http(port, "POST", "/v1/audio/speech",
                                 {"engine": "kokoro", "input": "x"})
        finally:
            serve.SPEECH_TIMEOUT = real_timeout
        assert status == 504 and "error" in body, (status, body)
    finally:
        server.shutdown()
        server.server_close()
        tts.shutdown()
        tts.server_close()
        slow_tts.shutdown()
        slow_tts.server_close()
        endpoints.unlink(missing_ok=True)


def check_corrupt_seeded_state() -> None:
    """Valid JSON, wrong shape: startup must survive it, not just bad syntax.

    A keys.json with a blank provider id, a direct-state.json holding a bare
    number, and a providers row that is a string where a dict belongs all
    parse fine — and each one raised inside _seed_direct_config, so the
    server never booted. The KeyStore keeps its pass-through contract (any
    pid round-trips); the skip lives in the seeding path.
    """
    import keyring_file

    module = serve.direct_backend
    real_config = module.CONFIG
    real_store, real_file = serve.KEY_STORE, serve.DIRECT_STATE_FILE
    try:
        for keys_doc, state_doc in (
            ('{"": "sk-x"}', None),                       # blank provider id
            (None, "42"),                                 # state is a bare number
            (None, '{"providers": {"openai": "junk"}}'),  # a row that is not a dict
            ('{"": "sk-x", "   ": "sk-y", "openrouter": "sk-or"}',
             '{"providers": {"xai": ["junk"]}, "active": {"nope": 1}}'),
        ):
            corner = Path(tempfile.mkdtemp(dir=TMP))
            if keys_doc is not None:
                (corner / "keys.json").write_text(keys_doc)
            if state_doc is not None:
                (corner / "direct-state.json").write_text(state_doc)
            module.CONFIG = module.Config()
            serve.KEY_STORE = keyring_file.KeyStore(str(corner / "keys.json"))
            serve.DIRECT_STATE_FILE = corner / "direct-state.json"
            serve._seed_direct_config()  # the boot died here before the guards
            ids = [r["id"] for r in module.CONFIG.providers_state()]
            assert "" not in ids and "   " not in ids, ids
            assert module.CONFIG.active_provider.strip(), "active provider is blank"
        # …and the one real key in the last corner survived the junk around it.
        assert module.CONFIG.slot_snapshot("openrouter")["key"] == "sk-or"
    finally:
        module.CONFIG = real_config
        serve.KEY_STORE, serve.DIRECT_STATE_FILE = real_store, real_file


def check_legacy_state_migration() -> None:
    """A pre-Phase-1 world boots into the openai slot with nothing lost.

    Pre-slots persistence was kind-shaped, never provider-shaped:
    a keys.json keyed "openai" (the generic kind the old single config
    implicitly was — the catalog carries an "openai" id for exactly this),
    a direct-state.json with no "providers" map at all, and the widget's
    launch environment (HERMES_DIRECT_KIND/URL/MODEL) carrying the base and
    model the user picked. The seed loader is pass-through on key ids, so
    the old files just land — the key in the same-named slot, the env in
    serve.py's module-level update() whose kind names that same slot, and
    the flat state file tolerated rather than read (its "providers" shape
    did not exist yet, so there is nothing in it the loader owns).

    This drives the whole path the way a boot does: a fresh Config, the
    env-shaped update, the disk seed, then a live SkinHandler answering
    /api/direct and /api/providers.
    """
    import json
    import keyring_file

    corner = Path(tempfile.mkdtemp(dir=TMP))
    # The web panel's half — keyed by the legacy kind name.
    (corner / "keys.json").write_text(json.dumps({"openai": "sk-legacy-web"}))
    # A state file from before "providers" existed. The seeder must boot
    # past it, and must NOT pick its fields up: they are decoys proving the
    # loader only owns the "providers" shape. The model that survives is
    # the one the env carried.
    (corner / "direct-state.json").write_text(json.dumps({
        "kind": "openai",
        "base": "https://flat-file-decoy.example/v1",
        "model": "flat-file-decoy-model",
    }))

    module = serve.direct_backend
    real_config = module.CONFIG
    real_store, real_file = serve.KEY_STORE, serve.DIRECT_STATE_FILE
    server = None
    try:
        module.CONFIG = module.Config()
        serve.KEY_STORE = keyring_file.KeyStore(str(corner / "keys.json"))
        serve.DIRECT_STATE_FILE = corner / "direct-state.json"
        # serve.py's module-level env seed, in the pre-catalog call shape the
        # widget still launches with: a kind naming a catalog provider lands
        # in that provider's slot.
        module.CONFIG.update(kind="openai", base="https://legacy.example/v1",
                             model="legacy-model-1")
        serve._seed_direct_config()  # the boot: disk state back into slots

        import threading
        from http.server import ThreadingHTTPServer
        server = ThreadingHTTPServer(("127.0.0.1", 0), serve.SkinHandler)
        port = server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()

        status, body = _http(port, "GET", "/api/direct")
        assert status == 200, (status, body)
        assert body["provider"] == "openai", body
        assert body["hasKey"] is True, body                # the keys.json half
        assert body["model"] == "legacy-model-1", body     # model preserved
        assert body["base"] == "https://legacy.example/v1", body
        assert "sk-legacy-web" not in json.dumps(body), body

        status, body = _http(port, "GET", "/api/providers")
        assert status == 200, (status, body)
        assert "sk-legacy-web" not in json.dumps(body), body
        row = next(r for r in body["state"] if r["id"] == "openai")
        assert row["hasKey"] is True and row["active"] is True, row
        assert row["model"] == "legacy-model-1", row
        assert row["base"] == "https://legacy.example/v1", row
        # The flat state file was tolerated, not read: none of its decoys.
        assert "flat-file-decoy" not in json.dumps(body), body
    finally:
        if server is not None:
            server.shutdown()
            server.server_close()
        module.CONFIG = real_config
        serve.KEY_STORE, serve.DIRECT_STATE_FILE = real_store, real_file


if __name__ == "__main__":
    raise SystemExit(main())
