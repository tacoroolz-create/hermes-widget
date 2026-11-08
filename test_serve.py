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
    check_voices()
    check_corrupt_seeded_state()

    print(f"ok — key, context_length={ctx}, {len(models)} models, profile switching, "
          f"push, gateway launch, direct api, voices, corrupt seeded state")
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


if __name__ == "__main__":
    raise SystemExit(main())
