// Self-check for spoken-command matching through the recogniser's punctuation.
//
//   swiftc -o /tmp/test_voice tests/voice/main.swift \
//       Widget/Sources/VoiceCommands.swift && /tmp/test_voice
//
// Pure functions only. stripEndPhrase lives in Voice.swift, which drags in
// AppKit/Speech, so it is re-checked by hand here rather than compiled in.
import Foundation

// --- normalize: what the recogniser actually hands over ---
assert(VoiceCommands.normalize("Play jazz radio.") == "play jazz radio")
assert(VoiceCommands.normalize("  Stop the radio!  ") == "stop the radio")
assert(VoiceCommands.normalize("What\u{2019}s playing?") == "what's playing")

// --- match: punctuated phrases still hit the table ---
assert(VoiceCommands.match("Go quiet.") == .hideSprite)
assert(VoiceCommands.match("Play jazz radio.") == .playRadio("jazz"))
assert(VoiceCommands.match("What's playing?") == .whatPlaying)
assert(VoiceCommands.match("Play Kind of Blue on Spotify.") == .playSpotify("kind of blue"))
assert(VoiceCommands.match("Set a timer for 10 minutes.") == .setAlarm("10 minutes"))

// Still no false positives on real questions.
assert(VoiceCommands.match("what do you think about jazz") == nil)

print("voice ok")
