import Foundation

/// Live voice state for the Vera City footer. Foundation-only so the menu
/// model and status pill can be tested without AppKit.
struct VeraCityVoiceSnapshot: Equatable, Sendable {
    var listenOn: Bool
    var conversationOpen: Bool
    var speaking: Bool
    var backgroundMode: Bool
    var voiceID: String
    var voiceName: String
    var voices: [VeraCityVoiceChoice]
    var inputID: String
    var inputs: [VeraCityVoiceChoice]
    var outputID: String
    var outputs: [VeraCityVoiceChoice]
    var speechFallback: String = ""
}

struct VeraCityVoiceChoice: Equatable, Sendable {
    var id: String
    var name: String
}

enum VeraCityVoiceAction: Equatable, Sendable {
    case toggleListen
    case listenNow
    case endConversation
    case stopOutput
    case toggleBackground
    case selectVoice(String)
    case selectInput(String)
    case selectOutput(String)
    case openSettings
}

struct VeraCityVoiceMenuItem: Equatable, Sendable {
    var title: String
    var action: VeraCityVoiceAction?
    var checked: Bool
    var enabled: Bool
    var children: [VeraCityVoiceMenuItem]
}

enum VeraCityVoiceMenu {
    static func statusText(_ snapshot: VeraCityVoiceSnapshot) -> String {
        let state: String
        if snapshot.speaking {
            state = "Speaking"
        } else if snapshot.conversationOpen {
            state = "Listening"
        } else if snapshot.listenOn {
            state = "Listening"
        } else {
            state = "Mic Off"
        }
        if !snapshot.speechFallback.isEmpty {
            return "\(state) · \(snapshot.speechFallback)"
        }
        let voice = snapshot.voiceName.isEmpty ? "System Default" : snapshot.voiceName
        return "\(state) · \(voice)"
    }

    static func items(_ snapshot: VeraCityVoiceSnapshot) -> [VeraCityVoiceMenuItem] {
        [
            item(snapshot.listenOn ? "Listen: On" : "Listen: Off",
                 .toggleListen, checked: snapshot.listenOn),
            item("Listen Now", .listenNow, enabled: !snapshot.conversationOpen),
            item("End Conversation", .endConversation, enabled: snapshot.conversationOpen),
            item("Stop Output", .stopOutput),
            item("Voice Replies Only", .toggleBackground, checked: snapshot.backgroundMode),
            VeraCityVoiceMenuItem(
                title: "Select Voice",
                action: nil,
                checked: false,
                enabled: true,
                children: voiceChoices(snapshot)),
            VeraCityVoiceMenuItem(
                title: "Microphone",
                action: nil,
                checked: false,
                enabled: true,
                children: deviceChoices(snapshot.inputs, selected: snapshot.inputID, action: VeraCityVoiceAction.selectInput)),
            VeraCityVoiceMenuItem(
                title: "Speaker",
                action: nil,
                checked: false,
                enabled: true,
                children: deviceChoices(snapshot.outputs, selected: snapshot.outputID, action: VeraCityVoiceAction.selectOutput)),
            item("Voice Settings…", .openSettings),
        ]
    }

    static func applying(_ action: VeraCityVoiceAction, to snapshot: VeraCityVoiceSnapshot) -> VeraCityVoiceSnapshot {
        var next = snapshot
        switch action {
        case .toggleListen:
            next.listenOn.toggle()
            if !next.listenOn { next.conversationOpen = false }
        case .listenNow:
            next.listenOn = true
            next.conversationOpen = true
        case .endConversation:
            next.conversationOpen = false
        case .stopOutput:
            next.speaking = false
        case .toggleBackground:
            next.backgroundMode.toggle()
        case .selectVoice(let id):
            next.voiceID = id
            next.voiceName = snapshot.voices.first { $0.id == id }?.name
                ?? (id.isEmpty ? "System Default" : snapshot.voiceName)
        case .selectInput(let id):
            next.inputID = id
        case .selectOutput(let id):
            next.outputID = id
        case .openSettings:
            break
        }
        return next
    }

    private static func item(_ title: String, _ action: VeraCityVoiceAction,
                             checked: Bool = false, enabled: Bool = true) -> VeraCityVoiceMenuItem {
        VeraCityVoiceMenuItem(title: title, action: action, checked: checked,
                              enabled: enabled, children: [])
    }

    private static func voiceChoices(_ snapshot: VeraCityVoiceSnapshot) -> [VeraCityVoiceMenuItem] {
        let choices = snapshot.voices.isEmpty
            ? [VeraCityVoiceChoice(id: "", name: "System Default")]
            : snapshot.voices
        return choices.map {
            item($0.name, .selectVoice($0.id), checked: $0.id == snapshot.voiceID)
        }
    }

    private static func deviceChoices(_ choices: [VeraCityVoiceChoice], selected: String,
                                      action: (String) -> VeraCityVoiceAction) -> [VeraCityVoiceMenuItem] {
        let rows = choices.isEmpty
            ? [VeraCityVoiceChoice(id: "", name: "System Default")]
            : choices
        return rows.map { item($0.name, action($0.id), checked: $0.id == selected) }
    }
}
