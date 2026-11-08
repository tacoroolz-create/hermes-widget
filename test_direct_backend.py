"""The BYOK translation layer.

The openai/ollama path is a pass-through and needs little checking. The
Anthropic path rewrites both directions, and every assertion here is a shape
that silently produces an empty reply if it drifts.
"""

import json
import unittest

import direct_backend as d


class Routing(unittest.TestCase):
    def cfg(self, **kw):
        c = d.Config()
        c.update(**kw)
        return c

    def test_openai_base_already_ending_in_v1_is_not_doubled(self):
        c = self.cfg(kind="openai", base="https://api.openai.com/v1", key="sk-x")
        self.assertEqual(
            d.target_url(c, "/v1/chat/completions"),
            "https://api.openai.com/v1/chat/completions",
        )

    def test_a_base_without_v1_keeps_the_pages_path(self):
        c = self.cfg(kind="openai", base="https://example.test", key="sk-x")
        self.assertEqual(
            d.target_url(c, "/v1/chat/completions"),
            "https://example.test/v1/chat/completions",
        )

    def test_a_trailing_slash_does_not_double_up(self):
        c = self.cfg(kind="openai", base="https://api.groq.com/openai/v1/", key="k")
        self.assertEqual(
            d.target_url(c, "/v1/models"), "https://api.groq.com/openai/v1/models"
        )

    def test_anthropic_is_rewritten_to_messages(self):
        c = self.cfg(kind="anthropic", key="sk-ant")
        self.assertEqual(
            d.target_url(c, "/v1/chat/completions"),
            "https://api.anthropic.com/v1/messages",
        )

    def test_switching_kind_repoints_the_base(self):
        c = self.cfg(kind="openai", base="https://api.openai.com/v1")
        c.update(kind="ollama")
        self.assertEqual(c.base, "http://127.0.0.1:11434/v1")

    def test_headers_differ_by_kind(self):
        openai = d.headers_for(self.cfg(kind="openai", base="x", key="sk-x"))
        self.assertEqual(openai["Authorization"], "Bearer sk-x")
        self.assertNotIn("x-api-key", openai)

        ant = d.headers_for(self.cfg(kind="anthropic", key="sk-ant"))
        self.assertEqual(ant["x-api-key"], "sk-ant")
        self.assertEqual(ant["anthropic-version"], d.ANTHROPIC_VERSION)
        self.assertNotIn("Authorization", ant)

    def test_ollama_is_ready_without_a_key(self):
        self.assertTrue(self.cfg(kind="ollama").ready)

    def test_openai_is_not_ready_without_a_key(self):
        self.assertFalse(self.cfg(kind="openai", base="https://x/v1").ready)

    def test_the_key_is_never_in_the_snapshot(self):
        # The snapshot is what /api/direct returns to the page.
        snap = self.cfg(kind="openai", base="https://x/v1", key="sk-secret").snapshot()
        self.assertNotIn("sk-secret", json.dumps(snap))
        self.assertTrue(snap["hasKey"])


class RequestTranslation(unittest.TestCase):
    def to_anthropic(self, payload):
        c = d.Config()
        c.update(kind="anthropic", key="k", model="claude-opus-5")
        return json.loads(d.translate_request(json.dumps(payload).encode(), c))

    def test_system_messages_are_hoisted(self):
        out = self.to_anthropic(
            {
                "messages": [
                    {"role": "system", "content": "be brief"},
                    {"role": "user", "content": "hello"},
                ]
            }
        )
        self.assertEqual(out["system"], "be brief")
        self.assertEqual(out["messages"], [{"role": "user", "content": "hello"}])

    def test_several_system_messages_are_joined_not_dropped(self):
        out = self.to_anthropic(
            {
                "messages": [
                    {"role": "system", "content": "one"},
                    {"role": "system", "content": "two"},
                    {"role": "user", "content": "hi"},
                ]
            }
        )
        self.assertEqual(out["system"], "one\n\ntwo")

    def test_max_tokens_is_always_present(self):
        # Anthropic rejects a request without it; the page sends 0 for "no limit".
        for sent in ({}, {"max_tokens": 0}, {"max_tokens": None}):
            out = self.to_anthropic({"messages": [{"role": "user", "content": "x"}], **sent})
            self.assertEqual(out["max_tokens"], d.ANTHROPIC_DEFAULT_MAX_TOKENS)
        out = self.to_anthropic({"messages": [{"role": "user", "content": "x"}], "max_tokens": 99})
        self.assertEqual(out["max_tokens"], 99)

    def test_adjacent_same_role_turns_are_merged(self):
        out = self.to_anthropic(
            {
                "messages": [
                    {"role": "user", "content": "a"},
                    {"role": "user", "content": "b"},
                ]
            }
        )
        self.assertEqual(out["messages"], [{"role": "user", "content": "a\n\nb"}])

    def test_a_leading_assistant_turn_is_dropped(self):
        out = self.to_anthropic(
            {
                "messages": [
                    {"role": "assistant", "content": "hi there"},
                    {"role": "user", "content": "hello"},
                ]
            }
        )
        self.assertEqual(out["messages"][0]["role"], "user")

    def test_block_form_content_is_flattened(self):
        out = self.to_anthropic(
            {"messages": [{"role": "user", "content": [{"type": "text", "text": "hi"}]}]}
        )
        self.assertEqual(out["messages"][0]["content"], "hi")

    def test_the_configured_model_wins_over_the_pages(self):
        out = self.to_anthropic(
            {"model": "whatever-the-page-had", "messages": [{"role": "user", "content": "x"}]}
        )
        self.assertEqual(out["model"], "claude-opus-5")

    def test_openai_drops_a_zero_max_tokens(self):
        c = d.Config()
        c.update(kind="openai", base="https://x/v1", key="k", model="gpt-x")
        out = json.loads(
            d.translate_request(json.dumps({"max_tokens": 0, "messages": []}).encode(), c)
        )
        self.assertNotIn("max_tokens", out)
        self.assertEqual(out["model"], "gpt-x")


class StreamTranslation(unittest.TestCase):
    def drain(self, raw: bytes, chunk_size=None):
        """Feed the stream, optionally in fixed-size pieces to prove that the
        line buffering holds when a read lands mid-event."""
        s = d.AnthropicStream("claude-opus-5")
        out = b""
        if chunk_size is None:
            out += s.feed(raw)
        else:
            for i in range(0, len(raw), chunk_size):
                out += s.feed(raw[i : i + chunk_size])
        out += s.finish()
        return out.decode()

    SAMPLE = (
        b'event: message_start\n'
        b'data: {"type":"message_start","message":{"id":"msg_1","model":"claude-opus-5"}}\n\n'
        b'event: content_block_delta\n'
        b'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Hel"}}\n\n'
        b'event: content_block_delta\n'
        b'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"lo"}}\n\n'
        b'event: message_delta\n'
        b'data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}\n\n'
        b'event: message_stop\n'
        b'data: {"type":"message_stop"}\n\n'
    )

    def texts(self, out: str):
        found = []
        for line in out.splitlines():
            if not line.startswith("data: ") or line == "data: [DONE]":
                continue
            body = json.loads(line[6:])
            delta = body.get("choices", [{}])[0].get("delta", {})
            if "content" in delta:
                found.append(delta["content"])
        return found

    def test_the_text_comes_through_in_order(self):
        self.assertEqual(self.texts(self.drain(self.SAMPLE)), ["Hel", "lo"])

    def test_it_ends_with_done(self):
        self.assertTrue(self.drain(self.SAMPLE).rstrip().endswith("data: [DONE]"))

    def test_only_one_done_is_emitted(self):
        self.assertEqual(self.drain(self.SAMPLE).count("[DONE]"), 1)

    def test_the_id_and_model_come_from_message_start(self):
        first = json.loads(self.drain(self.SAMPLE).splitlines()[0][6:])
        self.assertEqual(first["id"], "msg_1")
        self.assertEqual(first["model"], "claude-opus-5")
        self.assertEqual(first["choices"][0]["delta"], {"role": "assistant"})

    def test_a_stream_split_mid_line_still_translates(self):
        # A 4 KiB socket read routinely lands in the middle of an SSE line.
        for size in (1, 3, 17, 64):
            self.assertEqual(
                self.texts(self.drain(self.SAMPLE, chunk_size=size)),
                ["Hel", "lo"],
                f"broke at chunk size {size}",
            )

    def test_stop_reason_is_mapped(self):
        out = self.drain(self.SAMPLE)
        reasons = [
            json.loads(line[6:])["choices"][0]["finish_reason"]
            for line in out.splitlines()
            if line.startswith("data: ") and line != "data: [DONE]"
        ]
        self.assertIn("stop", reasons)

    def test_max_tokens_maps_to_length(self):
        raw = (
            b'event: message_delta\n'
            b'data: {"delta":{"stop_reason":"max_tokens"}}\n\n'
            b'event: message_stop\ndata: {}\n\n'
        )
        self.assertIn('"finish_reason": "length"', self.drain(raw))

    def test_an_error_event_becomes_an_error_chunk_and_terminates(self):
        raw = (
            b'event: error\n'
            b'data: {"type":"error","error":{"type":"overloaded_error","message":"slow down"}}\n\n'
        )
        out = self.drain(raw)
        self.assertIn("slow down", out)
        self.assertEqual(out.count("[DONE]"), 1)

    def test_a_truncated_stream_still_terminates(self):
        # The provider hung up mid-reply. Without a [DONE] the page's reader
        # never resolves and the chat sits on a spinner forever.
        out = self.drain(self.SAMPLE[:120])
        self.assertTrue(out.rstrip().endswith("data: [DONE]"))

    def test_unparseable_data_is_skipped_not_fatal(self):
        raw = b'event: content_block_delta\ndata: {not json\n\n' + self.SAMPLE
        self.assertEqual(self.texts(self.drain(raw)), ["Hel", "lo"])


class NonStreaming(unittest.TestCase):
    def test_the_reply_takes_the_openai_shape(self):
        out = d.translate_nonstreaming(
            {
                "id": "msg_2",
                "model": "claude-opus-5",
                "content": [{"type": "text", "text": "hi"}],
                "usage": {"input_tokens": 3, "output_tokens": 4},
            }
        )
        self.assertEqual(out["choices"][0]["message"]["content"], "hi")
        self.assertEqual(out["choices"][0]["message"]["role"], "assistant")
        self.assertEqual(out["usage"]["total_tokens"], 7)


def test_provider_catalog():
    cat = d.provider_catalog()
    ids = [p["id"] for p in cat]
    assert ids == ["openrouter", "ollama-cloud", "xai",
                   "ollama", "openai", "anthropic"], ids
    by_id = {p["id"]: p for p in cat}
    assert by_id["openrouter"]["kind"] == "openai"
    assert by_id["openrouter"]["base"] == "https://openrouter.ai/api/v1"
    assert by_id["openrouter"]["needsKey"] is True
    assert "openrouter.ai/keys" in by_id["openrouter"]["keyURL"]
    assert by_id["ollama-cloud"]["kind"] == "openai"
    assert by_id["ollama-cloud"]["base"] == "https://ollama.com/v1"
    assert by_id["ollama-cloud"]["needsKey"] is True
    assert by_id["xai"]["base"] == "https://api.x.ai/v1"
    assert by_id["xai"]["modelsPath"] == "/models"
    assert by_id["ollama"]["needsKey"] is False
    assert by_id["openai"]["base"] == ""
    for p in cat:
        assert "key" not in p and "Authorization" not in str(p)


def test_provider_catalog_full():
    by_id = {p["id"]: p for p in d.provider_catalog()}
    assert by_id["anthropic"]["base"] == "https://api.anthropic.com"
    assert by_id["anthropic"]["needsKey"] is True
    assert by_id["anthropic"]["modelsPath"] == ""
    assert by_id["anthropic"]["contextDefault"] == 200000
    assert by_id["ollama"]["base"] == "http://127.0.0.1:11434/v1"
    assert by_id["xai"]["contextDefault"] == 131072
    assert by_id["openrouter"]["contextDefault"] == 131072


def test_provider_lookup():
    p = d.provider("openrouter")
    assert p is not None and p["id"] == "openrouter"
    assert p["base"] == "https://openrouter.ai/api/v1"
    assert d.provider("no-such-id") is None


def test_provider_result_is_a_copy():
    p = d.provider("openrouter")
    assert p is not None
    p["base"] = "X"
    assert d.provider("openrouter")["base"] == "https://openrouter.ai/api/v1"
    assert all(q.get("base") != "X" for q in d.PROVIDERS)
    cat = d.provider_catalog()
    assert {q["id"]: q for q in cat}["openrouter"]["base"] == \
        "https://openrouter.ai/api/v1"


def test_provider_catalog_copy_isolation():
    cat = d.provider_catalog()
    n = len(cat)
    first_base = cat[0]["base"]
    cat[0]["base"] = "corrupted"
    cat.append({"id": "bogus"})
    fresh = d.provider_catalog()
    assert len(fresh) == n
    assert fresh[0]["base"] == first_base
    assert all(p["id"] != "bogus" for p in fresh)


class ProviderCatalog(unittest.TestCase):
    def test_provider_catalog(self):
        test_provider_catalog()

    def test_provider_catalog_full(self):
        test_provider_catalog_full()

    def test_provider_lookup(self):
        test_provider_lookup()

    def test_provider_result_is_a_copy(self):
        test_provider_result_is_a_copy()

    def test_provider_catalog_copy_isolation(self):
        test_provider_catalog_copy_isolation()


def test_provider_slots():
    import direct_backend as db
    c = db.Config()
    c.update(provider="openrouter", key="k-or", model="deepseek/deepseek-chat-v3.1")
    c.update(provider="xai", key="k-xai", model="grok-4-fast")
    assert c.active_provider == "xai"
    snap = c.snapshot()
    assert snap["provider"] == "xai" and snap["model"] == "grok-4-fast"
    assert snap["base"] == "https://api.x.ai/v1"
    c.update(provider="openrouter")
    snap = c.snapshot()
    assert snap["provider"] == "openrouter"
    assert snap["model"] == "deepseek/deepseek-chat-v3.1"
    assert snap["hasKey"] is True
    lst = c.providers_state()
    orr = next(p for p in lst if p["id"] == "openrouter")
    assert orr["hasKey"] is True and "key" not in orr
    xai = next(p for p in lst if p["id"] == "xai")
    assert xai["active"] is False
    c.update(provider="openai", base="https://example.com/v1", key="k", model="m")
    assert c.snapshot()["base"] == "https://example.com/v1"


def test_legacy_update_maps_to_generic_slot():
    import direct_backend as db
    c = db.Config()
    c.update(kind="openai", base="https://x/v1", key="k", model="m")   # old call shape
    assert c.snapshot()["provider"] == "openai" and c.ready
    assert c.model == "m" and c.base == "https://x/v1"  # attribute access preserved
    c2 = db.Config()
    c2.update(kind="ollama")          # old default-base behavior must survive
    assert c2.ready and c2.base == "http://127.0.0.1:11434/v1"
    c3 = db.Config()
    c3.update(kind="anthropic")       # anthropic default base must survive
    assert c3.base == "https://api.anthropic.com"


class ProviderSlots(unittest.TestCase):
    def test_provider_slots(self):
        test_provider_slots()

    def test_legacy_update_maps_to_generic_slot(self):
        test_legacy_update_maps_to_generic_slot()

    def test_legacy_partial_update_keeps_custom_base(self):
        c = d.Config()
        c.update(kind="openai", base="https://x/v1", key="k", model="m")
        c.update(kind="openai", model="m2")          # no base: must NOT wipe it
        self.assertEqual(c.base, "https://x/v1")
        self.assertTrue(c.ready)
        self.assertEqual(c.model, "m2")


class RequestSnapshot(unittest.TestCase):
    def test_request_snapshot_has_exactly_the_request_fields(self):
        c = d.Config()
        c.update(provider="xai", key="sk-xai-secret", model="grok-4-fast")
        snap = c.request_snapshot()
        # Unlike snapshot() this DOES carry the key — it is the assembly view
        # for a request about to leave the machine, never sent to the page.
        self.assertEqual(snap, {"kind": "openai", "base": "https://api.x.ai/v1",
                                "key": "sk-xai-secret", "model": "grok-4-fast"})

    def test_assembly_helpers_take_the_snapshot_directly(self):
        # The race this closes: target_url(), headers_for() and
        # translate_request() each took the lock separately, so a provider
        # switch landing mid-assembly could send A's URL with B's key. One
        # snapshot is one provider, end to end.
        c = d.Config()
        c.update(provider="openrouter", key="sk-or-secret")
        c.update(provider="anthropic", key="sk-ant")
        snap = c.request_snapshot()
        self.assertEqual(d.headers_for(snap)["x-api-key"], "sk-ant")
        self.assertEqual(
            d.target_url(snap, "/v1/chat/completions"),
            "https://api.anthropic.com/v1/messages",
        )
        out = json.loads(d.translate_request(
            json.dumps({"messages": [{"role": "user", "content": "hi"}]}).encode(),
            snap))
        self.assertNotIn("sk-or-secret", json.dumps(snap))

    def test_slot_snapshot_reads_a_named_provider(self):
        c = d.Config()
        c.update(provider="openrouter", key="sk-or", model="m-or")
        c.update(provider="xai", key="sk-xai", model="grok-4-fast")
        snap = c.slot_snapshot("openrouter")   # not the active one
        self.assertEqual(snap, {"kind": "openai",
                                "base": "https://openrouter.ai/api/v1",
                                "key": "sk-or", "model": "m-or"})
        self.assertEqual(c.active_provider, "xai", "reading a slot moved active")


class ProviderNormalization(unittest.TestCase):
    def test_provider_id_is_stripped(self):
        c = d.Config()
        c.update(provider="  xai  ", key="k")
        self.assertEqual(c.active_provider, "xai")
        self.assertEqual(c.snapshot()["provider"], "xai")

    def test_blank_provider_id_is_rejected(self):
        c = d.Config()
        for blank in ("", "   ", "\t\n"):
            with self.assertRaises(ValueError):
                c.update(provider=blank)
        self.assertEqual(c.active_provider, "openai", "a refused update moved state")


if __name__ == "__main__":
    unittest.main(verbosity=2)
