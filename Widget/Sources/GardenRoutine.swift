import Foundation

/// Unhurried autonomous garden routine. SceneKit-free so the garden tests
/// can check dwell times, the chair sequence, and interruption handback.
enum GardenRoutine {
    enum Step: String, Equatable, Sendable, CaseIterable {
        case standCenter
        case idleMove
        case standAfterIdle
        case walkTea
        case sitTea
        case standAfterTea
        case walkLounge
        case sitLounge
        case walkCenter
    }

    static let turnDuration = 0.60
    static let crossfadeDuration = 0.40
    static let standUpPause = 1.6

    static let centerStayMin = 120.0
    static let centerStayMax = 180.0
    static let postIdleMin = 55.0
    static let postIdleMax = 75.0
    static let teaSitMin = 180.0
    static let teaSitMax = 300.0
    static let betweenChairsMin = 90.0
    static let betweenChairsMax = 150.0
    static let loungeSitMin = 180.0
    static let loungeSitMax = 300.0

    static let sequence: [Step] = [
        .standCenter, .idleMove, .standAfterIdle, .walkTea, .sitTea,
        .standAfterTea, .walkLounge, .sitLounge, .walkCenter,
    ]

    static func next(after step: Step) -> Step {
        guard let index = sequence.firstIndex(of: step) else { return .standCenter }
        return sequence[(index + 1) % sequence.count]
    }

    static func duration(for step: Step, cycle: Int) -> Double {
        switch step {
        case .standCenter, .walkCenter:
            return pick(centerStayMin, centerStayMax, cycle)
        case .idleMove:
            return 0
        case .standAfterIdle:
            return pick(postIdleMin, postIdleMax, cycle)
        case .walkTea, .walkLounge:
            return 0
        case .sitTea:
            return pick(teaSitMin, teaSitMax, cycle)
        case .standAfterTea:
            return pick(betweenChairsMin, betweenChairsMax, cycle)
        case .sitLounge:
            return pick(loungeSitMin, loungeSitMax, cycle)
        }
    }

    /// First cycle opens with the sunrise salutation. Later cycles alternate
    /// sunrise and look-around.
    static func idleClip(cycle: Int) -> String {
        cycle == 0 || cycle % 2 == 0 ? "sunrise" : "look_around"
    }

    static func waypoint(for step: Step) -> String? {
        switch step {
        case .standCenter, .idleMove, .standAfterIdle, .walkCenter:
            return "wp_center"
        case .walkTea, .sitTea, .standAfterTea:
            return "wp_chair"
        case .walkLounge, .sitLounge:
            return "wp_lounge"
        }
    }

    static func isWalk(_ step: Step) -> Bool {
        step == .walkTea || step == .walkLounge || step == .walkCenter
    }

    static func isSit(_ step: Step) -> Bool {
        step == .sitTea || step == .sitLounge
    }

    /// After a user action, resume with stillness instead of an immediate walk.
    static func resumeStep(after activity: GardenActivity, waypoint: String) -> Step {
        switch activity {
        case .chat:
            return .sitTea
        case .focus, .stretch:
            return waypoint == "wp_lounge" ? .sitLounge : .standCenter
        case .radio:
            return .standAfterTea
        case .roam:
            if waypoint == "wp_chair" { return .standAfterTea }
            if waypoint == "wp_lounge" { return .walkCenter }
            return .standCenter
        }
    }

    private static func pick(_ lo: Double, _ hi: Double, _ cycle: Int) -> Double {
        let span = hi - lo
        let t = Double(abs(cycle) % 5) / 4.0
        return lo + span * t
    }
}

/// One pending autonomous step. A new token cancels every older callback.
struct GardenRoutineClock: Equatable, Sendable {
    private(set) var generation = 0
    private(set) var step: GardenRoutine.Step = .standCenter
    private(set) var cycle = 0
    private(set) var pending = false

    mutating func start(_ step: GardenRoutine.Step) -> Int {
        generation += 1
        self.step = step
        pending = true
        return generation
    }

    mutating func cancel() {
        generation += 1
        pending = false
    }

    mutating func finish(token: Int) -> Bool {
        guard pending, token == generation else { return false }
        pending = false
        if step == .walkCenter { cycle += 1 }
        step = GardenRoutine.next(after: step)
        return true
    }

    mutating func resume(at step: GardenRoutine.Step) -> Int {
        self.step = step
        return start(step)
    }
}
