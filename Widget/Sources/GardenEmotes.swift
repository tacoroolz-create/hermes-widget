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
        var speed: Double
    }

    static let idleMovements: [Clip] = [
        Clip(id: "yoga", file: "vera_emote_yoga.usdz", duration: 2.42, loops: false,
             speed: GardenLocomotion.sunriseTempo),
        Clip(id: "stretch_yawn", file: "vera_emote_stretch_yawn.usdz", duration: 5.00, loops: false,
             speed: GardenLocomotion.playbackTempo),
        Clip(id: "look_around", file: "vera_idle_look_around.usdz", duration: 4.08, loops: false,
             speed: GardenLocomotion.playbackTempo),
    ]

    /// The six classic 2D desktop-sprite idle fidgets, now as 3D clips.
    static let spriteIdleMovements: [Clip] = [
        Clip(id: "chin_rub", file: "vera_idle_chin_rub.usdz", duration: 4.08, loops: false,
             speed: GardenLocomotion.playbackTempo),
        Clip(id: "dress_straighten", file: "vera_idle_dress_straighten.usdz", duration: 4.08, loops: false,
             speed: GardenLocomotion.playbackTempo),
        Clip(id: "look_around", file: "vera_idle_look_around.usdz", duration: 4.08, loops: false,
             speed: GardenLocomotion.playbackTempo),
        Clip(id: "nail_check", file: "vera_idle_nail_check.usdz", duration: 4.08, loops: false,
             speed: GardenLocomotion.playbackTempo),
        Clip(id: "stretch", file: "vera_idle_stretch.usdz", duration: 5.08, loops: false,
             speed: GardenLocomotion.playbackTempo),
        Clip(id: "yawn", file: "vera_idle_yawn.usdz", duration: 4.08, loops: false,
             speed: GardenLocomotion.playbackTempo),
    ]

    static let spriteIdleActions: [(title: String, id: String)] = [
        ("Chin Rub", "chin_rub"),
        ("Straighten Dress", "dress_straighten"),
        ("Look Around", "look_around"),
        ("Check Nails", "nail_check"),
        ("Stretch", "stretch"),
        ("Yawn", "yawn"),
    ]

    static let spriteIdleDwellMin = 14.0
    static let spriteIdleDwellMax = 26.0

    static let emotes: [Clip] = [
        Clip(id: "laugh", file: "vera_emote_laugh.usdz", duration: 4.50, loops: false,
             speed: GardenLocomotion.playbackTempo),
        Clip(id: "shrug", file: "vera_emote_shrug.usdz", duration: 1.17, loops: false,
             speed: GardenLocomotion.playbackTempo),
        Clip(id: "sad", file: "vera_emote_sad.usdz", duration: 5.00, loops: false,
             speed: GardenLocomotion.playbackTempo),
        Clip(id: "bow", file: "vera_emote_bow.usdz", duration: 2.50, loops: false,
             speed: GardenLocomotion.playbackTempo),
        Clip(id: "dance", file: "vera_emote_dance.usdz", duration: 4.80, loops: true,
             speed: GardenLocomotion.playbackTempo),
    ]

    static let teaSip = Clip(
        id: "sit_chair_tea_sip",
        file: "vera_sit_chair_tea_sip.usdz",
        duration: 4.20,
        loops: false,
        speed: GardenLocomotion.playbackTempo)

    static let fallbackIdle = Clip(id: "stretch", file: "vera_idle_stretch.usdz", duration: 5.08, loops: false,
                                   speed: GardenLocomotion.playbackTempo)

    /// Seamless yoga-into-stretch clip. ~8.17s at 24 fps, played at 0.70.
    static let sunriseSalutation = Clip(
        id: "sunrise_salutation",
        file: "vera_emote_sunrise_salutation.usdz",
        duration: 8.17,
        loops: false,
        speed: GardenLocomotion.sunriseSalutationTempo)

    /// Yoga is never scheduled alone. Fallback sunrise is yoga, then stretch-yawn.
    static let sunriseSequence = ["yoga", "stretch_yawn"]
    static let idleFidgetChoices = ["sunrise", "stretch_yawn", "look_around"]

    static let loopingClips: Set<String> = [
        "idle", "walk", "sit_chair_tea", "turn_radio", "sit_lounge_read", "dance",
    ]

    static var idleMovementIDs: [String] { idleMovements.map(\.id) }
    static var emoteIDs: [String] { emotes.map(\.id) }
    static var spriteIdleIDs: [String] { spriteIdleMovements.map(\.id) }

    static func clip(id: String) -> Clip? {
        if id == sunriseSalutation.id { return sunriseSalutation }
        if id == teaSip.id { return teaSip }
        if let sprite = spriteIdleMovements.first(where: { $0.id == id }) { return sprite }
        if id == fallbackIdle.id { return fallbackIdle }
        return (idleMovements + emotes).first { $0.id == id }
    }

    /// Preferred USDZ first, then the older Meshy/CMU clip if the new export
    /// is not in the bundle yet.
    static func clipFiles(for id: String) -> [String] {
        switch id {
        case "look_around":
            return ["vera_idle_look_around.usdz", "vera_emote_look_around.usdz"]
        case "stretch":
            return ["vera_idle_stretch.usdz", "vera_stretch.usdz"]
        default:
            if let clip = clip(id: id) { return [clip.file] }
            return []
        }
    }

    static func spriteIdleDelay(pick: Int) -> Double {
        let span = spriteIdleDwellMax - spriteIdleDwellMin
        return spriteIdleDwellMin + Double(abs(pick) % Int(span + 1))
    }

    /// Non-repeating standing fidget. Missing clips are skipped.
    static func spriteIdleFidget(pick: Int, available: [String], avoiding last: String?) -> String? {
        let ready = spriteIdleIDs.filter { available.contains($0) }
        guard !ready.isEmpty else { return nil }
        let choices = ready.count > 1 ? ready.filter { $0 != last } : ready
        let pool = choices.isEmpty ? ready : choices
        return pool[abs(pick) % pool.count]
    }

    static func faceWeights(for clip: String) -> [String: Float] {
        switch clip {
        case "laugh", "dance":
            return ["Fcl_ALL_Joy": 0.9, "Fcl_ALL_Fun": 0.35]
        case "sad":
            return ["Fcl_ALL_Sorrow": 0.85]
        case "shrug":
            return ["Fcl_ALL_Surprised": 0.48]
        case "look_around":
            return ["Fcl_ALL_Fun": 0.22, "Fcl_ALL_Surprised": 0.28]
        case "chin_rub":
            return ["Fcl_ALL_Surprised": 0.24, "Fcl_BRW_Angry": 0.08]
        case "dress_straighten", "nail_check":
            return ["Fcl_ALL_Fun": 0.30]
        case "stretch":
            return ["Fcl_EYE_Close": 0.82, "Fcl_ALL_Fun": 0.20]
        case "yawn":
            return ["Fcl_MTH_O": 0.74, "Fcl_EYE_Close": 0.90]
        case "bow":
            return ["Fcl_ALL_Fun": 0.34]
        case "sunrise_salutation", "yoga", "stretch_yawn":
            return ["Fcl_ALL_Fun": 0.22]
        case "sit_chair_tea_sip", "sit_chair_tea":
            return ["Fcl_ALL_Fun": 0.16]
        case "idle", "walk", "sit_lounge_read", "turn_radio":
            return ["Fcl_ALL_Fun": 0.16]
        default:
            return ["Fcl_ALL_Fun": 0.16]
        }
    }

    static func duration(of id: String) -> Double {
        clip(id: id)?.duration ?? 2.4
    }

    static func speed(of id: String, sunrise: Bool = false) -> Double {
        if id == "idle" || id == "walk" { return GardenLocomotion.playbackTempo }
        if id == sunriseSalutation.id { return GardenLocomotion.sunriseSalutationTempo }
        if sunrise && (id == "yoga" || id == "stretch_yawn") {
            return GardenLocomotion.sunriseTempo
        }
        return clip(id: id)?.speed ?? 1.0
    }

    static func wallDuration(of id: String, sunrise: Bool = false) -> Double {
        GardenLocomotion.wallDuration(clipDuration: duration(of: id), speed: speed(of: id, sunrise: sunrise))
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

    /// Occasional idle fidgets. Yoga is only returned as part of `sunrise`.
    static func idleFidget(pick: Int, available: [String]) -> String? {
        var choices: [String] = []
        if available.contains(sunriseSalutation.id)
            || (available.contains("yoga") && available.contains("stretch_yawn")) {
            choices.append("sunrise")
        }
        if available.contains("stretch_yawn") { choices.append("stretch_yawn") }
        if available.contains("look_around") { choices.append("look_around") }
        if !choices.isEmpty {
            return choices[abs(pick) % choices.count]
        }
        return available.contains(fallbackIdle.id) ? fallbackIdle.id : nil
    }

    static func sequence(for fidget: String, available: [String] = []) -> [String] {
        guard fidget == "sunrise" else { return [fidget] }
        if available.contains(sunriseSalutation.id) {
            return [sunriseSalutation.id]
        }
        return sunriseSequence
    }
}
