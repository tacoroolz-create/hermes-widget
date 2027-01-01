import AppKit
import RealityKit

/// Rug, lava lamp, and pulsing floor circuits for the Synthwave Apartment.
@MainActor
final class GardenApartmentFillerController {
    let root = Entity()
    private var blobs: [(entity: Entity, index: Int)] = []
    private var pulses: [(entity: Entity, segment: GardenApartmentFiller.CircuitSegment, index: Int)] = []
    private var started = Date()
    private var timer: Timer?

    init() {
        root.name = GardenApartmentFiller.rootName
        root.addChild(makeRug())
        root.addChild(makeLavaLamp())
        root.addChild(makeCircuit())
        setVisible(false)
        startMotion()
    }

    func setVisible(_ on: Bool) {
        root.isEnabled = on
        GardenReality.setOpacity(root, on ? 1 : 0)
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
        for item in blobs {
            let rise = 2.4 + Double(item.index) * 0.25
            let cycle = rise * 2
            let local = t.truncatingRemainder(dividingBy: cycle)
            let goingUp = local < rise
            let u = goingUp ? local / rise : 1 - (local - rise) / rise
            let drift = sin(t / 1.6 * .pi) * (item.index % 2 == 0 ? 0.01 : -0.01)
            item.entity.position = SIMD3(
                Float(item.index - 2) * 0.008 + Float(drift),
                0.10 + Float(u) * 0.10,
                Float(sin(t / 1.6) * 0.006))
        }
        for item in pulses {
            let duration = 3.2 + Double(item.index) * 0.18
            let u = t.truncatingRemainder(dividingBy: duration) / duration
            let start = item.segment.start
            let end = item.segment.end
            item.entity.position = SIMD3(
                Float(start.x + (end.x - start.x) * u),
                Float(GardenApartmentFiller.circuitY) + 0.01,
                Float(start.z + (end.z - start.z) * u))
        }
    }

    private func makeRug() -> Entity {
        let node = GardenReality.box(
            width: Float(GardenApartmentFiller.rugWidth),
            height: 0.008,
            depth: Float(GardenApartmentFiller.rugDepth),
            color: GardenReality.color(0.18, 0.12, 0.20),
            roughness: 0.92,
            chamfer: 0.02,
            name: GardenApartmentFiller.rugName)
        node.position = GardenReality.vec(GardenApartmentFiller.rugCenter)
        let border = GardenReality.model(
            .generateBox(
                width: Float(GardenApartmentFiller.rugWidth) + 0.08,
                height: 0.006,
                depth: Float(GardenApartmentFiller.rugDepth) + 0.08,
                cornerRadius: 0.02),
            GardenReality.unlit(GardenReality.color(0.28, 0.42, 0.48)))
        border.position = SIMD3(0, -0.002, 0)
        node.addChild(border)
        return node
    }

    private func makeLavaLamp() -> Entity {
        let lamp = Entity()
        lamp.name = GardenApartmentFiller.lavaLampName
        lamp.position = GardenReality.vec(GardenApartmentFiller.lavaPosition)

        let metal = GardenReality.pbr(
            GardenReality.color(0.12, 0.12, 0.14), roughness: 0.28, metallic: 0.85)
        let base = GardenReality.cylinder(radius: 0.045, height: 0.05, material: metal)
        base.position = SIMD3(0, 0.025, 0)
        lamp.addChild(base)

        let glass = GardenReality.pbr(
            GardenReality.color(0.85, 0.45, 0.55, 0.28),
            roughness: 0.08,
            opacity: 0.35)
        let vessel = GardenReality.cylinder(radius: 0.038, height: 0.22, material: glass)
        vessel.position = SIMD3(0, 0.16, 0)
        lamp.addChild(vessel)

        let cap = GardenReality.cylinder(radius: 0.04, height: 0.03, material: metal)
        cap.position = SIMD3(0, 0.285, 0)
        lamp.addChild(cap)

        for index in 0..<GardenApartmentFiller.lavaBlobCount {
            let amber = index % 2 == 0
            let glow = amber
                ? GardenReality.color(0.95, 0.62, 0.28, 0.9)
                : GardenReality.color(0.86, 0.28, 0.62, 0.9)
            let blob = GardenReality.sphere(
                radius: Float(0.012 + Double(index % 3) * 0.004),
                material: GardenReality.unlit(glow, opacity: 0.9))
            blob.position = SIMD3(Float(index - 2) * 0.008, 0.10, 0)
            lamp.addChild(blob)
            blobs.append((blob, index))
        }

        let light = PointLight()
        light.light = PointLightComponent(
            color: GardenReality.color(0.95, 0.48, 0.42),
            intensity: Float(GardenApartmentFiller.lavaLightIntensity) * 7.2,
            attenuationRadius: Float(GardenApartmentFiller.lavaAttenuationEnd),
            attenuationFalloffExponent: 2)
        light.position = SIMD3(0, 0.16, 0)
        lamp.addChild(light)
        return lamp
    }

    private func makeCircuit() -> Entity {
        let circuit = Entity()
        circuit.name = GardenApartmentFiller.circuitName
        for (index, segment) in GardenApartmentFiller.circuitSegments.enumerated() {
            circuit.addChild(makeTrace(segment, index: index))
        }
        for index in 0..<GardenApartmentFiller.pulseCount {
            let segment = GardenApartmentFiller.circuitSegments[index % GardenApartmentFiller.circuitSegments.count]
            circuit.addChild(makePulse(along: segment, index: index))
        }
        return circuit
    }

    private func makeTrace(_ segment: GardenApartmentFiller.CircuitSegment, index: Int) -> Entity {
        let dx = segment.end.x - segment.start.x
        let dz = segment.end.z - segment.start.z
        let length = max(0.01, (dx * dx + dz * dz).squareRoot())
        let color = segment.violet
            ? GardenReality.color(0.73, 0.40, 1.0, 0.85)
            : GardenReality.color(0.00, 0.90, 1.0, 0.85)
        let node = GardenReality.model(
            .generateBox(
                width: Float(length),
                height: 0.004,
                depth: Float(GardenApartmentFiller.circuitWidth)),
            GardenReality.unlit(color, opacity: 0.85))
        node.position = SIMD3(
            Float((segment.start.x + segment.end.x) / 2),
            Float(GardenApartmentFiller.circuitY),
            Float((segment.start.z + segment.end.z) / 2))
        node.orientation = GardenReality.yaw(atan2(dx, dz) - .pi / 2)
        let corner = GardenReality.sphere(radius: 0.018, material: GardenReality.unlit(color, opacity: 0.85))
        corner.position = SIMD3(
            Float(segment.start.x),
            Float(GardenApartmentFiller.circuitY),
            Float(segment.start.z))
        let holder = Entity()
        holder.name = "circuit_\(index)"
        holder.addChild(node)
        holder.addChild(corner)
        return holder
    }

    private func makePulse(along segment: GardenApartmentFiller.CircuitSegment, index: Int) -> Entity {
        let pulse = GardenReality.sphere(
            radius: 0.016,
            material: GardenReality.unlit(GardenReality.color(0.85, 0.98, 1.0)))
        pulse.position = SIMD3(
            Float(segment.start.x),
            Float(GardenApartmentFiller.circuitY) + 0.01,
            Float(segment.start.z))
        pulses.append((pulse, segment, index))
        return pulse
    }
}
