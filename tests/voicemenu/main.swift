// Vera City voice pop-up menu model. Foundation only.
//
//   swiftc -o build/voicemenu_test tests/voicemenu/main.swift \
//       Widget/Sources/VeraCityVoiceMenu.swift && build/voicemenu_test
import Foundation

func fail(_ message: String) -> Never {
    fputs("voice menu test failed: \(message)\n", stderr)
    exit(1)
}

func expect(_ cond: Bool, _ message: String) {
    if !cond { fail(message) }
}

let voices = [
    VeraCityVoiceChoice(id: "", name: "System Default"),
    VeraCityVoiceChoice(id: "samantha", name: "Samantha"),
    VeraCityVoiceChoice(id: "kokoro:bf_isabella", name: "Isabella"),
]
var snapshot = VeraCityVoiceSnapshot(
    listenOn: false, conversationOpen: false, speaking: false, backgroundMode: false,
    voiceID: "samantha", voiceName: "Samantha", voices: voices,
    inputID: "", inputs: [VeraCityVoiceChoice(id: "", name: "System Default")],
    outputID: "", outputs: [VeraCityVoiceChoice(id: "", name: "System Default")])

expect(VeraCityVoiceMenu.statusText(snapshot) == "Mic Off · Samantha", "mic off status")
let items = VeraCityVoiceMenu.items(snapshot)
expect(items.contains { $0.title == "Listen: Off" && $0.action == .toggleListen && !$0.checked },
       "listen toggle starts off")
expect(items.contains { $0.title == "Listen Now" && $0.action == .listenNow && $0.enabled },
       "listen now is available")
expect(items.contains { $0.title == "Stop Output" && $0.action == .stopOutput && $0.enabled },
       "stop output is always available")
expect(items.contains { $0.title == "Voice Replies Only" && $0.action == .toggleBackground },
       "voice replies only is listed")
let voiceMenu = items.first { $0.title == "Select Voice" }
expect(voiceMenu?.children.contains { $0.title == "Samantha" && $0.checked } == true,
       "active voice is checked")
expect(items.contains { $0.title == "Microphone" }, "microphone submenu")
expect(items.contains { $0.title == "Speaker" }, "speaker submenu")
expect(items.contains { $0.title == "Voice Settings…" }, "voice settings")

snapshot = VeraCityVoiceMenu.applying(.toggleListen, to: snapshot)
expect(snapshot.listenOn, "listen toggle turns listening on")
expect(VeraCityVoiceMenu.statusText(snapshot) == "Listening · Samantha", "listening status")
expect(VeraCityVoiceMenu.items(snapshot).contains { $0.title == "Listen: On" && $0.checked },
       "listen toggle shows on")

snapshot = VeraCityVoiceMenu.applying(.listenNow, to: snapshot)
expect(snapshot.conversationOpen && snapshot.listenOn, "listen now opens a conversation")
expect(!VeraCityVoiceMenu.items(snapshot).first { $0.action == .listenNow }!.enabled,
       "listen now disables while a conversation is open")
expect(VeraCityVoiceMenu.items(snapshot).first { $0.action == .endConversation }!.enabled,
       "end conversation enables while open")

snapshot.speaking = true
expect(VeraCityVoiceMenu.statusText(snapshot) == "Speaking · Samantha", "speaking status")
snapshot = VeraCityVoiceMenu.applying(.stopOutput, to: snapshot)
expect(!snapshot.speaking, "stop output clears speaking")
expect(VeraCityVoiceMenu.statusText(snapshot) == "Listening · Samantha", "status returns to listening")

snapshot = VeraCityVoiceMenu.applying(.toggleBackground, to: snapshot)
expect(snapshot.backgroundMode, "voice replies only toggles on")
expect(VeraCityVoiceMenu.items(snapshot).contains { $0.action == .toggleBackground && $0.checked },
       "voice replies only shows a checkmark")

snapshot = VeraCityVoiceMenu.applying(.selectVoice("kokoro:bf_isabella"), to: snapshot)
expect(snapshot.voiceID == "kokoro:bf_isabella" && snapshot.voiceName == "Isabella",
       "voice selection updates the active voice")
expect(VeraCityVoiceMenu.items(snapshot).first { $0.title == "Select Voice" }?
        .children.contains { $0.title == "Isabella" && $0.checked } == true,
       "newly selected voice is checked")
expect(VeraCityVoiceMenu.statusText(snapshot).contains("Isabella"), "status shows the new voice")

snapshot = VeraCityVoiceMenu.applying(.toggleListen, to: snapshot)
expect(!snapshot.listenOn && !snapshot.conversationOpen, "listen off ends the conversation")
expect(VeraCityVoiceMenu.statusText(snapshot) == "Mic Off · Isabella", "status syncs after listen off")
snapshot.speechFallback = "Kokoro offline (macOS voice)"
expect(VeraCityVoiceMenu.statusText(snapshot) == "Mic Off · Kokoro offline (macOS voice)",
       "offline Kokoro is reported honestly")

print("voice menu tests passed")
