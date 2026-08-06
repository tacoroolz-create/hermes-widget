"""Regression tests for the process lifecycle bugs an independent review found.

Each test here corresponds to a defect that was reproduced in the first version
of ClaudeProcess. They drive a stub CLI rather than the real one, so they are
fast, offline, and free.

    python3 test_claude_lifecycle.py
"""

import json
import os
import pathlib
import subprocess
import sys
import tempfile
import threading
import time

import claude_backend
from claude_backend import Busy, ClaudeProcess, Truncated

HERE = pathlib.Path(__file__).parent

# A stand-in for `claude -p`. Reads stream-json user messages on stdin and
# answers in the same envelope shape, with knobs for the failure modes.
STUB = r'''
import json, os, sys, time
mode = os.environ.get("STUB_MODE", "normal")
sid = os.environ.get("STUB_SESSION", "session-1")
resumed = "--resume" in sys.argv
def emit(obj):
    sys.stdout.write(json.dumps(obj) + "\n"); sys.stdout.flush()
emit({"type": "system", "subtype": "init", "session_id": sid, "resumed": resumed})
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)["message"]["content"]
    if mode == "stall":
        time.sleep(300)
    if mode == "die":
        sys.exit(1)
    # Two text deltas then a result, mirroring the real envelope shape.
    emit({"type": "stream_event", "event": {"type": "content_block_delta", "index": 0,
          "delta": {"type": "text_delta", "text": "REPLY-TO<" + msg + ">"}}})
    if mode == "trickle":
        time.sleep(0.4)
    emit({"type": "result", "subtype": "success", "session_id": sid, "result": msg})
'''


def make_proc(mode="normal", session="session-1", timeout=None, busy=None):
    """A ClaudeProcess wired to the stub instead of the real CLI."""
    stub_path = pathlib.Path(tempfile.mkdtemp()) / "stub_cli.py"
    stub_path.write_text(STUB)

    proc = ClaudeProcess(cwd=str(HERE), permission_mode="bypassPermissions")
    real_args = proc._args

    def args(_binary):
        # Keep the real flag construction (so --resume is still exercised),
        # just point it at python + the stub.
        built = real_args("claude")
        return [sys.executable, str(stub_path)] + built[1:]

    proc._args = args
    os.environ["STUB_MODE"] = mode
    os.environ["STUB_SESSION"] = session
    if timeout is not None:
        claude_backend.TURN_TIMEOUT = timeout
    if busy is not None:
        claude_backend.BUSY_TIMEOUT = busy
    return proc


def collect(proc, text):
    out = ""
    for event in proc.ask(text):
        if event.get("type") == "stream_event":
            out += event["event"]["delta"].get("text", "")
    return out


def test_normal_turn():
    p = make_proc()
    try:
        assert collect(p, "first") == "REPLY-TO<first>"
        assert collect(p, "second") == "REPLY-TO<second>"
    finally:
        p.stop()


def test_abandoned_turn_does_not_shift_answers():
    """Review #2: the off-by-one.

    Abandoning a stream used to leave its remaining events queued, so the next
    question was answered with the previous question's reply — and every turn
    after that stayed one behind for the rest of the session.
    """
    p = make_proc()
    try:
        stream = p.ask("first")
        next(stream)          # take one event
        stream.close()        # hang up, exactly as a page reload does

        answer = collect(p, "second")
        assert answer == "REPLY-TO<second>", (
            f"got {answer!r} — the previous turn's reply leaked into this one")
    finally:
        p.stop()


def test_stop_during_stream_does_not_block():
    """Review #3: switching backends mid-reply hung until the reply finished.

    stop() must never wait on the turn lock, because the moment a user reaches
    for the switch is usually the moment a reply is in flight.
    """
    p = make_proc(mode="stall")
    try:
        started = threading.Event()

        def hold():
            try:
                for _ in p.ask("stalls forever"):
                    started.set()
            except (Truncated, TimeoutError, Busy):
                pass

        t = threading.Thread(target=hold, daemon=True)
        t.start()
        time.sleep(0.6)  # let the turn get underway

        begin = time.monotonic()
        p.stop()
        elapsed = time.monotonic() - begin
        assert elapsed < 5.0, f"stop() blocked for {elapsed:.1f}s behind a live turn"

        t.join(timeout=5)
        assert not t.is_alive(), "the abandoned turn never unwound"
    finally:
        p.stop()


def test_second_turn_is_refused_not_queued():
    """A concurrent request gets told no quickly instead of hanging."""
    p = make_proc(mode="stall", busy=0.5)
    try:
        threading.Thread(target=lambda: list(_swallow(p.ask("stalls"))), daemon=True).start()
        time.sleep(0.6)

        begin = time.monotonic()
        try:
            list(p.ask("second"))
            raise AssertionError("expected Busy")
        except Busy:
            pass
        elapsed = time.monotonic() - begin
        assert elapsed < 3.0, f"took {elapsed:.1f}s to refuse"
    finally:
        p.stop()


def test_silent_truncation_raises():
    """Review #7: a CLI that dies mid-turn used to end the reply silently."""
    p = make_proc(mode="die")
    try:
        try:
            list(p.ask("hello"))
            raise AssertionError("expected Truncated")
        except Truncated:
            pass
    finally:
        p.stop()


def test_timeout_on_a_wedged_cli():
    """Review #4: no timeout meant one wedged turn wedged everything."""
    p = make_proc(mode="stall", timeout=1.0)
    try:
        begin = time.monotonic()
        try:
            list(p.ask("hello"))
            raise AssertionError("expected TimeoutError")
        except TimeoutError:
            pass
        assert time.monotonic() - begin < 10
    finally:
        p.stop()


def test_backend_round_trip_keeps_the_session():
    """Review #5: --resume never fired, so a backend round trip lost history.

    This exercises serve.stop_claude(), which is where the bug actually was —
    an earlier version of this test poked ClaudeProcess.stop() instead, and a
    re-review showed it passed against the broken code. The old stop() did keep
    session_id; it was stop_claude() dropping the whole object that lost it.
    """
    import serve

    p = make_proc()
    serve._claude_proc = p
    try:
        collect(p, "first")
        assert p.session_id == "session-1", p.session_id

        serve.stop_claude()           # what leaving the claude backend does

        again = serve.claude_process()
        assert again is p, "stop_claude() replaced the object holding session_id"
        assert again.session_id == "session-1", "session id lost on the round trip"

        # Next turn must respawn with --resume carrying that id.
        built = again._args("claude")
        assert "--resume" in built and "session-1" in built, built

        collect(again, "second")      # and must actually work
    finally:
        p.stop()
        serve._claude_proc = None


def test_respawn_does_not_orphan_the_old_process():
    """Re-review #1: the stdin-retry path abandoned a live CLI.

    start() used to overwrite the process handle without stopping the old one,
    so a failed write respawned and lost the only reference to a process still
    running with permission checks bypassed. It outlived the widget.
    """
    p = make_proc()
    try:
        collect(p, "first")
        first = p._proc
        assert first is not None and first.poll() is None

        p.start()                     # what the retry path does
        second = p._proc
        assert second is not first, "start() reused the same process"

        first.wait(timeout=5)
        assert first.poll() is not None, "the previous CLI was left running"
    finally:
        p.stop()


def _swallow(gen):
    try:
        for x in gen:
            yield x
    except (Truncated, TimeoutError, Busy):
        return


if __name__ == "__main__":
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    failed = 0
    for t in tests:
        # Restore defaults between tests; some of them tune the timeouts.
        claude_backend.TURN_TIMEOUT = 600.0
        claude_backend.BUSY_TIMEOUT = 2.0
        try:
            t()
            print(f"ok   {t.__name__}")
        except Exception as e:  # noqa: BLE001
            failed += 1
            print(f"FAIL {t.__name__}: {type(e).__name__}: {e}")
    print(f"\n{len(tests) - failed}/{len(tests)} passed")
    sys.exit(1 if failed else 0)
