import Foundation

/// Deterministic garden behaviour. The SceneKit controller plays the clips
/// and walks the path; this type decides which clip, which waypoint, and
/// which props are in Vera's hands.
struct GardenIntent: Equatable, Sendable {
    var chatting: Bool = false
    var listening: Bool = false
    var musicPlaying: Bool = false
    var focusActive: Bool = false
    var focusFinished: Bool = false
    var roamRequested: Bool = false
}

enum GardenActivity: String, Equatable, Sendable {
    case roam, chat, radio, focus, stretch
}

enum GardenHold: String, Equatable, Sendable {
    case none, teacup, book
}

struct GardenSnapshot: Equatable, Sendable {
    var activity: GardenActivity
    var waypoint: String
    var hold: GardenHold
    var teacupAttached: Bool
    var teacupOnRest: Bool
    var bookOpen: Bool
    var bookOnRest: Bool
    var radioGlow: Bool
    var clip: String
}

enum GardenCue: Equatable, Sendable {
    case walk(to: String)
    case occupy(anchor: String)
    case play(clip: String)
    case attachTeacup
    case releaseTeacup
    case pickBook
    case openBook
    case closeBook
    case releaseBook
    case radioGlow(Bool)
}

struct GardenStateMachine: Equatable, Sendable {
    private(set) var snapshot: GardenSnapshot
    private var radioVisited = false
    private var stretchPending = false

    init() {
        snapshot = GardenSnapshot(
            activity: .roam,
            waypoint: "wp_center",
            hold: .none,
            teacupAttached: false,
            teacupOnRest: true,
            bookOpen: false,
            bookOnRest: true,
            radioGlow: false,
            clip: "idle")
    }

    /// Apply the latest app intent and return the cues the scene should play.
    mutating func apply(_ intent: GardenIntent) -> [GardenCue] {
        var cues: [GardenCue] = []
        let glow = intent.musicPlaying
        if snapshot.radioGlow != glow {
            snapshot.radioGlow = glow
            cues.append(.radioGlow(glow))
        }
        if !intent.musicPlaying { radioVisited = false }

        if intent.focusFinished && (snapshot.activity == .focus || snapshot.hold == .book) {
            stretchPending = true
        }

        let desired = desiredActivity(intent)
        if desired == snapshot.activity && !intent.roamRequested {
            return cues
        }
        let stayingSeated =
            (desired == .chat && snapshot.clip == "sit_chair_tea")
            || (desired == .focus && snapshot.clip == "sit_lounge_read")
        if !stayingSeated {
            cues.append(contentsOf: leave(snapshot.activity))
        }
        cues.append(contentsOf: enter(desired))
        return cues
    }

    /// Scene reports that a walk finished at a waypoint.
    mutating func noteArrived(at waypoint: String) -> [GardenCue] {
        snapshot.waypoint = waypoint
        switch snapshot.activity {
        case .chat:
            snapshot.clip = "sit_chair_tea"
            snapshot.hold = .teacup
            snapshot.teacupAttached = true
            snapshot.teacupOnRest = false
            return [.occupy(anchor: "chair_seat"), .play(clip: "sit_chair_tea"), .attachTeacup]
        case .radio:
            snapshot.clip = "turn_radio"
            radioVisited = true
            return [.occupy(anchor: "radio_stand"), .play(clip: "turn_radio")]
        case .focus:
            snapshot.clip = "sit_lounge_read"
            snapshot.hold = .book
            snapshot.bookOnRest = false
            snapshot.bookOpen = true
            return [.occupy(anchor: "lounge_seat"), .pickBook, .openBook, .play(clip: "sit_lounge_read")]
        case .stretch:
            snapshot.clip = "stretch"
            return [.play(clip: "stretch")]
        case .roam:
            snapshot.clip = "idle"
            return [.play(clip: "idle")]
        }
    }

    /// Autonomous tea-chair sit. Activity stays roam so a user command can interrupt.
    mutating func beginRoutineTeaSit() -> [GardenCue] {
        snapshot.activity = .roam
        snapshot.waypoint = "wp_chair"
        snapshot.clip = "sit_chair_tea"
        snapshot.hold = .teacup
        snapshot.teacupAttached = true
        snapshot.teacupOnRest = false
        return [.occupy(anchor: "chair_seat"), .play(clip: "sit_chair_tea"), .attachTeacup]
    }

    /// Autonomous chaise lounge. The book stays on the stool unless focus is active.
    mutating func beginRoutineLoungeSit() -> [GardenCue] {
        snapshot.activity = .roam
        snapshot.waypoint = "wp_lounge"
        snapshot.clip = "sit_lounge_read"
        return [.occupy(anchor: "lounge_seat"), .play(clip: "sit_lounge_read")]
    }

    /// Stand up from a seat, put props back, and plant on the lawn.
    mutating func standFromSeat() -> [GardenCue] {
        var cues = leave(snapshot.activity)
        snapshot.clip = "idle"
        cues.append(.play(clip: "idle"))
        return cues
    }

    mutating func noteClipFinished(_ clip: String) -> [GardenCue] {
        if clip == "turn_radio", snapshot.activity == .radio {
            snapshot.activity = .roam
            snapshot.clip = "idle"
            return [.play(clip: "idle")]
        }
        if clip == "stretch", snapshot.activity == .stretch {
            stretchPending = false
            snapshot.activity = .roam
            snapshot.clip = "idle"
            return [.play(clip: "idle")]
        }
        return []
    }

    /// Stage switch moved her: record the waypoint (and clip, when given) she
    /// now occupies on the new stage without emitting cues.
    mutating func noteStageRelocation(waypoint: String, clip: String?) {
        snapshot.waypoint = waypoint
        if let clip { snapshot.clip = clip }
    }

    mutating func noteRoam(to waypoint: String) {
        snapshot.activity = .roam
        snapshot.waypoint = waypoint
        snapshot.clip = "walk"
    }

    func roamTarget(excluding current: String, pick: Int) -> String {
        let nodes = GardenLayout.requiredWaypoints.filter { $0 != current }
        guard !nodes.isEmpty else { return "wp_center" }
        return nodes[abs(pick) % nodes.count]
    }

    private func desiredActivity(_ intent: GardenIntent) -> GardenActivity {
        if stretchPending { return .stretch }
        if intent.focusActive { return .focus }
        if intent.chatting || intent.listening { return .chat }
        if intent.musicPlaying && !radioVisited { return .radio }
        return .roam
    }

    private mutating func leave(_ activity: GardenActivity) -> [GardenCue] {
        var cues: [GardenCue] = []
        if snapshot.teacupAttached {
            snapshot.teacupAttached = false
            snapshot.teacupOnRest = true
            snapshot.hold = .none
            cues.append(.releaseTeacup)
        }
        if snapshot.hold == .book || snapshot.bookOpen || !snapshot.bookOnRest {
            if snapshot.bookOpen {
                snapshot.bookOpen = false
                cues.append(.closeBook)
            }
            snapshot.bookOnRest = true
            if snapshot.hold == .book { snapshot.hold = .none }
            cues.append(.releaseBook)
        }
        _ = activity
        return cues
    }

    private mutating func enter(_ activity: GardenActivity) -> [GardenCue] {
        snapshot.activity = activity
        switch activity {
        case .chat:
            if snapshot.waypoint == "wp_chair" && snapshot.clip == "sit_chair_tea" {
                snapshot.hold = .teacup
                snapshot.teacupAttached = true
                snapshot.teacupOnRest = false
                return []
            }
            snapshot.clip = "walk"
            return [.walk(to: "wp_chair")]
        case .radio:
            snapshot.clip = "walk"
            return [.walk(to: "wp_radio")]
        case .focus:
            if snapshot.waypoint == "wp_lounge" && snapshot.clip == "sit_lounge_read" {
                snapshot.hold = .book
                snapshot.bookOnRest = false
                snapshot.bookOpen = true
                return [.pickBook, .openBook]
            }
            snapshot.clip = "walk"
            return [.walk(to: "wp_lounge")]
        case .stretch:
            snapshot.clip = "stretch"
            return [.play(clip: "stretch")]
        case .roam:
            snapshot.clip = "idle"
            return [.play(clip: "idle")]
        }
    }
}
