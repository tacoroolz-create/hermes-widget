import AppKit
import RealityKit

/// Butterflies, dragonflies, drifting petals, and two quiet ladybugs.
/// Visible in daylight and Even Light; fades out as dusk fireflies fade in.
@MainActor
final class GardenDayLifeController {
    let root = Entity()
    let butterfliesRoot = Entity()
    let dragonfliesRoot = Entity()
    let breezeRoot = Entity()
    let ladybugsRoot = Entity()

    private var started = Date()
    private var timer: Timer?
    private var butterflies: [(entity: Entity, left: Entity, right: Entity, spec: GardenDayLife.Butterfly)] = []
    private var dragonflies: [(entity: Entity, wings: [Entity], spec: GardenDayLife.Dragonfly)] = []
    private var petals: [(entity: Entity, spec: GardenDayLife.Petal)] = []
    private var ladybugs: [(entity: Entity, spec: GardenDayLife.Ladybug)] = []

    init() {
        root.name = GardenDayLife.rootName
        butterfliesRoot.name = GardenDayLife.butterfliesRootName
        dragonfliesRoot.name = GardenDayLife.dragonfliesRootName
        breezeRoot.name = GardenDayLife.breezeRootName
        ladybugsRoot.name = GardenDayLife.ladybugsRootName
        GardenReality.setOpacity(root, 0)
        root.isEnabled = false
        root.addChild(butterfliesRoot)
        root.addChild(dragonfliesRoot)
        root.addChild(breezeRoot)
        root.addChild(ladybugsRoot)

        for (index, spec) in GardenDayLife.butterflies.enumerated() {
            butterfliesRoot.addChild(makeButterfly(index: index, spec: spec))
        }
        for (index, spec) in GardenDayLife.dragonflies.enumerated() {
            dragonfliesRoot.addChild(makeDragonfly(index: index, spec: spec))
        }
        for (index, spec) in GardenDayLife.petals.enumerated() {
            breezeRoot.addChild(makePetal(index: index, spec: spec))
        }
        for (index, spec) in GardenDayLife.ladybugs.enumerated() {
            ladybugsRoot.addChild(makeLadybug(index: index, spec: spec))
        }
        startMotion()
    }

    func apply(sample: GardenLighting.Sample, evenLight: Bool, animated: Bool) {
        _ = animated
        let opacity = Float(GardenDayLife.opacity(sample: sample, evenLight: evenLight))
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
        for item in butterflies {
            poseButterfly(item, time: t)
        }
        for item in dragonflies {
            poseDragonfly(item, time: t)
        }
        for item in petals {
            posePetal(item, time: t)
        }
        for item in ladybugs {
            poseLadybug(item, time: t)
        }
    }

    private func makeButterfly(index: Int, spec: GardenDayLife.Butterfly) -> Entity {
        let node = Entity()
        node.name = "butterfly_\(index)"
        node.position = GardenReality.vec(spec.path[0])

        let body = GardenReality.cylinder(
            radius: 0.006, height: 0.038,
            material: GardenReality.pbr(GardenReality.color(0.16, 0.16, 0.16), roughness: 0.62, doubleSided: true))
        body.orientation = GardenReality.euler(x: .pi / 2, y: 0, z: 0)
        node.addChild(body)

        let color = butterflyColor(spec.tint)
        let left = wingPivot(name: "leftWing", x: -0.004, color: color, mirrored: false)
        let right = wingPivot(name: "rightWing", x: 0.004, color: color, mirrored: true)
        node.addChild(left)
        node.addChild(right)
        butterflies.append((node, left, right, spec))
        return node
    }

    private func makeDragonfly(index: Int, spec: GardenDayLife.Dragonfly) -> Entity {
        let node = Entity()
        node.name = "dragonfly_\(index)"
        node.position = GardenReality.vec(spec.path[0])

        let body = GardenReality.cylinder(
            radius: 0.0045, height: 0.075,
            material: GardenReality.pbr(
                GardenReality.color(0.18, 0.52, 0.58), roughness: 0.28, metallic: 0.35))
        body.orientation = GardenReality.euler(x: .pi / 2, y: 0, z: 0)
        node.addChild(body)

        var wings: [Entity] = []
        let wingColor = GardenReality.color(0.78, 0.90, 0.94, 0.42)
        for (wingIndex, offset) in [(-0.012, 0.012), (0.012, 0.012), (-0.012, -0.010), (0.012, -0.010)].enumerated() {
            let pivot = Entity()
            pivot.name = "dragonWing_\(wingIndex)"
            pivot.position = SIMD3(Float(offset.0), 0.002, Float(offset.1))
            let wing = GardenReality.plane(
                width: 0.034, height: 0.010,
                material: GardenReality.pbr(wingColor, roughness: 0.22, metallic: 0.18, opacity: 0.55, doubleSided: true))
            wing.position = SIMD3(offset.0 < 0 ? -0.016 : 0.016, 0, 0)
            pivot.addChild(wing)
            node.addChild(pivot)
            wings.append(pivot)
        }
        dragonflies.append((node, wings, spec))
        return node
    }

    private func makePetal(index: Int, spec: GardenDayLife.Petal) -> Entity {
        let palette = [
            GardenReality.color(0.96, 0.78, 0.82, 0.92),
            GardenReality.color(0.98, 0.94, 0.86, 0.92),
            GardenReality.color(0.98, 0.98, 0.98, 0.90),
        ]
        let node = GardenReality.plane(
            width: Float(spec.size), height: Float(spec.size * 0.62),
            material: GardenReality.pbr(palette[index % palette.count], roughness: 0.72, opacity: 0.9, doubleSided: true),
            name: "petal_\(index)")
        node.position = GardenReality.vec(spec.start)
        GardenReality.setOpacity(node, 0)
        petals.append((node, spec))
        return node
    }

    private func makeLadybug(index: Int, spec: GardenDayLife.Ladybug) -> Entity {
        let node = Entity()
        node.name = "ladybug_\(index)"
        node.position = GardenReality.vec(spec.position)

        let shell = GardenReality.sphere(
            radius: 0.008,
            material: GardenReality.pbr(GardenReality.color(0.78, 0.12, 0.10), roughness: 0.22, metallic: 0.08))
        shell.scale = SIMD3(1.0, 0.62, 1.15)
        node.addChild(shell)

        let head = GardenReality.sphere(
            radius: 0.0034,
            material: GardenReality.pbr(GardenReality.color(0.08, 0.08, 0.08), roughness: 0.62, doubleSided: true))
        head.position = SIMD3(0, 0.001, 0.009)
        node.addChild(head)

        for (dotIndex, offset) in [(-0.003, 0.002), (0.003, 0.002), (-0.0025, -0.002), (0.0025, -0.002)].enumerated() {
            let dot = GardenReality.sphere(
                radius: 0.0015,
                material: GardenReality.pbr(GardenReality.color(0.06, 0.06, 0.06), roughness: 0.62))
            dot.name = "ladybugDot_\(dotIndex)"
            dot.position = SIMD3(Float(offset.0), 0.0045, Float(offset.1))
            node.addChild(dot)
        }
        ladybugs.append((node, spec))
        return node
    }

    private func wingPivot(name: String, x: CGFloat, color: NSColor, mirrored: Bool) -> Entity {
        let wing = GardenReality.plane(
            width: 0.028, height: 0.018,
            material: GardenReality.pbr(color, roughness: 0.62, metallic: 0.04, doubleSided: true))
        wing.position = SIMD3(mirrored ? 0.014 : -0.014, 0, 0)
        wing.orientation = GardenReality.euler(x: -0.35, y: 0, z: 0)
        let pivot = Entity()
        pivot.name = name
        pivot.position = SIMD3(Float(x), 0.002, 0)
        pivot.addChild(wing)
        return pivot
    }

    private func poseButterfly(
        _ item: (entity: Entity, left: Entity, right: Entity, spec: GardenDayLife.Butterfly),
        time: TimeInterval
    ) {
        let flap = sin(time / item.spec.flapDuration * .pi)
        item.left.orientation = GardenReality.euler(x: 0, y: 0, z: Float(0.10 + 0.45 * flap))
        item.right.orientation = GardenReality.euler(x: 0, y: 0, z: Float(-0.10 - 0.45 * flap))
        let pose = pathPose(path: item.spec.path, travel: item.spec.travel, pause: item.spec.pause, time: time)
        item.entity.position = pose.position
        item.entity.orientation = GardenReality.yaw(pose.yaw)
    }

    private func poseDragonfly(
        _ item: (entity: Entity, wings: [Entity], spec: GardenDayLife.Dragonfly),
        time: TimeInterval
    ) {
        let flutter = sin(time / 0.05 * .pi)
        for (index, wing) in item.wings.enumerated() {
            let sign: Float = index % 2 == 0 ? 1 : -1
            wing.orientation = GardenReality.euler(x: 0, y: 0, z: sign * 0.12 * Float(flutter))
        }
        let cycle = Double(item.spec.path.count) * (item.spec.hover + item.spec.dart)
        var local = time.truncatingRemainder(dividingBy: max(cycle, 0.1))
        for index in item.spec.path.indices {
            if local <= item.spec.hover {
                let bob = sin(local / item.spec.hover * .pi) * 0.03
                var position = GardenReality.vec(item.spec.path[index])
                position.y += Float(bob)
                item.entity.position = position
                return
            }
            local -= item.spec.hover
            if local <= item.spec.dart {
                let next = item.spec.path[(index + 1) % item.spec.path.count]
                let t = local / item.spec.dart
                let from = item.spec.path[index]
                item.entity.position = GardenReality.vec(from.lerp(to: next, t: t))
                item.entity.orientation = GardenReality.yaw(from.yaw(toward: next))
                return
            }
            local -= item.spec.dart
        }
    }

    private func posePetal(_ item: (entity: Entity, spec: GardenDayLife.Petal), time: TimeInterval) {
        let spec = item.spec
        let cycle = spec.duration + spec.pause + 1.3
        var local = time - spec.startDelay
        if local < 0 {
            GardenReality.setOpacity(item.entity, 0)
            item.entity.position = GardenReality.vec(spec.start)
            return
        }
        local = local.truncatingRemainder(dividingBy: cycle)
        if local < 0.6 {
            GardenReality.setOpacity(item.entity, Float(local / 0.6) * 0.9)
            item.entity.position = GardenReality.vec(spec.start)
            return
        }
        local -= 0.6
        if local < spec.duration {
            let t = local / spec.duration
            let mid = GardenVec3(
                x: (spec.start.x + spec.end.x) * 0.5,
                y: spec.start.y + spec.bob,
                z: (spec.start.z + spec.end.z) * 0.5)
            let position = t < 0.5
                ? spec.start.lerp(to: mid, t: t * 2)
                : mid.lerp(to: spec.end, t: (t - 0.5) * 2)
            item.entity.position = GardenReality.vec(position)
            item.entity.orientation = GardenReality.euler(
                x: Float(1.4 * t), y: Float(0.8 * t), z: Float(1.1 * t))
            GardenReality.setOpacity(item.entity, 0.9)
            return
        }
        local -= spec.duration
        if local < 0.7 {
            GardenReality.setOpacity(item.entity, Float(1 - local / 0.7) * 0.9)
            return
        }
        GardenReality.setOpacity(item.entity, 0)
        item.entity.position = GardenReality.vec(spec.start)
    }

    private func poseLadybug(_ item: (entity: Entity, spec: GardenDayLife.Ladybug), time: TimeInterval) {
        let cycle = 6.5 + 2.4 + 6.5 + 3.1
        var local = time.truncatingRemainder(dividingBy: cycle)
        let crawl = item.spec.crawl
        let origin = item.spec.position
        if local < 6.5 {
            let t = local / 6.5
            item.entity.position = GardenReality.vec(
                origin.x + crawl * t, origin.y, origin.z + crawl * 0.4 * t)
            return
        }
        local -= 6.5
        if local < 2.4 {
            item.entity.position = GardenReality.vec(
                origin.x + crawl, origin.y, origin.z + crawl * 0.4)
            return
        }
        local -= 2.4
        if local < 6.5 {
            let t = local / 6.5
            item.entity.position = GardenReality.vec(
                origin.x + crawl * (1 - t), origin.y, origin.z + crawl * 0.4 * (1 - t))
            return
        }
        item.entity.position = GardenReality.vec(origin)
    }

    private func pathPose(path: [GardenVec3], travel: Double, pause: Double, time: TimeInterval)
        -> (position: SIMD3<Float>, yaw: Double)
    {
        let cycle = Double(path.count) * (travel + pause)
        var local = time.truncatingRemainder(dividingBy: max(cycle, 0.1))
        for index in path.indices {
            let current = path[index]
            let next = path[(index + 1) % path.count]
            if local <= travel {
                let t = local / travel
                return (GardenReality.vec(current.lerp(to: next, t: t)), current.yaw(toward: next))
            }
            local -= travel
            if local <= pause {
                return (GardenReality.vec(next), current.yaw(toward: next))
            }
            local -= pause
        }
        return (GardenReality.vec(path[0]), 0)
    }

    private func butterflyColor(_ tint: GardenDayLife.ButterflyTint) -> NSColor {
        switch tint {
        case .monarch: return GardenReality.color(0.90, 0.52, 0.18)
        case .sky: return GardenReality.color(0.62, 0.78, 0.92)
        case .cream: return GardenReality.color(0.95, 0.88, 0.58)
        case .lavender: return GardenReality.color(0.72, 0.64, 0.82)
        }
    }
}
