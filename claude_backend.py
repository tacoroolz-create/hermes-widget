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


class ClaudeProcess:
    """A single long-lived `claude -p` reading stream-json from stdin.

    One process for the life of the widget, not one per message: a cold start
    costs over a second and replays every SessionStart hook, and a measured
    second turn on a warm process skips that entirely.

    Conversation state lives in the CLI's own session file on disk, so a
    respawn with --resume keeps the history — this survives the process dying,
    the widget restarting, and a reboot.
    """

    def __init__(self, cwd: str, permission_mode: str = "bypassPermissions",
                 tools: str | None = None) -> None:
        self.cwd = os.path.expanduser(cwd)
        self.permission_mode = permission_mode
        self.tools = tools
        self.session_id: str | None = None
        self._proc: subprocess.Popen | None = None
        self._lock = threading.Lock()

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
        if self.tools is not None:
            args += ["--tools", self.tools]
        if self.session_id:
            args += ["--resume", self.session_id]
        return args

    def start(self) -> None:
        binary = find_claude()
        if not binary:
            raise FileNotFoundError(
                "The `claude` CLI was not found. Install Claude Code, or if it is "
                "installed, it is somewhere this app does not look."
            )
        if not os.path.isdir(self.cwd):
            raise NotADirectoryError(f"Working directory does not exist: {self.cwd}")

        self._proc = subprocess.Popen(
            self._args(binary),
            cwd=self.cwd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )

    def stop(self) -> None:
        with self._lock:
            proc, self._proc = self._proc, None
        if proc and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()

    def alive(self) -> bool:
        return self._proc is not None and self._proc.poll() is None

    def ask(self, text: str):
        """Send one user message; yield stream-json events until the result.

        Serialised: the CLI holds one conversation, so two overlapping asks
        would interleave into the same session. app.js already blocks input
        while streaming, so the lock is a backstop, not the mechanism.
        """
        with self._lock:
            if not self.alive():
                self.start()
            proc = self._proc
            assert proc is not None and proc.stdin is not None and proc.stdout is not None

            payload = {"type": "user", "message": {"role": "user", "content": text}}
            try:
                proc.stdin.write(json.dumps(payload) + "\n")
                proc.stdin.flush()
            except (BrokenPipeError, OSError):
                # Died between the liveness check and the write. One retry on a
                # fresh process; --resume means the history is still there.
                self.start()
                proc = self._proc
                assert proc is not None and proc.stdin is not None
                proc.stdin.write(json.dumps(payload) + "\n")
                proc.stdin.flush()

            for line in proc.stdout:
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
                yield event
                if event.get("type") == "result":
                    return
