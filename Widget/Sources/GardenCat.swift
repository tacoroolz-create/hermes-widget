import Foundation

/// Garden companion cat. The USDZ is optional; nothing is drawn when it is missing.
enum GardenCat {
    static let defaultsKey = "veraCity.gardenCat.visible"
    static let defaultVisible = true
    static let nodeName = "GardenCat"
    static let assetFile = "prop_garden_cat.usdz"
    static let position = GardenVec3(x: -1.25, y: 0.0, z: 1.35)
    static let breathMin = 1.0
    static let breathMax = 1.025
    static let breathDuration = 3.2
    static let petDuration = 1.15

    static func shouldRender(assetPresent: Bool, visible: Bool) -> Bool {
        assetPresent && visible
    }

    static func facingYaw() -> Double {
        // Face gently inward toward the tea table / lawn center.
        GardenVec3(x: position.x, y: 0, z: position.z)
            .yaw(toward: GardenVec3(x: -0.4, y: 0, z: 0.2))
    }

    static func breathScale(at time: Double) -> Double {
        let phase = (sin((time / breathDuration) * 2 * Double.pi - Double.pi / 2) + 1) / 2
        return GardenMath.lerp(breathMin, breathMax, phase)
    }

    static func petReaction() -> (toast: String, purr: Bool, heart: Bool) {
        ("The garden cat stretches and purrs.", true, true)
    }
}
