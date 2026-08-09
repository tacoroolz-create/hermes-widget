// The two pure functions in Voice.swift — wake word extraction and the
// markdown strip. Everything else in there is microphone and speaker, which
// only a human with both can check.
//
//   swiftc -o build/voice_test Widget/Sources/Voice.swift Widget/Sources/AudioDevice.swift \
//       Widget/Tests/main.swift && build/voice_test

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

// Markdown out loud.
assert(Voice.plain("**bold** and `code`") == "bold and code")
assert(Voice.plain("# Heading\n- one\n- two") == "Heading\none\ntwo")
assert(Voice.plain("see [the docs](http://x.y)") == "see the docs")
assert(Voice.plain("before\n```\nlet x = 1\n```\nafter") == "before\n (code) \nafter")

print("ok")
