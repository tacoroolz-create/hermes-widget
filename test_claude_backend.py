"""Replay real recorded `claude -p` traces through the translator.

The fixtures in tests/fixtures are actual output from the CLI, not handwritten
approximations, so these fail if the wire format moves under us.

    python3 test_claude_backend.py
"""

import json
import pathlib
import sys

from claude_backend import StreamTranslator, find_claude

FIXTURES = pathlib.Path(__file__).parent / "tests" / "fixtures"


def replay(name):
    """Run a fixture through the translator, return (text, tool_calls, chunks)."""
    tr = StreamTranslator()
    text = ""
    tools = {}
    chunks = []
    for line in (FIXTURES / name).read_text().splitlines():
        if not line.strip():
            continue
        for chunk in tr.feed(json.loads(line)):
            chunks.append(chunk)
            delta = chunk["choices"][0]["delta"]
            text += delta.get("content", "")
            for tc in delta.get("tool_calls", []):
                slot = tools.setdefault(tc["index"], {"name": "", "args": ""})
                fn = tc.get("function", {})
                if fn.get("name"):
                    slot["name"] = fn["name"]
                slot["args"] += fn.get("arguments", "")
    return text, tools, chunks, tr


def test_text_only():
    text, tools, chunks, tr = replay("trace_text.jsonl")

    # The reply arrives once, not twice. Both stream_event deltas and a full
    # assistant message carry these words; translating both would double them.
    assert text == "hello there", repr(text)
    assert not tools, tools

    # Exactly one terminator, and it is last.
    finishes = [c for c in chunks if c["choices"][0]["finish_reason"]]
    assert len(finishes) == 1, finishes
    assert chunks[-1]["choices"][0]["finish_reason"] == "stop"

    assert tr.session_id, "session id must be captured for --resume"


def test_tool_use():
    text, tools, chunks, _ = replay("trace_tool.jsonl")

    # Only the final prose is the reply.
    assert text == "probe.txt contains: `hi from a file`", repr(text)

    # Three tool calls across three separate assistant messages. Block index
    # restarts at 0 each message, so without a monotonic slot these collide
    # into one and the widget shows a single tool call instead of three.
    assert len(tools) == 3, tools
    assert list(tools.keys()) == [0, 1, 2], list(tools.keys())
    assert [t["name"] for t in tools.values()] == ["Bash", "Bash", "Read"]

    # Incremental input_json_delta must reassemble into valid JSON.
    for slot in tools.values():
        parsed = json.loads(slot["args"])
        assert isinstance(parsed, dict) and parsed, parsed

    # The agentic loop emits message_stop per tool round-trip. Ending the
    # completion there would truncate the reply at the first tool call.
    finishes = [c for c in chunks if c["choices"][0]["finish_reason"]]
    assert len(finishes) == 1, f"expected 1 finish, got {len(finishes)}"


def test_thinking_never_leaks():
    """thinking_delta and signature_delta are not reply text."""
    text, _, _, _ = replay("trace_tool.jsonl")
    # The signature blob starts with this; if filtering broke it lands in chat.
    assert "EroCCokBCBAY" not in text
    assert "thinking" not in text.lower()


def test_error_result_surfaces():
    """An is_error result still says something rather than an empty bubble."""
    tr = StreamTranslator()
    chunks = tr.feed({"type": "result", "subtype": "success", "is_error": True,
                      "result": "Failed to authenticate", "session_id": "abc"})
    text = "".join(c["choices"][0]["delta"].get("content", "") for c in chunks)
    assert "Failed to authenticate" in text, text
    assert chunks[-1]["choices"][0]["finish_reason"] == "stop"


def test_result_is_idempotent():
    """A second result event must not emit a second terminator."""
    tr = StreamTranslator()
    first = tr.feed({"type": "result", "subtype": "success"})
    second = tr.feed({"type": "result", "subtype": "success"})
    assert len(first) == 1 and second == []


def test_finds_claude_binary():
    assert find_claude(), "claude CLI not found on this machine"


if __name__ == "__main__":
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    failed = 0
    for t in tests:
        try:
            t()
            print(f"ok   {t.__name__}")
        except AssertionError as e:
            failed += 1
            print(f"FAIL {t.__name__}: {e}")
    print(f"\n{len(tests) - failed}/{len(tests)} passed")
    sys.exit(1 if failed else 0)
