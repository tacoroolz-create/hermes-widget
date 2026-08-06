"""Claude Code as a chat backend, speaking OpenAI chat-completions on the wire.

Kept out of serve.py on purpose: the Hermes path is the default and must not
change shape because this exists. serve.py imports `StreamTranslator` and
`ClaudeProcess` and nothing else; delete this file and the Hermes proxy still
runs.

The wire format the page speaks is OpenAI SSE (app.js reads
`choices[0].delta.content` and `.tool_calls`). The CLI speaks its own
newline-delimited stream-json. This module is the adapter between them.

Shapes here were recorded from a real `claude -p` run, not inferred — see
tests/fixtures/*.jsonl, which are the actual traces the tests replay.
"""

from __future__ import annotations

import json
import os
import queue
import shutil
import subprocess
import threading
import time
import uuid


# ── stream-json → OpenAI SSE ──────────────────────────────────────────────────

# `system` events carry hooks, MCP status, thinking-token counts and turn
# summaries. None of them are conversation, and one of them (hook_response)
# can be kilobytes of unrelated prose.
def _openai_chunk(model: str, cid: str, delta: dict, finish: str | None = None) -> dict:
    return {
        "id": cid,
        "object": "chat.completion.chunk",
        "created": int(time.time()),
        "model": model,
        "choices": [{"index": 0, "delta": delta, "finish_reason": finish}],
    }


class StreamTranslator:
    """Feed it stream-json events, get OpenAI chunk dicts back.

    Stateful for three reasons, each learned from a real trace:

    1. One request is many assistant messages. The agentic loop emits
       message_start/message_stop per tool round-trip, and `index` restarts at
       0 each time. Emitting finish_reason on message_stop would end the reply
       at the first tool call, so finish waits for the `result` event, and tool
       calls get a monotonic index of our own.
    2. Both `stream_event` deltas and a whole `assistant` message arrive for
       the same text. Only the deltas are translated; the assistant message is
       the same words a second time.
    3. thinking_delta and signature_delta are not reply text. The signature is
       an opaque crypto blob and would render as garbage in the chat.
    """

    def __init__(self, model: str = "claude-code") -> None:
        self.model = model
        self.id = "chatcmpl-" + uuid.uuid4().hex[:24]
        self.session_id: str | None = None
        self._tool_slot: dict[int, int] = {}  # per-message block index → our index
        self._next_slot = 0
        self._done = False

    def feed(self, event: dict) -> list[dict]:
        """Translate one stream-json event into zero or more OpenAI chunks."""
        kind = event.get("type")

        if kind == "system":
            # init carries the session id, which is what --resume needs later.
            if event.get("subtype") == "init" and event.get("session_id"):
                self.session_id = event["session_id"]
            return []

        if kind == "result":
            if self._done:
                return []
            self._done = True
            if event.get("session_id"):
                self.session_id = event["session_id"]
            # is_error results still carry text in `result`; surface it rather
            # than ending the turn with a silent empty bubble.
            out = []
            if event.get("is_error") and event.get("result"):
                out.append(_openai_chunk(self.model, self.id,
                                         {"content": f"\n\n⚠ {event['result']}"}))
            out.append(_openai_chunk(self.model, self.id, {}, finish="stop"))
            return out

        if kind != "stream_event":
            # assistant / user (tool_result) — already covered by the deltas.
            return []

        ev = event.get("event") or {}
        etype = ev.get("type")

        if etype == "message_start":
            # New assistant message inside the same reply: block indexes are
            # about to restart from 0, so drop the old mapping.
            self._tool_slot.clear()
            return []

        if etype == "content_block_start":
            block = ev.get("content_block") or {}
            if block.get("type") != "tool_use":
                return []
            slot = self._next_slot
            self._next_slot += 1
            self._tool_slot[ev.get("index")] = slot
            return [_openai_chunk(self.model, self.id, {"tool_calls": [{
                "index": slot,
                "id": block.get("id", ""),
                "type": "function",
                "function": {"name": block.get("name", ""), "arguments": ""},
            }]})]

        if etype == "content_block_delta":
            delta = ev.get("delta") or {}
            dtype = delta.get("type")
            if dtype == "text_delta":
                text = delta.get("text", "")
                return [_openai_chunk(self.model, self.id, {"content": text})] if text else []
            if dtype == "input_json_delta":
                slot = self._tool_slot.get(ev.get("index"))
                if slot is None:
                    return []
                return [_openai_chunk(self.model, self.id, {"tool_calls": [{
                    "index": slot,
                    "function": {"arguments": delta.get("partial_json", "")},
                }]})]
            # thinking_delta, signature_delta: not reply text.
            return []

        return []


def sse(chunk: dict) -> bytes:
    return b"data: " + json.dumps(chunk, separators=(",", ":")).encode() + b"\n\n"


SSE_DONE = b"data: [DONE]\n\n"


# ── the CLI process ───────────────────────────────────────────────────────────

def find_claude() -> str | None:
    """Locate the claude binary.

    A .app launched from Finder gets a minimal PATH that does not include
    ~/.local/bin, which is where the native installer puts it. Same problem
    ProxyProcess.findPython() already solves for python3, same shape of fix.
    """
    candidates = [
        os.path.expanduser("~/.local/bin/claude"),
        "/opt/homebrew/bin/claude",
        "/usr/local/bin/claude",
    ]
    for path in candidates:
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return shutil.which("claude")


class Busy(RuntimeError):
    """Another turn is already in flight on the single CLI conversation."""


class Truncated(RuntimeError):
    """The CLI stopped talking before finishing its turn."""


# A turn can legitimately run long — an agentic loop with many tool calls is
# still working. This is the point at which silence means wedged, not busy.
TURN_TIMEOUT = float(os.environ.get("HERMES_CLAUDE_TIMEOUT", "600"))

# How long a second caller waits for the conversation before being told no.
# Short on purpose: the answer is "you already have a turn running", and
# discovering that quickly beats discovering it eventually.
BUSY_TIMEOUT = 2.0


class ClaudeProcess:
    """A single long-lived `claude -p` reading stream-json from stdin.

    One process for the life of the widget, not one per message: a cold start
    costs over a second and replays every SessionStart hook, and a measured
    second turn on a warm process skips that entirely.

    Three locks' worth of care, all of it learned from a review that broke the
    first version:

    * The *turn* lock serialises conversation, because the CLI holds exactly
      one. It is never held by anything that isn't a turn — an earlier version
      let `stop()` block on it, so switching backends mid-reply hung until the
      reply finished, which is precisely when a user reaches for the switch.
    * The *handle* lock protects the process reference, and is held only long
      enough to read or swap it.
    * `session_id` outlives the process on purpose. Killing the CLI and
      respawning with --resume keeps the conversation; throwing away the id
      loses it silently, which is what made an earlier `stop_claude()` a
      conversation-shredder rather than a pause.
    """

    def __init__(self, cwd: str, permission_mode: str = "bypassPermissions") -> None:
        self.cwd = os.path.expanduser(cwd)
        self.permission_mode = permission_mode
        self.session_id: str | None = None
        self._proc: subprocess.Popen | None = None
        self._lines: queue.SimpleQueue | None = None
        self._turn_lock = threading.Lock()
        self._handle_lock = threading.Lock()

    def _args(self, binary: str) -> list[str]:
        args = [
            binary, "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--permission-mode", self.permission_mode,
            # Only MCP servers we were explicitly given. Without this the CLI
            # dials every configured server on startup, several of which want
            # an OAuth flow that cannot happen inside a desktop pet.
            "--strict-mcp-config",
        ]
        if self.session_id:
            args += ["--resume", self.session_id]
        return args

    def start(self) -> None:
        # Reap whatever is already running first. An earlier version swapped
        # self._proc without stopping the old one, so a failed stdin write —
        # which respawns — orphaned a live agent that nothing held a handle to
        # any more. It survived quitting the widget, still running with
        # permission checks bypassed against the working directory.
        self.stop()

        binary = find_claude()
        if not binary:
            raise FileNotFoundError(
                "The `claude` CLI was not found. Install Claude Code, or if it is "
                "installed, it is somewhere this app does not look."
            )
        if not os.path.isdir(self.cwd):
            raise NotADirectoryError(f"Working directory does not exist: {self.cwd}")

        proc = subprocess.Popen(
            self._args(binary),
            cwd=self.cwd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )
        lines: queue.SimpleQueue = queue.SimpleQueue()

        # A reader thread rather than iterating stdout directly, so a wedged
        # CLI is a queue timeout instead of a blocked read nothing can
        # interrupt. Same SimpleQueue-per-consumer shape serve.py already uses
        # for push listeners.
        def pump(stream, sink) -> None:
            try:
                for line in stream:
                    sink.put(line)
            except (ValueError, OSError):
                pass  # stream closed under us by stop()
            finally:
                sink.put(None)  # EOF sentinel

        threading.Thread(target=pump, args=(proc.stdout, lines), daemon=True).start()

        with self._handle_lock:
            self._proc, self._lines = proc, lines

    def stop(self) -> None:
        """Kill the CLI. Safe to call during a turn, and never waits for one.

        A turn in flight sees its queue hit EOF and unwinds on its own. The
        session id is kept, so the next turn resumes the same conversation.
        """
        with self._handle_lock:
            proc, self._proc, self._lines = self._proc, None, None
        if proc and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()

    def alive(self) -> bool:
        with self._handle_lock:
            return self._proc is not None and self._proc.poll() is None

    def ask(self, text: str):
        """Send one user message; yield stream-json events until the result.

        Raises Busy if a turn is already running, Truncated if the CLI stops
        without finishing, TimeoutError if it goes silent for TURN_TIMEOUT.
        """
        if not self._turn_lock.acquire(timeout=BUSY_TIMEOUT):
            raise Busy("She is still answering the previous message.")
        try:
            yield from self._turn(text)
        finally:
            self._turn_lock.release()

    def _turn(self, text: str):
        if not self.alive():
            self.start()
        with self._handle_lock:
            proc, lines = self._proc, self._lines
        if proc is None or lines is None or proc.stdin is None:
            raise Truncated("The Claude Code process could not be started.")

        payload = json.dumps({"type": "user", "message": {"role": "user", "content": text}})
        try:
            proc.stdin.write(payload + "\n")
            proc.stdin.flush()
        except (BrokenPipeError, OSError):
            # Died between the liveness check and the write. One retry on a
            # fresh process; --resume means the history is still there.
            self.start()
            with self._handle_lock:
                proc, lines = self._proc, self._lines
            if proc is None or lines is None or proc.stdin is None:
                raise Truncated("The Claude Code process could not be restarted.")
            proc.stdin.write(payload + "\n")
            proc.stdin.flush()

        complete = False
        try:
            while True:
                try:
                    line = lines.get(timeout=TURN_TIMEOUT)
                except queue.Empty:
                    raise TimeoutError(
                        f"No output from Claude Code for {TURN_TIMEOUT:.0f}s."
                    ) from None
                if line is None:
                    raise Truncated("Claude Code stopped before finishing its reply.")
                line = line.strip()
                if not line:
                    continue
                try:
                    event = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if event.get("type") == "system" and event.get("subtype") == "init":
                    if event.get("session_id"):
                        self.session_id = event["session_id"]
                if event.get("type") == "result":
                    if event.get("session_id"):
                        self.session_id = event["session_id"]
                    complete = True
                    yield event
                    return
                yield event
        finally:
            # Anything other than a clean finish leaves unread events sitting
            # in the pipe — a caller that hung up mid-stream (page reload,
            # backend switch) most of all. Reading them next turn answers the
            # new question with the old reply, and every turn after that is off
            # by one. Killing the process is the only way to be certain the
            # queue is empty; --resume brings the conversation straight back.
            if not complete:
                self.stop()
