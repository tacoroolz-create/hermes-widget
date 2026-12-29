import Foundation

/// When Vera's garden root is allowed to translate. Idle, sit, radio, read,
/// and stretch keep her planted; only the walk clip may move `veraRoot`.
enum GardenLocomotion {
    /// Planted-foot speed for the retargeted Walk_Formal_Loop clip:
    /// 1.193 m stride / 1.3333 s cycle.
    static let walkSpeedMetersPerSecond = 0.895

    static func translatesRoot(clip: String) -> Bool {
        clip == "walk"
    }

    static func shouldCancelWalk(playing clip: String) -> Bool {
        !translatesRoot(clip: clip)
    }
}
