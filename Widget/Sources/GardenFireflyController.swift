import AppKit
import RealityKit

/// Tiny chartreuse fireflies that drift and blink after dusk.
/// They use unlit shading so they glow without lighting the lawn.
@MainActor
final class GardenFireflyController {
    let root = Entity()
    private var flies: [(entity: Entity, spec: GardenFireflies.Spec)] = []
    private var started = Date()
    private var timer: Timer?

    init() {
        root.name = "firefliesRoot"
        GardenReality.setOpacity(root, 0)
        root.isEnabled = false
        for (index, spec) in GardenFireflies.specs.enumerated() {
            root.addChild(makeFirefly(index: index, spec: spec))
        }
        startMotion()
    }

    func apply(sample: GardenLighting.Sample, evenLight: Bool, animated: Bool) {
        _ = animated
        let opacity = Float(GardenFireflies.opacity(sample: sample, evenLight: evenLight))
        GardenReality.setOpacity(root, opacity)
        root.isEnabled = opacity > 0.02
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
        for item in flies {
            pose(item, time: t)
        }
    }

    private func makeFirefly(index: Int, spec: GardenFireflies.Spec) -> Entity {
        let glow = GardenReality.color(0.88, 1.0, 0.42)
        let node = GardenReality.sphere(
            radius: Float(GardenFireflies.radius),
            material: GardenReality.unlit(glow),
            name: "firefly_\(index)")
        node.position = GardenReality.vec(spec.position)
        GardenReality.setOpacity(node, 0)
        flies.append((node, spec))
        return node
    }

    private func pose(_ item: (entity: Entity, spec: GardenFireflies.Spec), time: TimeInterval) {
        let spec = item.spec
        let d = spec.drift
        let cycle = spec.driftDuration * 4
        let local = time.truncatingRemainder(dividingBy: cycle)
        let leg = Int(local / spec.driftDuration)
        let u = (local - Double(leg) * spec.driftDuration) / spec.driftDuration
        let origin = spec.position
        let lift = d * 0.18
        let points = [
            origin,
            GardenVec3(x: origin.x + d, y: origin.y + lift, z: origin.z + d * 0.55),
            GardenVec3(x: origin.x + d * 0.65, y: origin.y + lift * 0.6, z: origin.z + d * 1.25),
            GardenVec3(x: origin.x - d * 0.35, y: origin.y - lift * 0.4, z: origin.z + d * 0.70),
            origin,
        ]
        let from = points[min(leg, 3)]
        let to = points[min(leg + 1, 4)]
        item.entity.position = GardenReality.vec(from.lerp(to: to, t: u))

        var blink = time - spec.startDelay
        if blink < 0 {
            GardenReality.setOpacity(item.entity, 0)
            return
        }
        let blinkCycle = spec.darkPause + spec.fadeIn + spec.hold + spec.fadeOut
        blink = blink.truncatingRemainder(dividingBy: blinkCycle)
        let opacity: Double
        if blink < spec.darkPause {
            opacity = 0
        } else if blink < spec.darkPause + spec.fadeIn {
            opacity = 0.95 * (blink - spec.darkPause) / spec.fadeIn
        } else if blink < spec.darkPause + spec.fadeIn + spec.hold {
            opacity = 0.95
        } else {
            let fade = blink - spec.darkPause - spec.fadeIn - spec.hold
            opacity = 0.95 * (1 - fade / spec.fadeOut)
        }
        GardenReality.setOpacity(item.entity, Float(max(0, opacity)))
    }
}
