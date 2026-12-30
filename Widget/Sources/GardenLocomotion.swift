import Foundation

/// When Vera's garden root is allowed to translate. Idle, sit, radio, read,
/// and stretch keep her planted; only the walk clip may move `veraRoot`.
enum GardenLocomotion {
    /// CMU graceful_lady_walk at 75% playback: 1.385 m/s * 0.75.
    static let walkSpeedMetersPerSecond = 1.039
    static let playbackTempo = 0.75
    static let sunriseTempo = 0.65
    /// Seamless stitched yoga-into-stretch clip.
    static let sunriseSalutationTempo = 0.70

    /// Calm standing dwell before an idle fidget, in seconds.
    static let fidgetDwellMin = 25.0
    static let fidgetDwellMax = 45.0
    /// Calm standing dwell before a waypoint stroll, in seconds.
    static let strollDwellMin = 30.0
    static let strollDwellMax = 55.0

    static func translatesRoot(clip: String) -> Bool {
        clip == "walk"
    }

    static func shouldCancelWalk(playing clip: String) -> Bool {
        !translatesRoot(clip: clip)
    }

    /// Slowed clips take longer on the wall clock: duration / speed.
    static func wallDuration(clipDuration: Double, speed: Double) -> Double {
        clipDuration / max(speed, 0.01)
    }

    static func fidgetDelay(pick: Int) -> Double {
        let span = fidgetDwellMax - fidgetDwellMin
        return fidgetDwellMin + Double(abs(pick) % Int(span + 1))
    }

    static func strollDelay(pick: Int) -> Double {
        let span = strollDwellMax - strollDwellMin
        return strollDwellMin + Double(abs(pick) % Int(span + 1))
    }
}
