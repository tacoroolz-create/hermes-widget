import Foundation

/// When Vera's garden root is allowed to translate. Idle, sit, radio, read,
/// and stretch keep her planted; only the walk clip may move `veraRoot`.
enum GardenLocomotion {
    static func translatesRoot(clip: String) -> Bool {
        clip == "walk"
    }

    static func shouldCancelWalk(playing clip: String) -> Bool {
        !translatesRoot(clip: clip)
    }
}
