import Foundation

/// Dusk and night fireflies. SceneKit-free so the garden tests can check
/// count, placement, blink timing, and time-of-day visibility.
enum GardenFireflies {
    static let count = 20
    static let radius = 0.020
    static let color = GardenLighting.RGB(r: 0.88, g: 1.0, b: 0.42)

    struct Spec: Equatable, Sendable {
        var position: GardenVec3
        var drift: Double
        var driftDuration: Double
        var darkPause: Double
        var fadeIn: Double
        var hold: Double
        var fadeOut: Double
        var startDelay: Double
    }

    static func spec(index: Int) -> Spec {
        let i = abs(index)
        let x = lerp(-3.6, 3.6, unit(i, 1))
        let y = lerp(0.35, 1.95, unit(i, 2))
        let z = lerp(-3.4, 3.2, unit(i, 3))
        return Spec(
            position: GardenVec3(x: x, y: y, z: z),
            drift: lerp(0.25, 0.55, unit(i, 4)),
            driftDuration: lerp(4.0, 8.0, unit(i, 5)),
            darkPause: lerp(1.5, 4.5, unit(i, 6)),
            fadeIn: lerp(0.5, 0.9, unit(i, 7)),
            hold: lerp(0.3, 0.7, unit(i, 8)),
            fadeOut: lerp(0.7, 1.2, unit(i, 9)),
            startDelay: lerp(0.0, 3.2, unit(i, 10)))
    }

    static var specs: [Spec] { (0..<count).map(spec(index:)) }

    /// Visible at dusk and night. Hidden in daylight and whenever Even Light is on.
    static func opacity(sample: GardenLighting.Sample, evenLight: Bool) -> Double {
        evenLight ? 0 : GardenMath.clamp(sample.fireflyOpacity, 0, 1)
    }

    static func isVisible(sample: GardenLighting.Sample, evenLight: Bool) -> Bool {
        opacity(sample: sample, evenLight: evenLight) > 0.02
    }

    private static func unit(_ index: Int, _ salt: Int) -> Double {
        let mixed = abs((index &* 1_103_515_245 &+ salt &* 12_345) % 10_000)
        return Double(mixed) / 9_999.0
    }

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }
}
