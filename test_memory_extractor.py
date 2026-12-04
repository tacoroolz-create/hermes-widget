#!/usr/bin/env python3
"""Structured extraction and its real loopback HTTP route, without a real model."""

import http.client
import json
import os
import sys
import tempfile
import threading
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

TMP = Path(tempfile.mkdtemp(prefix="vera-memory-extractor-"))
os.environ["HERMES_HOME"] = str(TMP)
os.environ["HERMES_PROFILE"] = "memory-test"
os.environ["HERMES_API_URL"] = "http://127.0.0.1:1"
os.environ["VERA_DATA_DIR"] = str(TMP / "data")
sys.path.insert(0, str(Path(__file__).resolve().parent))

import memory_extractor  # noqa: E402
import serve  # noqa: E402


def image_proposal(lane="generate"):
    return {
        "lane": lane,
        "prompt": "A hand-painted map of a wooded lakeside campsite at dawn",
        "caption": "Your camping weekend",
        "reason": "A concrete landscape makes the plan easier to picture",
        "confidence": 0.87,
    }


def check_parser() -> None:
    messages = memory_extractor.build_messages(
        "I'm taking my daughter camping next weekend", "That sounds lovely",
        now=datetime(2027, 1, 2, 3, 4, tzinfo=timezone.utc))
    assert messages[0]["role"] == "system"
    exchange = json.loads(messages[1]["content"])
    assert exchange["local_time"] == "2027-01-02T03:04:00+00:00"
    assert exchange["user"].startswith("I'm taking")
    assert "include_image" not in exchange
    assert 'top-level "image" field' not in messages[0]["content"]

    image_messages = memory_extractor.build_messages(
        "I'm taking my daughter camping next weekend", "That sounds lovely",
        now=datetime(2027, 1, 2, 3, 4, tzinfo=timezone.utc), include_image=True)
    assert json.loads(image_messages[1]["content"])["include_image"] is True
    assert 'top-level "image" field' in image_messages[0]["content"]
    assert "generic stock imagery" in image_messages[0]["content"]

    content = """```json
    {"memories":[{"summary":"Charles is camping with his daughter","kind":"event",
      "importance":9,"confidence":0.93,"topics":["family","camping"],
      "follow_up":{"question":"How was camping?","due_at":"2027-01-11T09:00:00-06:00"}},
      {"summary":"A private health matter","kind":"unknown","confidence":0.8,
       "sensitive":true,"follow_up":{"question":"must not cross"}},
      {"summary":"","kind":"note"}]}
    ```"""
    rows = memory_extractor.parse_content(content)
    assert len(rows) == 2
    assert rows[0]["importance"] == 5 and rows[0]["kind"] == "event"
    assert rows[0]["follow_up"]["due_at"] == "2027-01-11T09:00:00-06:00"
    assert rows[1]["kind"] == "note" and "follow_up" not in rows[1]

    assert memory_extractor.parse_content('{"memories":[]}') == []
    for lane in ("generate", "offer"):
        proposal = image_proposal(lane)
        parsed = memory_extractor.parse_extraction(json.dumps({
            "memories": [], "image": proposal,
        }), include_image=True)
        assert parsed == {"memories": [], "image": proposal}
    assert memory_extractor.parse_extraction(
        '{"memories":[],"image":null}', include_image=True) == {
            "memories": [], "image": None,
        }
    # Providers that predate the image schema remain valid when it is requested.
    assert memory_extractor.parse_extraction(
        '{"memories":[]}', include_image=True) == {"memories": [], "image": None}
    # Legacy parsing neither returns nor validates an unrequested image.
    assert memory_extractor.parse_content(
        '{"memories":[],"image":{"lane":"invalid"}}') == []

    malformed = [
        [],
        {},
        {**image_proposal(), "lane": "decorate"},
        {**image_proposal(), "prompt": ""},
        {**image_proposal(), "caption": 4},
        {**image_proposal(), "reason": None},
        {**image_proposal(), "confidence": True},
        {**image_proposal(), "confidence": -0.1},
        {**image_proposal(), "confidence": 1.1},
        {**image_proposal(), "confidence": float("nan")},
    ]
    for image in malformed:
        try:
            memory_extractor.parse_extraction(json.dumps({
                "memories": [], "image": image,
            }), include_image=True)
            raise AssertionError(f"malformed image was accepted: {image!r}")
        except ValueError:
            pass
    try:
        memory_extractor.parse_extraction(json.dumps({
            "memories": [{"summary": "Private health details", "sensitive": True}],
            "image": image_proposal(),
        }), include_image=True)
        raise AssertionError("an image was accepted alongside sensitive memory")
    except ValueError:
        pass

    try:
        memory_extractor.parse_content("not json")
        raise AssertionError("non-JSON model output was accepted")
    except ValueError:
        pass
    try:
        memory_extractor.completion_text({"choices": []})
        raise AssertionError("empty completion was accepted")
    except ValueError:
        pass
    assert memory_extractor.completion_text({"choices": [{"message": {"content": [
        {"type": "text", "text": '{"memories":[]}'},
    ]}}]}) == '{"memories":[]}'

    phrasing = memory_extractor.build_phrasing_messages(
        "How was camping?", "Charles camped with his daughter", "Vera", "Yes sir! Be confident.")
    phrasing_data = json.loads(phrasing[1]["content"])
    assert phrasing_data["persona"] == "Yes sir! Be confident."
    assert phrasing_data["canonical_follow_up"] == "How was camping?"
    assert memory_extractor.clean_phrase('  "Yes sir! How was camping?"  ', "fallback") \
        == "Yes sir! How was camping?"
    assert memory_extractor.clean_phrase("", "fallback") == "fallback"
    assert memory_extractor.clean_phrase("x" * 1001, "fallback") == "fallback"


class FakeProvider(BaseHTTPRequestHandler):
    seen = None
    image_mode = "omitted"

    def do_POST(self):  # noqa: N802
        length = int(self.headers.get("Content-Length", "0"))
        seen = json.loads(self.rfile.read(length))
        assert isinstance(seen, dict)
        type(self).seen = seen
        request_text = seen["messages"][-1]["content"]
        if "canonical_follow_up" in request_text:
            content = "Yes sir! How was the camping trip?"
        else:
            memory = {
                "summary": "Charles is taking his daughter camping",
                "kind": "event", "importance": 4, "confidence": 0.94,
                "topics": ["family", "camping"],
                "follow_up": {"question": "How was the camping trip?",
                              "due_at": "2027-01-11T09:00:00-06:00"},
            }
            extraction: dict[str, object] = {"memories": [memory]}
            mode = type(self).image_mode
            if mode in ("generate", "offer"):
                extraction["image"] = image_proposal(mode)
            elif mode == "null":
                extraction["image"] = None
            elif mode == "malformed":
                extraction["image"] = {"lane": "generate", "prompt": "A campsite"}
            elif mode == "invalid_lane":
                extraction["image"] = image_proposal("decorate")
            elif mode == "sensitive":
                memory["sensitive"] = True
                extraction["image"] = image_proposal()
            elif mode != "omitted":
                raise AssertionError(f"unknown fake image mode: {mode}")
            content = json.dumps(extraction)
        body = json.dumps({"choices": [{"message": {"role": "assistant", "content": content}}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args: object):
        pass


def check_http_route() -> None:
    provider = ThreadingHTTPServer(("127.0.0.1", 0), FakeProvider)
    threading.Thread(target=provider.serve_forever, daemon=True).start()
    port = provider.server_address[1]
    serve.direct_backend.CONFIG.update(provider="memory-test", kind="ollama",
                                       base=f"http://127.0.0.1:{port}/v1", model="test-model")
    serve.set_backend("direct")
    app = ThreadingHTTPServer(("127.0.0.1", 0), serve.SkinHandler)
    threading.Thread(target=app.serve_forever, daemon=True).start()
    app_port = app.server_address[1]
    try:
        connection = http.client.HTTPConnection("127.0.0.1", app_port, timeout=5)

        def extract(extra=None):
            body = {
                "user": "I'm taking my daughter camping next weekend",
                "assistant": "I hope you have a wonderful time",
            }
            body.update(extra or {})
            connection.request("POST", "/api/memory/extract", body=json.dumps(body),
                               headers={"Content-Type": "application/json"})
            response = connection.getresponse()
            result = json.loads(response.read())
            assert FakeProvider.seen is not None
            return response.status, result, FakeProvider.seen

        FakeProvider.image_mode = "omitted"
        status, result, seen = extract()
        assert status == 200, result
        assert result["memories"][0]["follow_up"]["question"] == "How was the camping trip?"
        assert "image" not in result
        assert seen["model"] == "test-model"
        assert seen["stream"] is False
        assert seen["messages"][0]["role"] == "system"
        assert "camping" in seen["messages"][1]["content"]
        assert "include_image" not in json.loads(seen["messages"][1]["content"])

        status, result, seen = extract({"include_image": False})
        assert status == 200 and "image" not in result
        assert "include_image" not in json.loads(seen["messages"][1]["content"])

        for lane in ("generate", "offer"):
            FakeProvider.image_mode = lane
            status, result, seen = extract({"include_image": True})
            assert status == 200, result
            assert result["image"] == image_proposal(lane)
            assert result["memories"][0]["kind"] == "event"
            provider_exchange = json.loads(seen["messages"][1]["content"])
            assert provider_exchange["include_image"] is True
            assert 'top-level "image" field' in seen["messages"][0]["content"]

        for mode in ("null", "omitted"):
            FakeProvider.image_mode = mode
            status, result, _ = extract({"include_image": True})
            assert status == 200, result
            assert result["image"] is None
            assert result["memories"]

        # Unrequested provider output cannot alter the legacy response contract.
        FakeProvider.image_mode = "invalid_lane"
        status, result, _ = extract({"include_image": False})
        assert status == 200 and "image" not in result

        for mode in ("malformed", "invalid_lane", "sensitive"):
            FakeProvider.image_mode = mode
            status, result, _ = extract({"include_image": True})
            assert status == 502, (mode, result)
            assert "memory extraction failed" in result["error"]

        FakeProvider.image_mode = "omitted"
        status, result, _ = extract({"include_image": "true"})
        assert status == 400 and result["error"] == "include_image must be a boolean"

        connection.request("POST", "/api/memory/phrase", body=json.dumps({
            "question": "How was the camping trip?",
            "summary": "Charles camped with his daughter",
            "character": "Vera",
            "persona": "Highly competent. Answer with a powerful Yes sir!",
        }), headers={"Content-Type": "application/json"})
        response = connection.getresponse()
        phrase = json.loads(response.read())
        assert response.status == 200 and phrase["text"] == "Yes sir! How was the camping trip?"
        assert FakeProvider.seen is not None
        phrasing_request = FakeProvider.seen
        assert phrasing_request["max_tokens"] == 180
        assert "powerful Yes sir!" in phrasing_request["messages"][1]["content"]

        # Cross-site pages cannot use the loopback endpoint to spend model calls.
        connection.request("POST", "/api/memory/extract", body=json.dumps({
            "user": "private", "assistant": "reply",
        }), headers={"Content-Type": "application/json", "Origin": "https://evil.example"})
        assert connection.getresponse().status == 403

        connection.request("POST", "/api/memory/extract", body=json.dumps({"user": "missing reply"}))
        assert connection.getresponse().status == 400
        connection.close()
    finally:
        app.shutdown()
        app.server_close()
        provider.shutdown()
        provider.server_close()


check_parser()
check_http_route()
print("ok — memory extraction, hybrid image proposals, strict validation, backward compatibility, live routes")
