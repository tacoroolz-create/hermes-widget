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

    print(f"ok — key, context_length={ctx}, {len(models)} models, profile switching, "
          f"push, gateway launch")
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


if __name__ == "__main__":
    raise SystemExit(main())
