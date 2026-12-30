import Foundation

/// When Vera's garden root is allowed to translate. Idle, sit, radio, read,
/// and stretch keep her planted; only the walk clip may move `veraRoot`.
enum GardenLocomotion {
    /// Planted-foot speed for CMU 137_24 graceful_lady_walk (2.00 s loop).
    static let walkSpeedMetersPerSecond = 1.385

    static func translatesRoot(clip: String) -> Bool {
        clip == "walk"
    }

    static func shouldCancelWalk(playing clip: String) -> Bool {
        !translatesRoot(clip: clip)
    }
}
