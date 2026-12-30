import Foundation

/// Calm daytime garden life. SceneKit-free so the garden tests can check
/// counts, flight ranges, and time-of-day visibility.
enum GardenDayLife {
    static let rootName = "daytimeLifeRoot"
    static let butterfliesRootName = "butterfliesRoot"
    static let dragonfliesRootName = "dragonfliesRoot"
    static let breezeRootName = "breezeRoot"
    static let ladybugsRootName = "ladybugsRoot"

    static let butterflyCount = 4
    static let dragonflyCount = 2
    static let petalCount = 8
    static let ladybugCount = 2

    enum ButterflyTint: String, Equatable, Sendable {
        case monarch, sky, cream, lavender
    }

    struct Butterfly: Equatable, Sendable {
        var tint: ButterflyTint
        var flapDuration: Double
        var pause: Double
        var travel: Double
        var path: [GardenVec3]
    }

    struct Dragonfly: Equatable, Sendable {
        var hover: Double
        var dart: Double
        var path: [GardenVec3]
    }

    struct Petal: Equatable, Sendable {
        var size: Double
        var duration: Double
        var pause: Double
        var startDelay: Double
        var start: GardenVec3
        var end: GardenVec3
        var bob: Double
    }

    struct Ladybug: Equatable, Sendable {
        var position: GardenVec3
        var crawl: Double
    }

    static let butterflies: [Butterfly] = [
        Butterfly(tint: .monarch, flapDuration: 0.20, pause: 2.2, travel: 7.5, path: [
            GardenVec3(x: -2.9, y: 0.85, z: 2.3),
            GardenVec3(x: -1.6, y: 1.15, z: 1.4),
            GardenVec3(x: -2.4, y: 0.70, z: 0.4),
            GardenVec3(x: -3.1, y: 1.05, z: 1.6),
        ]),
        Butterfly(tint: .sky, flapDuration: 0.24, pause: 2.8, travel: 8.2, path: [
            GardenVec3(x: 2.4, y: 1.05, z: 1.8),
            GardenVec3(x: 1.2, y: 0.75, z: 0.6),
            GardenVec3(x: 2.8, y: 1.35, z: -0.4),
            GardenVec3(x: 1.8, y: 0.95, z: 1.1),
        ]),
        Butterfly(tint: .cream, flapDuration: 0.18, pause: 1.8, travel: 6.8, path: [
            GardenVec3(x: -0.6, y: 0.65, z: 2.6),
            GardenVec3(x: 0.8, y: 1.20, z: 1.7),
            GardenVec3(x: -0.2, y: 0.90, z: 0.5),
            GardenVec3(x: -1.4, y: 1.40, z: 1.9),
        ]),
        Butterfly(tint: .lavender, flapDuration: 0.28, pause: 3.2, travel: 8.8, path: [
            GardenVec3(x: 0.4, y: 1.45, z: -2.2),
            GardenVec3(x: -1.1, y: 1.10, z: -1.4),
            GardenVec3(x: 1.3, y: 1.55, z: -2.8),
            GardenVec3(x: 0.2, y: 0.95, z: -1.1),
        ]),
    ]

    static let dragonflies: [Dragonfly] = [
        Dragonfly(hover: 3.4, dart: 0.9, path: [
            GardenVec3(x: -2.6, y: 1.35, z: -2.4),
            GardenVec3(x: -0.4, y: 1.70, z: -3.1),
            GardenVec3(x: 1.6, y: 1.20, z: -2.6),
            GardenVec3(x: 0.2, y: 1.95, z: -1.8),
        ]),
        Dragonfly(hover: 4.4, dart: 1.2, path: [
            GardenVec3(x: 3.0, y: 1.15, z: 0.4),
            GardenVec3(x: 2.2, y: 1.55, z: 2.1),
            GardenVec3(x: 3.2, y: 0.95, z: -1.2),
            GardenVec3(x: 1.7, y: 1.85, z: 0.8),
        ]),
    ]

    static let petals: [Petal] = (0..<petalCount).map { index in
        let i = abs(index)
        let z = lerp(-2.8, 2.6, unit(i, 1))
        let y = lerp(0.55, 1.45, unit(i, 2))
        return Petal(
            size: lerp(0.025, 0.035, unit(i, 3)),
            duration: lerp(9.0, 15.0, unit(i, 4)),
            pause: lerp(3.5, 7.5, unit(i, 5)),
            startDelay: lerp(0.0, 8.0, unit(i, 6)),
            start: GardenVec3(x: -4.1, y: y, z: z),
            end: GardenVec3(x: 4.1, y: y + lerp(-0.18, 0.22, unit(i, 7)), z: z + lerp(-0.6, 0.6, unit(i, 8))),
            bob: lerp(0.06, 0.14, unit(i, 9)))
    }

    static let ladybugs: [Ladybug] = [
        Ladybug(position: GardenVec3(x: -1.48, y: 0.73, z: -0.18), crawl: 0.035),
        Ladybug(position: GardenVec3(x: 0.42, y: 0.03, z: 0.28), crawl: 0.028),
    ]

    /// Daytime life is the inverse of the night firefly factor.
    /// Even Light always shows the daytime garden so it can be inspected after dark.
    static func opacity(sample: GardenLighting.Sample, evenLight: Bool) -> Double {
        if evenLight { return 1 }
        return GardenMath.clamp(1.0 - sample.fireflyOpacity, 0, 1)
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
