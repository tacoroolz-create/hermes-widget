import Foundation

/// Metres in the garden's Y-up frame. Foundation only, so the layout,
/// path, lighting and state-machine tests compile without SceneKit.
struct GardenVec3: Equatable, Sendable {
    var x: Double
    var y: Double
    var z: Double

    static let zero = GardenVec3(x: 0, y: 0, z: 0)

    init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    init(_ xyz: [Double]) {
        self.x = xyz.count > 0 ? xyz[0] : 0
        self.y = xyz.count > 1 ? xyz[1] : 0
        self.z = xyz.count > 2 ? xyz[2] : 0
    }

    var array: [Double] { [x, y, z] }

    func distance(to other: GardenVec3) -> Double {
        let dx = x - other.x, dy = y - other.y, dz = z - other.z
        return (dx * dx + dy * dy + dz * dz).squareRoot()
    }

    func lerp(to other: GardenVec3, t: Double) -> GardenVec3 {
        GardenVec3(x: x + (other.x - x) * t,
                   y: y + (other.y - y) * t,
                   z: z + (other.z - z) * t)
    }

    /// Yaw that faces `target` when rotationY 0 looks down +Z.
    func yaw(toward target: GardenVec3) -> Double {
        atan2(target.x - x, target.z - z)
    }
}

enum GardenMath {
    static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        min(max(v, lo), hi)
    }

    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    /// Shortest signed turn from `from` to `to`, in radians.
    static func shortestAngle(from: Double, to: Double) -> Double {
        var d = to - from
        while d > .pi { d -= 2 * .pi }
        while d < -.pi { d += 2 * .pi }
        return d
    }

    static func lerpAngle(from: Double, to: Double, t: Double) -> Double {
        from + shortestAngle(from: from, to: to) * t
    }
}
