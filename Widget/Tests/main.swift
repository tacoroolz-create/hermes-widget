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
