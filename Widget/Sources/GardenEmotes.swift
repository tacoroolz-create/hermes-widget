import Foundation

/// Idle fidgets and chat emotes for the CMU garden clips.
/// SceneKit-free so the garden unit tests can check names, durations,
/// and expression mapping without loading USDZ files.
enum GardenEmotes {
    struct Clip: Equatable, Sendable {
        var id: String
        var file: String
        var duration: Double
        var loops: Bool
    }

    static let idleMovements: [Clip] = [
        Clip(id: "yoga", file: "vera_emote_yoga.usdz", duration: 2.42, loops: false),
        Clip(id: "stretch_yawn", file: "vera_emote_stretch_yawn.usdz", duration: 5.00, loops: false),
        Clip(id: "look_around", file: "vera_emote_look_around.usdz", duration: 5.00, loops: false),
    ]

    static let emotes: [Clip] = [
        Clip(id: "laugh", file: "vera_emote_laugh.usdz", duration: 4.50, loops: false),
        Clip(id: "shrug", file: "vera_emote_shrug.usdz", duration: 1.17, loops: false),
        Clip(id: "sad", file: "vera_emote_sad.usdz", duration: 5.00, loops: false),
        Clip(id: "bow", file: "vera_emote_bow.usdz", duration: 2.50, loops: false),
    ]

    static let fallbackIdle = Clip(id: "stretch", file: "vera_stretch.usdz", duration: 2.40, loops: false)

    static let loopingClips: Set<String> = [
        "idle", "walk", "sit_chair_tea", "turn_radio", "sit_lounge_read",
    ]

    static var idleMovementIDs: [String] { idleMovements.map(\.id) }
    static var emoteIDs: [String] { emotes.map(\.id) }

    static func clip(id: String) -> Clip? {
        if id == fallbackIdle.id { return fallbackIdle }
        return (idleMovements + emotes).first { $0.id == id }
    }

    static func duration(of id: String) -> Double {
        clip(id: id)?.duration ?? 2.4
    }

    static func loops(_ id: String) -> Bool {
        loopingClips.contains(id)
    }

    /// Chat / voice expressions to a one-shot garden emote.
    static func emote(forExpression raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "happy", "excited":
            return "laugh"
        case "thinking", "confused", "surprised":
            return "shrug"
        case "sad", "flustered":
            return "sad"
        case "bow", "greeting", "hello", "thanks", "acknowledge", "polite":
            return "bow"
        default:
            return nil
        }
    }

    /// Prefer the three new idle movements. `stretch` is only a fallback
    /// when none of those clips loaded.
    static func idleFidget(pick: Int, available: [String]) -> String? {
        let preferred = idleMovementIDs.filter { available.contains($0) }
        if !preferred.isEmpty {
            return preferred[abs(pick) % preferred.count]
        }
        return available.contains(fallbackIdle.id) ? fallbackIdle.id : nil
    }
}
