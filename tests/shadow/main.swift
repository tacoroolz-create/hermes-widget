// The app module defines `enum Character` (Widget/Sources/Character.swift).
// That name shadows Swift.Character. SpeechMatch has to spell Swift.Character
// or the app target does not compile. This file is that enum, with none of
// Sprite's AppKit, so a plain swiftc run fails the same way.
//
//   swiftc -o /tmp/test_shadow tests/shadow/main.swift \
//       Widget/Sources/SpeechMatch.swift && /tmp/test_shadow
enum Character { case shadow }

assert(SpeechMatch.sameSound("radio", "rado"))
assert(!SpeechMatch.sameSound("pause", "play"))
print("shadow ok")
