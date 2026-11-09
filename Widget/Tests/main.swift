// The two pure functions in Voice.swift — wake word extraction and the
// markdown strip. Everything else in there is microphone and speaker, which
// only a human with both can check.
//
//   swiftc -o build/voice_test Widget/Sources/Voice.swift Widget/Sources/AudioDevice.swift \
//       Widget/Sources/SpeechService.swift Widget/Sources/Voicebox.swift Widget/Tests/main.swift && build/voice_test

// Not addressed to her.
assert(Voice.command(in: "so I said to him, hermes is a courier") == nil)
assert(Voice.command(in: "hey there") == nil)

// Addressed, in the spellings the recogniser actually returns.
assert(Voice.command(in: "Hey Hermes what time is it") == "what time is it")
assert(Voice.command(in: "hey, Hermès, run the tests.") == "run the tests")
assert(Voice.command(in: "Hey Herme's summarise this") == "summarise this")

// Wake word with nothing after it is not a command — the caller drops empties.
assert(Voice.command(in: "hey hermes") == "")

// A false start: the last wake word wins.
assert(Voice.command(in: "hey hermes uh hey hermes what time is it") == "what time is it")

// --- near-wake: half her name in the tail, no full match ---

assert(Voice.nearWake("the radio said hermez"))
assert(Voice.nearWake("hey"))
// A full match is not a near one — that path pauses instead of ducking.
assert(!Voice.nearWake("hey hermes what time is it"))
// Her name scrolled out of the tail; nobody just said it.
assert(!Voice.nearWake("hermes one two three four five six seven"))
assert(!Voice.nearWake("a perfectly ordinary sentence"))

// A custom phrase, including one-word and three-word ones.
assert(Voice.command(in: "computer what time is it", wake: "computer") == "what time is it")
assert(Voice.command(in: "hey hermes what time is it", wake: "computer") == nil)
assert(Voice.command(in: "okay then vera go", wake: "okay then vera") == "go")
assert(Voice.command(in: "then vera go", wake: "okay then vera") == nil)
// The loose match is the last word only: "vera"/"verah", but not "okay"/"okey".
assert(Voice.command(in: "okay verah go", wake: "okay vera") == "go")
assert(Voice.command(in: "okey vera go", wake: "okay vera") == nil)
// A blank phrase means nothing is a command, rather than everything.
assert(Voice.command(in: "what time is it", wake: "") == nil)

// Markdown out loud.
assert(Voice.plain("**bold** and `code`") == "bold and code")
assert(Voice.plain("# Heading\n- one\n- two") == "Heading\none\ntwo")
assert(Voice.plain("see [the docs](http://x.y)") == "see the docs")
assert(Voice.plain("before\n```\nlet x = 1\n```\nafter") == "before\n (code) \nafter")

// --- splitSentences: a long reply is chunked, not truncated ---
// The bug this guards: a 1200-char cap used to cut her off mid-word ("I can p").
let long = String(repeating: "This is a sentence. ", count: 200)   // 4000 chars
let pieces = Voice.splitSentences(long, max: 1200)
assert(pieces.count > 1)
assert(pieces.allSatisfy { $0.count <= 1200 })
// Nothing dropped: the pieces put back together are the whole thing again.
assert(pieces.joined().replacingOccurrences(of: " ", with: "")
       == long.replacingOccurrences(of: " ", with: ""))
// Cuts land on sentence ends, not mid-word.
assert(pieces.dropLast().allSatisfy { $0.hasSuffix(".") })
// Short text is one piece and comes back untouched.
assert(Voice.splitSentences("Short reply.", max: 1200) == ["Short reply."])


import Foundation

// The WAV header wrapped round an utterance before it is sent to a speech
// service. A wrong length field here is a service that hears half a sentence.
let wav = SpeechService.wav(Data(repeating: 0, count: 320))
assert(wav.count == 44 + 320)
assert(wav.prefix(4) == Data("RIFF".utf8) && wav[8..<12] == Data("WAVE".utf8))
func u32(_ at: Int) -> UInt32 { wav[at..<(at + 4)].reversed().reduce(0) { $0 << 8 | UInt32($1) } }
assert(u32(4) == UInt32(36 + 320))          // RIFF size: everything after this field
assert(u32(24) == 16000 && u32(28) == 32000) // sample rate, and bytes per second
assert(u32(40) == 320)                       // data size
print("ok")

// The Voicebox address is typed by hand: bare host, trailing slash, scheme or
// not. A wrong join here is a TTS that silently never speaks.
assert(Voicebox.endpoint("127.0.0.1:17493", "speak")?.absoluteString
       == "http://127.0.0.1:17493/speak")
assert(Voicebox.endpoint("http://127.0.0.1:17493/", "profiles")?.absoluteString
       == "http://127.0.0.1:17493/profiles")
assert(Voicebox.endpoint("https://box.local", "audio/abc")?.absoluteString
       == "https://box.local/audio/abc")
assert(Voicebox.endpoint("", "speak") == nil)
assert(Voicebox.endpoint("   ", "speak") == nil)
assert(Voicebox.endpoint("file:///etc", "speak") == nil)

// The other thing people paste is the endpoint out of the server's own docs.
// Every path hangs off the base, so a known API path on the end comes back off
// — otherwise the voice list is fetched from /v1/audio/speech/v1/audio/voices.
assert(SpeechService.endpoint("http://127.0.0.1:8021/v1/audio/speech", "v1/audio/voices")?
    .absoluteString == "http://127.0.0.1:8021/v1/audio/voices")
assert(SpeechService.endpoint("localhost:8021/v1/audio/speech/", "v1/audio/speech")?
    .absoluteString == "http://localhost:8021/v1/audio/speech")
// An empty path is the bare base — what `LocalServer.ensure` probes.
assert(SpeechService.endpoint("127.0.0.1:8021", "")?.absoluteString == "http://127.0.0.1:8021")

// Voice per character: which of the three sources wins.
// An explicit choice for this character beats everything.
assert(Voice.resolveVoice(perCharacter: "Zarvox", legacy: "Ralph",
                          characterDefault: "Shelley") == "Zarvox")
// Choosing "System Default" is a choice, not an absence — it must beat the
// legacy value and the character's own, or the menu item would look inert.
assert(Voice.resolveVoice(perCharacter: "", legacy: "Ralph",
                          characterDefault: "Shelley") == "")
// Nothing chosen for this character: the pre-roster setting carries over, so
// upgrading does not silently reset the voice.
assert(Voice.resolveVoice(perCharacter: nil, legacy: "Ralph",
                          characterDefault: "Shelley") == "Ralph")
// A legacy key that exists but is empty is not a preference, it is the old
// default. The character's own voice wins.
assert(Voice.resolveVoice(perCharacter: nil, legacy: "",
                          characterDefault: "Shelley") == "Shelley")
assert(Voice.resolveVoice(perCharacter: nil, legacy: nil,
                          characterDefault: "Shelley") == "Shelley")
// Nothing anywhere is the system voice.
assert(Voice.resolveVoice(perCharacter: nil, legacy: nil, characterDefault: "") == "")

// The key is namespaced, or every character shares one voice again.
assert(Voice.voiceKey("pip") == "voice.id.pip")
assert(Voice.voiceKey("pip") != Voice.voiceKey("vera"))
print("ok — voice per character")

// The three kinds of voice share one setting and one server address, and the
// prefix is the whole difference between them. A custom voice that reached
// `AVSpeechSynthesisVoice(identifier:)` would resolve to nil and be spoken by
// the system voice instead — silently, and only for whoever set one.
assert(!"com.apple.voice.compact.en-GB.Daniel".hasPrefix(Voice.kokoroPrefix))
assert(!"com.apple.voice.compact.en-GB.Daniel".hasPrefix(Voice.voiceboxPrefix))
assert("kokoro:bf_isabella".hasPrefix(Voice.kokoroPrefix))
assert(String("kokoro:bf_isabella".dropFirst(Voice.kokoroPrefix.count)) == "bf_isabella")
assert(!"kokoro:bf_isabella".hasPrefix(Voice.voiceboxPrefix))
assert(!"voicebox:abc".hasPrefix(Voice.kokoroPrefix))
print("ok — custom voice prefixes")

// Character names become directory names and URL path components, so the slug
// is a trust boundary and not just tidying.
func slugged(_ raw: String) -> String? { try? CharacterPipeline.slug(from: raw) }

assert(slugged("Nova") == "nova")
assert(slugged("  Space Cadet  ") == "space-cadet")
assert(slugged("Pip-2_b") == "pip-2_b")
// Anything that could walk out of the characters directory is stripped, not
// escaped — a name is not worth supporting the full filesystem alphabet for.
assert(slugged("../../etc/passwd") == "etcpasswd")
assert(slugged("a/b") == "ab")
assert(slugged("...") == nil)
assert(slugged("") == nil)
assert(slugged("   ") == nil)
assert(slugged("!!!") == nil)
assert(slugged(String(repeating: "a", count: 41)) == nil)
assert(slugged(String(repeating: "a", count: 40)) != nil)
// A name already in the roster is refused rather than silently overwriting.
assert(slugged("hermes") == nil)
print("ok — character slugs")

// The ping-pong idle. Five numbers in characters.json expand to a couple of
// hundred keyframes here and the same ones in style.css, printed by
// tools_build_video_idle.py; test_idle_strip.py checks that copy, and this
// checks the expansion those numbers are supposed to mean.
let pong = Sprite.Idle([
    "cells": 12, "cols": 4, "anim": "test", "fps": 10.0, "seconds": 100.0,
    "play": [0, 2], "blink": [4, 6], "blinks": 2, "hold": 5.0,
])!
assert(pong.rows == 3)
Sprite.use(directory: nil, idle: pong)

/// The cell a `contentsRect` addresses, back from the rect — rows counting down
/// from the top, the way the strip was written, so the expected sequence below
/// reads as frame numbers rather than as coordinates.
func cellIndex(_ r: CGRect) -> Int {
    let col = Int((r.minX * CGFloat(pong.cols)).rounded())
    let row = pong.rows - 1 - Int((r.minY * CGFloat(pong.rows)).rounded())
    return row * pong.cols + col
}

let pongAnim = Sprite.idleAnimation()
let played = pongAnim.values!.map { cellIndex(($0 as! NSValue).rectValue) }
// Standing still, out through the gesture, two blinks played both ways five
// seconds apart, then the gesture backwards to where she started.
assert(played == [0, 0, 1, 2, 2, 4, 5, 6, 5, 4, 2, 4, 5, 6, 5, 4, 2, 1, 0])
assert(pongAnim.keyTimes!.count == played.count + 1)
assert(pongAnim.duration == 100)
// The opening pose is the top-left cell, and the rest is 100s less the 11.6s of
// motion — she is standing still for most of the cycle, which is the point.
assert(cellIndex(Sprite.restRect) == 0)
assert(abs(pongAnim.keyTimes![1].doubleValue - 0.884) < 0.001)
print("ok — ping-pong idle")

// The provider catalog serve.py answers on /api/providers must decode into
// the same Kind the builtin list is made of — the widget lists it verbatim
// once a copy is cached. Three entries is enough to prove the shape.
let catalogJSON = """
{"providers": [
  {"id": "openrouter", "label": "OpenRouter", "kind": "openai",
   "base": "https://openrouter.ai/api/v1", "needsKey": true,
   "keyURL": "https://openrouter.ai/keys", "modelsPath": "/models",
   "defaultModel": "deepseek/deepseek-chat-v3.1", "contextDefault": 131072},
  {"id": "xai", "label": "xAI (Grok)", "kind": "openai",
   "base": "https://api.x.ai/v1", "needsKey": true,
   "keyURL": "https://console.x.ai/", "modelsPath": "/models",
   "defaultModel": "grok-4-fast", "contextDefault": 131072},
  {"id": "ollama", "label": "Ollama (on this Mac)", "kind": "ollama",
   "base": "http://127.0.0.1:11434/v1", "needsKey": false,
   "keyURL": "", "modelsPath": "/models", "defaultModel": "", "contextDefault": 131072}
], "state": []}
"""
let catalogPage = try! JSONSerialization.jsonObject(with: Data(catalogJSON.utf8)) as! [String: Any]
let catalogBlob = try! JSONSerialization.data(withJSONObject: catalogPage["providers"]!)
let catalog = try! JSONDecoder().decode([DirectProvider.Kind].self, from: catalogBlob)
assert(catalog.count == 3)
assert(catalog[0].id == "openrouter" && catalog[0].label == "OpenRouter")
// `base` on the wire is `placeholder` here — the one renamed key.
assert(catalog[0].placeholder == "https://openrouter.ai/api/v1")
assert(catalog[0].needsKey && !catalog[2].needsKey)
assert(catalog[1].keyURL == "https://console.x.ai/")

// No blob cached, or a blob that does not decode: `kinds` is the builtin
// list either way — first launch and garbage are the same path.
UserDefaults.standard.removeObject(forKey: "direct.catalogCache")
assert(DirectProvider.cachedCatalog == nil)
assert(DirectProvider.kinds.map(\.id)
       == ["ollama", "openrouter", "ollama-cloud", "xai", "anthropic", "openai"])
UserDefaults.standard.set(Data("not json at all".utf8), forKey: "direct.catalogCache")
assert(DirectProvider.cachedCatalog == nil)
assert(DirectProvider.kinds.map(\.id) == DirectProvider.builtinKinds.map(\.id))
// A good blob is the one thing that beats the builtin list.
UserDefaults.standard.set(catalogBlob, forKey: "direct.catalogCache")
assert(DirectProvider.kinds.map(\.id) == ["openrouter", "xai", "ollama"])
UserDefaults.standard.removeObject(forKey: "direct.catalogCache")
assert(DirectProvider.kinds.map(\.id).first == "ollama")

// An id nobody knows lands on the generic entry, wherever it sits now —
// position is no longer how it is found.
assert(DirectProvider.kind("no-such-thing").id == "openai")
print("ok — provider catalog decode")
