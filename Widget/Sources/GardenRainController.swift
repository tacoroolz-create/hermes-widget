import AppKit
import RealityKit

/// Soft translucent rain streaks. Hidden until the rain slider leaves zero.
@MainActor
final class GardenRainController {
    let root = Entity()
    private var streaks: [(entity: Entity, x: Float, z: Float, duration: Double)] = []
    private var started = Date()
    private var timer: Timer?

    init() {
        root.name = "gardenRainRoot"
        GardenReality.setOpacity(root, 0)
        root.isEnabled = false
        for index in 0..<42 {
            let streak = makeStreak(index: index)
            root.addChild(streak)
        }
        startMotion()
    }

    func apply(rain: Double, animated: Bool) {
        _ = animated
        let opacity = Float(GardenAmbience.rainVisualOpacity(rain))
        GardenReality.setOpacity(root, opacity)
        root.isEnabled = opacity > 0.01
    }

    private func startMotion() {
        started = Date()
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            GardenActor.onMain { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let t = Date().timeIntervalSince(started)
        for item in streaks {
            let u = t.truncatingRemainder(dividingBy: item.duration) / item.duration
            item.entity.position = SIMD3(item.x, 2.4 - Float(u) * 3.1, item.z)
        }
    }

    private func makeStreak(index: Int) -> Entity {
        let height = Float(0.28 + Double(index % 5) * 0.04)
        let node = GardenReality.box(
            width: 0.008, height: height, depth: 0.008,
            color: GardenReality.color(0.78, 0.86, 0.92, 0.55))
        if var model = node.components[ModelComponent.self] {
            model.materials = [GardenReality.unlit(GardenReality.color(0.78, 0.86, 0.92), opacity: 0.55)]
            node.components.set(model)
        }
        let x = Float(-3.8 + Double(index % 11) * 0.74)
        let z = Float(-3.4 + Double((index * 3) % 10) * 0.72)
        node.position = SIMD3(x, 2.4, z)
        streaks.append((node, x, z, 0.85 + Double(index % 4) * 0.08))
        return node
    }
}
