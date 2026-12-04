// Spoken text in, intent out. No microphone, no AVFoundation.
//
//   swiftc -o /tmp/test_intent tests/intent/main.swift \
//       Widget/Sources/VoiceCommands.swift Widget/Sources/SpeechMatch.swift \
//       Widget/Sources/FocusTime.swift && /tmp/test_intent
//
// Every phrase registered on a capability has to come back as an action.
// That is the check that adding a command did not drop an old one.
import Foundation

func expectAct(_ text: String, _ command: VoiceCommand) {
    guard let got = VoiceCommands.resolve(text) else {
        fatalError("\(text) resolved to nothing")
    }
    assert(got.decision == .act, "\(text) asked instead of acting")
    assert(got.command == command, "\(text) → \(got.command), wanted \(command)")
}

func expectConfirm(_ text: String, _ command: VoiceCommand) {
    guard let got = VoiceCommands.resolve(text) else {
        fatalError("\(text) resolved to nothing")
    }
    assert(got.decision == .confirm, "\(text) acted instead of asking: \(got.command)")
    assert(got.command == command, "\(text) → \(got.command), wanted \(command)")
    assert(got.prompt.hasPrefix("Did you mean"), got.prompt)
}

func expectNone(_ text: String) {
    assert(VoiceCommands.resolve(text) == nil, "\(text) matched \(String(describing: VoiceCommands.resolve(text)))")
}

// The registry is the list. A phrase that falls out of it fails here.
var seen = 0
for row in VoiceCommands.registeredPhrases {
    expectAct(row.phrase, row.command)
    assert(row.capability == VoiceCommands.capability(of: row.command), row.phrase)
    seen += 1
}
assert(seen > 40, "registry looks empty (\(seen))")

// What the older voice test already locked, still true after prepare().
expectAct("Go quiet.", .hideSprite)
expectAct("Play jazz radio.", .playRadio("jazz"))
expectAct("What's playing?", .whatPlaying)
expectAct("Play Kind of Blue on Spotify.", .playSpotify("kind of blue"))
expectAct("Set a timer for 10 minutes.", .setAlarm("10 minutes"))
expectAct("focus for 25 minutes", .startFocus(25 * 60, nil))
expectAct("I need to spend 20 minutes reading", .startFocus(20 * 60, "reading"))
expectAct("I need to study for half an hour", .startFocus(30 * 60, "study"))
expectAct("let's do a 45 minute focus session", .startFocus(45 * 60, nil))
expectAct("stop focus", .stopFocus)
expectAct("pause focus", .pauseFocus)
expectAct("how much time is left", .focusLeft)
expectConfirm("set a timer for 20 minutes of focus", .startFocus(20 * 60, nil))
expectConfirm("focus timer for 20 minutes", .startFocus(20 * 60, nil))
expectNone("the meeting is 20 minutes long")
expectNone("what do you think about jazz")
expectNone("restart")
expectNone("help me think this through")

// Politeness is not part of the command.
expectAct("could you please pause the music", .pauseMedia)
expectAct("can you play some jazz radio", .playRadio("jazz"))

// Mishearings ask. They do not guess, and they do not fall through to the model.
expectConfirm("pause teh music", .pauseMedia)
expectConfirm("play the potcast", .resumeMedia)
expectConfirm("play jazz rado", .playRadio("jazz"))
expectConfirm("reed me widget notes", .readFile("widget notes"))
expectConfirm("set an alerm for 7 am", .setAlarm("7 am"))
expectConfirm("play kind of blue on spotifi", .playSpotify("kind of blue"))

// A sentence that merely shares a word is not a command.
expectNone("what do you think about playing jazz on the weekend")
expectNone("please tell me a story about the radio")

// Phonetic keys: the pairs the recogniser actually swaps, and a pair it must not.
assert(SpeechMatch.sameSound("radio", "rado"))
assert(SpeechMatch.sameSound("radio", "raydio"))
assert(SpeechMatch.sameSound("music", "musik"))
assert(SpeechMatch.sameSound("podcast", "potcast"))
assert(!SpeechMatch.sameSound("pause", "play"))
assert(!SpeechMatch.sameSound("stop", "skip"))

// Catalog scores. A title that merely occurs inside the query is not a hit.
assert(SpeechMatch.nameScore("plaza one", "plaza.one") == 1)
assert(SpeechMatch.nameScore("jazz", "Jazz24") >= 0.9)
assert(SpeechMatch.nameScore("plasa one", "Plaza One") >= 0.84)
assert(SpeechMatch.nameScore("kind of blue", "Blue") == 0)
assert(SpeechMatch.nameScore("bohemian rhapsody", "Bohemian Rhapsody - 2011 Remaster") >= 0.9)
assert(SpeechMatch.nameScore("nightwave", "Kragujevac Plaza Radio") == 0)

print("intent ok (\(seen) phrases)")
