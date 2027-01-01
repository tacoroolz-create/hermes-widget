import Foundation

/// Cozy garden camera: zoom, gentle orbit, and scenic view presets.
/// SceneKit-free so unit tests can clamp distance and framing without a view.
enum GardenCamera {
    enum Preset: String, CaseIterable, Sendable {
        case fullGarden
        case closeOnVera
        case teaCorner
        case chaiseLounge

        var menuTitle: String { menuTitle(for: .vera) }

        func menuTitle(for character: GardenRoster.Character) -> String {
            switch self {
            case .fullGarden: return "Full Garden"
            case .closeOnVera: return "Close on \(character.menuTitle)"
            case .teaCorner: return "Tea Corner"
            case .chaiseLounge: return "Chaise Lounge"
            }
        }
    }

    struct Pose: Equatable, Sendable {
        var lookAt: GardenVec3
        var distance: Double
        var yaw: Double
        var pitch: Double
        var fovDegrees: Double
        var preset: Preset
        var followVera: Bool
    }

    static let minDistance = 2.2
    static let maxDistance = 13.5
    static let minPitch = 8.0 * Double.pi / 180.0
    static let maxPitch = 68.0 * Double.pi / 180.0
    static let orbitYawLimit = Double.pi
    static let zoomStep = 0.62
    static let scrollSensitivity = 0.085
    static let pinchSensitivity = 4.4
    static let dragSensitivity = 0.0048
    static let invertHorizontalOrbit = true
    static let invertVerticalOrbit = false
    static let invertScrollZoom = false
    static let clickSlopPoints = 5.0
    static let followHeight = 0.92
    static let closeDistance = 4.35
    static let teaLookAt = GardenVec3(x: -1.85, y: 0.62, z: -0.15)
    static let chaiseLookAt = GardenVec3(x: 2.20, y: 0.52, z: -0.45)

    static func clampDistance(_ value: Double) -> Double {
        GardenMath.clamp(value, minDistance, maxDistance)
    }

    static func clampPitch(_ value: Double) -> Double {
        GardenMath.clamp(value, minPitch, maxPitch)
    }

    static func clampYaw(_ yaw: Double, around home: Double) -> Double {
        _ = home
        var wrapped = yaw.truncatingRemainder(dividingBy: 2 * Double.pi)
        if wrapped > Double.pi { wrapped -= 2 * Double.pi }
        if wrapped < -Double.pi { wrapped += 2 * Double.pi }
        return wrapped
    }

    static func pose(from camera: GardenLayout.Camera) -> Pose {
        let dx = camera.position.x - camera.lookAt.x
        let dy = camera.position.y - camera.lookAt.y
        let dz = camera.position.z - camera.lookAt.z
        let distance = max(0.001, (dx * dx + dy * dy + dz * dz).squareRoot())
        let yaw = atan2(dx, dz)
        let pitch = atan2(dy, (dx * dx + dz * dz).squareRoot())
        return Pose(
            lookAt: camera.lookAt,
            distance: clampDistance(distance),
            yaw: yaw,
            pitch: clampPitch(pitch),
            fovDegrees: camera.fovDegrees,
            preset: .fullGarden,
            followVera: false)
    }

    static func position(of pose: Pose) -> GardenVec3 {
        let horiz = pose.distance * cos(pose.pitch)
        return GardenVec3(
            x: pose.lookAt.x + horiz * sin(pose.yaw),
            y: pose.lookAt.y + pose.distance * sin(pose.pitch),
            z: pose.lookAt.z + horiz * cos(pose.yaw))
    }

    static func zoom(_ pose: Pose, delta: Double) -> Pose {
        var next = pose
        next.distance = clampDistance(pose.distance + delta)
        if next.preset != .closeOnVera { next.followVera = false }
        return next
    }

    static func zoomIn(_ pose: Pose) -> Pose { zoom(pose, delta: -zoomStep) }
    static func zoomOut(_ pose: Pose) -> Pose { zoom(pose, delta: zoomStep) }

    static func orbit(_ pose: Pose, deltaX: Double, deltaY: Double = 0, homeYaw: Double) -> Pose {
        var next = pose
        let signedX = invertHorizontalOrbit ? -deltaX : deltaX
        next.yaw = clampYaw(pose.yaw + signedX * dragSensitivity, around: homeYaw)
        let signedY = invertVerticalOrbit ? -deltaY : deltaY
        next.pitch = clampPitch(pose.pitch + signedY * dragSensitivity)
        next.followVera = pose.preset == .closeOnVera
        return next
    }

    static func apply(preset: Preset, home: Pose, vera: GardenVec3) -> Pose {
        var next = home
        next.preset = preset
        switch preset {
        case .fullGarden:
            next.followVera = false
        case .closeOnVera:
            next.lookAt = GardenVec3(x: vera.x, y: followHeight, z: vera.z)
            next.distance = clampDistance(closeDistance)
            next.followVera = true
        case .teaCorner:
            next.lookAt = teaLookAt
            next.distance = clampDistance(6.1)
            next.followVera = false
        case .chaiseLounge:
            next.lookAt = chaiseLookAt
            next.distance = clampDistance(6.0)
            next.followVera = false
        }
        next.distance = clampDistance(next.distance)
        next.pitch = clampPitch(next.pitch)
        return next
    }

    static func follow(_ pose: Pose, vera: GardenVec3) -> Pose {
        guard pose.followVera else { return pose }
        var next = pose
        next.lookAt = GardenVec3(x: vera.x, y: followHeight, z: vera.z)
        return next
    }

    static func isClick(dx: Double, dy: Double) -> Bool {
        (dx * dx + dy * dy).squareRoot() <= clickSlopPoints
    }
}
