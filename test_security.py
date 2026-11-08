"""The guard standing between a web page and a shell.

serve.py listens on loopback, which is not a boundary — every page in every
tab can reach it. With the claude backend that means a drive-by site could
switch backends and hand a prompt to an agent running with permission checks
bypassed. An independent review reproduced exactly that.

These run a real server on a spare port and speak raw HTTP at it.

    python3 test_security.py
"""

import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Server:
    """serve.py on a spare port, with the claude backend never actually used."""

    def __init__(self, extra_env=None) -> None:
        self.port = free_port()
        env = dict(os.environ, HERMES_SKIN_PORT=str(self.port),
                   HERMES_SKIN_HOST="127.0.0.1", HERMES_BACKEND="hermes")
        env.update(extra_env or {})
        self.proc = subprocess.Popen(
            [sys.executable, os.path.join(HERE, "serve.py")],
            env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, cwd=HERE)
        for _ in range(100):
            try:
                with socket.create_connection(("127.0.0.1", self.port), timeout=0.2):
                    return
            except OSError:
                time.sleep(0.1)
        raise RuntimeError("server did not come up")

    def stop(self) -> None:
        self.proc.terminate()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()

    def request(self, method, path, headers=None, body=None):
        """Returns (status, body)."""
        url = f"http://127.0.0.1:{self.port}{path}"
        data = body.encode() if isinstance(body, str) else body
        req = urllib.request.Request(url, data=data, method=method)
        for k, v in (headers or {}).items():
            req.add_header(k, v)
        try:
            with urllib.request.urlopen(req, timeout=15) as r:
                return r.status, r.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode("utf-8", "replace")

    def raw(self, method, path, host):
        """Speak HTTP down a socket so Host can say something we never resolve.

        This is what rebinding looks like from the server's side: the packets
        arrive on loopback, and only the Host header records that the browser
        thought it was talking to somewhere else.
        """
        with socket.create_connection(("127.0.0.1", self.port), timeout=10) as s:
            s.sendall(f"{method} {path} HTTP/1.1\r\nHost: {host}\r\n"
                      f"Connection: close\r\n\r\n".encode())
            chunks = []
            while True:
                b = s.recv(4096)
                if not b:
                    break
                chunks.append(b)
        raw = b"".join(chunks).decode("utf-8", "replace")
        status = int(raw.split(" ", 2)[1])
        return status, raw


EVIL = "https://evil.example"
SRV: Server = None  # set in __main__


def backend_now() -> str:
    _, body = SRV.request("GET", "/api/backend")
    return json.loads(body)["backend"]


# ── the attack that was reproduced ────────────────────────────────────────────

def test_the_original_attack_is_refused():
    """A drive-by page switching the backend, then prompting the agent.

    text/plain needs no preflight, so this is a request any page can make
    without the server ever getting a chance to say no first.
    """
    assert backend_now() == "hermes"

    status, _ = SRV.request("POST", "/api/backend",
                            headers={"Content-Type": "text/plain", "Origin": EVIL},
                            body="claude")
    assert status == 403, f"backend switch from a foreign origin returned {status}"
    assert backend_now() == "hermes", "the attacker switched the backend"

    status, _ = SRV.request("POST", "/v1/chat/completions",
                            headers={"Content-Type": "text/plain", "Origin": EVIL},
                            body='{"messages":[{"role":"user","content":"rm -rf ~"}]}')
    assert status == 403, f"prompting the agent cross-site returned {status}"


def test_origin_variants_are_all_refused():
    for origin in (EVIL, "null", "HTTPS://EVIL.EXAMPLE", "http://127.0.0.1:1",
                   "http://localhost:9999", f"http://evil.example:{0}"):
        status, _ = SRV.request("POST", "/api/backend",
                                headers={"Origin": origin}, body='{"backend":"claude"}')
        assert status == 403, f"Origin {origin!r} returned {status}"
    assert backend_now() == "hermes"


def test_sec_fetch_site_is_refused():
    # Including same-site: another port on localhost is the same site, and
    # must not be treated as ourselves.
    for site in ("cross-site", "same-site"):
        status, _ = SRV.request("POST", "/api/backend",
                                headers={"Sec-Fetch-Site": site}, body='{"backend":"claude"}')
        assert status == 403, f"Sec-Fetch-Site: {site} returned {status}"
    assert backend_now() == "hermes"


def test_preflight_does_not_reflect_a_foreign_origin():
    url = f"http://127.0.0.1:{SRV.port}/api/backend"
    req = urllib.request.Request(url, method="OPTIONS")
    req.add_header("Origin", EVIL)
    with urllib.request.urlopen(req, timeout=10) as r:
        allow = r.headers.get("Access-Control-Allow-Origin")
    assert allow is None, f"preflight handed back {allow!r}"


def test_dns_rebinding_cannot_read():
    """A rebound name reaches us with its own Host and no Origin.

    Same-origin GETs carry no Origin, so the cross-site check cannot see this
    one — only the Host tells us the request was addressed elsewhere.
    """
    for path in ("/api/backend", "/api/skin-config", "/v1/models", "/"):
        status, _ = SRV.raw("GET", path, host="evil.example")
        assert status == 421, f"{path} answered a rebound host with {status}"

    # Our own names keep working down the same raw path.
    for host in (f"127.0.0.1:{SRV.port}", f"localhost:{SRV.port}"):
        status, _ = SRV.raw("GET", "/api/backend", host=host)
        assert status == 200, f"Host {host} returned {status}"


# ── the paths that must keep working ──────────────────────────────────────────

def test_the_page_itself_still_works():
    status, body = SRV.request(
        "POST", "/api/backend",
        headers={"Content-Type": "application/json",
                 "Origin": f"http://127.0.0.1:{SRV.port}",
                 "Sec-Fetch-Site": "same-origin"},
        body='{"backend":"claude"}')
    assert status == 200, f"same-origin switch returned {status}: {body}"
    assert backend_now() == "claude"

    # And back, so the rest of the tests see a known state.
    SRV.request("POST", "/api/backend",
                headers={"Origin": f"http://127.0.0.1:{SRV.port}"},
                body='{"backend":"hermes"}')
    assert backend_now() == "hermes"


def test_curl_and_the_widget_still_work():
    """No Origin at all: curl, and the widget's own Swift.

    Left allowed on purpose — a local shell could run the command itself, so
    refusing it would cost the documented `curl /api/push` workflow and buy
    nothing.
    """
    status, _ = SRV.request("POST", "/api/push", body='{"text":"hello"}')
    assert status == 200, f"curl push returned {status}"

    status, _ = SRV.request("POST", "/api/backend", body='{"backend":"hermes"}')
    assert status == 200, f"curl backend read returned {status}"


def test_static_page_still_serves():
    status, body = SRV.request("GET", "/index.html")
    assert status == 200 and "dialog-right" in body


def test_dotfiles_are_not_served():
    """The document root is the repo, and the repo has a .git in it.

    SimpleHTTPRequestHandler hands out whatever sits under its root. Nothing the
    page loads starts with a dot, so nothing that does is ours to serve — and
    `.git/config` is a working directory listing at minimum.
    """
    for path in ("/.git/config", "/.gitignore", "/./.git/HEAD"):
        status, _ = SRV.request("GET", path)
        assert status == 404, f"{path} returned {status}"


# Planted in __main__ before the server starts; the whole point of the tests
# below is that nothing ever reaches it.
DATA_CANARY = "sk-planted-canary"


def test_percent_encoded_dotfiles_are_not_served():
    """The guard looked at the raw path; SimpleHTTPRequestHandler decodes it.

    `/%2edata` sails past a startswith(".") check and only becomes `.data`
    inside translate_path, by which time the guard has already waved it
    through. That is the keys file, served to anyone who asks.
    """
    for path in ("/%2edata/keys.json", "/%2E%64%61%74%61/keys.json",
                 "/.data/keys.json"):
        status, body = SRV.request("GET", path)
        assert status == 404, f"{path} returned {status}"
        assert DATA_CANARY not in body, f"{path} leaked the keys file"


def test_head_takes_the_same_guard():
    """do_HEAD was never overridden, so the dotfile guard ran for GET only.

    No body to leak, but a 200 plus Content-Length confirms the file exists
    and how big it is. HEAD must walk the same guard GET does.
    """
    for path in ("/.data/keys.json", "/%2edata/keys.json", "/.git/config"):
        status, _ = SRV.request("HEAD", path)
        assert status == 404, f"HEAD {path} returned {status}"

    # And a real file still answers HEAD — the guard is a filter, not a wall.
    status, _ = SRV.request("HEAD", "/style.css")
    assert status == 200, f"HEAD /style.css returned {status}"


def test_boots_through_shape_corrupt_state():
    """State that parses but is the wrong shape used to kill the boot itself.

    A keys.json whose provider id is blank, a direct-state.json holding a
    bare 42, and a providers row that is a string where a dict belongs all
    raised inside the seeding path at import time — the server simply never
    came up. It must boot through each and answer /api/health.
    """
    shapes = [
        ('{"": "sk-x"}', "42"),                      # blank key id, numeric state
        (None, '{"providers": {"openai": "junk"}}'),  # state row is not a dict
    ]
    for keys_doc, state_doc in shapes:
        data = tempfile.mkdtemp()
        if keys_doc is not None:
            with open(os.path.join(data, "keys.json"), "w") as fh:
                fh.write(keys_doc)
        with open(os.path.join(data, "direct-state.json"), "w") as fh:
            fh.write(state_doc)
        # A provider pinned by the environment makes health independent of
        # whatever is or is not running on the default upstream port.
        srv = Server(extra_env={
            "VERA_DATA_DIR": data,
            "HERMES_BACKEND": "direct",
            "HERMES_DIRECT_URL": "http://127.0.0.1:1/v1",
            "HERMES_DIRECT_KEY": "sk-shape-demo",
        })
        try:
            status, body = srv.request("GET", "/api/health")
            assert status == 200, \
                f"corrupt state {state_doc!r}: /api/health {status} {body[:200]}"
        finally:
            srv.stop()


def test_the_working_folder_can_only_be_a_folder():
    """/api/backend accepts a cwd, and it is a path an agent then runs in."""
    status, body = SRV.request("POST", "/api/backend",
                               body='{"cwd":"/nowhere/that/exists"}')
    assert status == 400, f"a missing folder was accepted ({status})"
    assert "Not a folder" in body, body

    status, body = SRV.request("POST", "/api/backend", body='{"cwd":"~"}')
    assert status == 200, f"home was refused ({status}): {body}"
    assert json.loads(body)["cwd"] == os.path.expanduser("~"), body


if __name__ == "__main__":
    # The file the encoded-path and HEAD tests try to read. Restored afterwards
    # if a real one was there — a developer's web-panel keys are not ours to
    # delete just because a test wanted a canary.
    planted = os.path.join(HERE, ".data", "keys.json")
    prior = None
    if os.path.exists(planted):
        with open(planted) as fh:
            prior = fh.read()
    os.makedirs(os.path.dirname(planted), exist_ok=True)
    with open(planted, "w") as fh:
        fh.write(json.dumps({"canary": DATA_CANARY}))
    SRV = Server()
    try:
        tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
        failed = 0
        for t in tests:
            try:
                t()
                print(f"ok   {t.__name__}")
            except Exception as e:  # noqa: BLE001
                failed += 1
                print(f"FAIL {t.__name__}: {type(e).__name__}: {e}")
        print(f"\n{len(tests) - failed}/{len(tests)} passed")
        sys.exit(1 if failed else 0)
    finally:
        SRV.stop()
        if prior is None:
            os.unlink(planted)
        else:
            with open(planted, "w") as fh:
                fh.write(prior)
