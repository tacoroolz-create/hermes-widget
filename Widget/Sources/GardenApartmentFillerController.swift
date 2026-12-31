import AppKit
import SceneKit

/// Rug, lava lamp, and pulsing floor circuits for the Synthwave Apartment.
final class GardenApartmentFillerController {
    let root = SCNNode()

    init() {
        root.name = GardenApartmentFiller.rootName
        root.addChildNode(makeRug())
        root.addChildNode(makeLavaLamp())
        root.addChildNode(makeCircuit())
        setVisible(false)
    }

    func setVisible(_ on: Bool) {
        root.isHidden = !on
        root.opacity = on ? 1 : 0
    }

    private func makeRug() -> SCNNode {
        let plane = SCNBox(
            width: CGFloat(GardenApartmentFiller.rugWidth),
            height: 0.008,
            length: CGFloat(GardenApartmentFiller.rugDepth),
            chamferRadius: 0.02)
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = NSColor(srgbRed: 0.18, green: 0.12, blue: 0.20, alpha: 1)
        mat.roughness.contents = 0.92
        mat.metalness.contents = 0
        mat.specular.contents = NSColor.black
        plane.materials = [mat]
        let node = SCNNode(geometry: plane)
        node.name = GardenApartmentFiller.rugName
        node.position = SCNVector3(
            GardenApartmentFiller.rugCenter.x,
            GardenApartmentFiller.rugY,
            GardenApartmentFiller.rugCenter.z)
        let border = SCNBox(
            width: CGFloat(GardenApartmentFiller.rugWidth) + 0.08,
            height: 0.006,
            length: CGFloat(GardenApartmentFiller.rugDepth) + 0.08,
            chamferRadius: 0.02)
        let borderMat = SCNMaterial()
        borderMat.lightingModel = .constant
        borderMat.diffuse.contents = NSColor(srgbRed: 0.28, green: 0.42, blue: 0.48, alpha: 1)
        border.materials = [borderMat]
        let borderNode = SCNNode(geometry: border)
        borderNode.position = SCNVector3(0, -0.002, 0)
        node.addChildNode(borderNode)
        return node
    }

    private func makeLavaLamp() -> SCNNode {
        let lamp = SCNNode()
        lamp.name = GardenApartmentFiller.lavaLampName
        lamp.position = SCNVector3(
            GardenApartmentFiller.lavaPosition.x,
            GardenApartmentFiller.lavaPosition.y,
            GardenApartmentFiller.lavaPosition.z)

        let metal = SCNMaterial()
        metal.lightingModel = .physicallyBased
        metal.diffuse.contents = NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1)
        metal.metalness.contents = 0.85
        metal.roughness.contents = 0.28

        let base = SCNNode(geometry: SCNCylinder(radius: 0.045, height: 0.05))
        base.geometry?.materials = [metal]
        base.position = SCNVector3(0, 0.025, 0)
        lamp.addChildNode(base)

        let glass = SCNMaterial()
        glass.lightingModel = .physicallyBased
        glass.diffuse.contents = NSColor(srgbRed: 0.85, green: 0.45, blue: 0.55, alpha: 0.28)
        glass.transparency = 0.35
        glass.roughness.contents = 0.08
        let vessel = SCNNode(geometry: SCNCylinder(radius: 0.038, height: 0.22))
        vessel.geometry?.materials = [glass]
        vessel.position = SCNVector3(0, 0.16, 0)
        lamp.addChildNode(vessel)

        let cap = SCNNode(geometry: SCNCylinder(radius: 0.04, height: 0.03))
        cap.geometry?.materials = [metal]
        cap.position = SCNVector3(0, 0.285, 0)
        lamp.addChildNode(cap)

        for index in 0..<GardenApartmentFiller.lavaBlobCount {
            let blob = SCNNode(geometry: SCNSphere(radius: CGFloat(0.012 + Double(index % 3) * 0.004)))
            let glow = SCNMaterial()
            glow.lightingModel = .constant
            let amber = index % 2 == 0
            glow.diffuse.contents = amber
                ? NSColor(srgbRed: 0.95, green: 0.62, blue: 0.28, alpha: 0.9)
                : NSColor(srgbRed: 0.86, green: 0.28, blue: 0.62, alpha: 0.9)
            glow.emission.contents = glow.diffuse.contents
            blob.geometry?.materials = [glow]
            blob.position = SCNVector3(CGFloat(index - 2) * 0.008, 0.10, 0)
            let rise = SCNAction.moveBy(x: 0, y: 0.10, z: 0, duration: 2.4 + Double(index) * 0.25)
            rise.timingMode = .easeInEaseOut
            let fall = rise.reversed()
            let drift = SCNAction.moveBy(x: CGFloat(index % 2 == 0 ? 0.01 : -0.01), y: 0, z: 0.006, duration: 1.6)
            blob.runAction(.repeatForever(.sequence([
                .group([rise, drift]),
                .group([fall, drift.reversed()]),
            ])))
            lamp.addChildNode(blob)
        }

        let light = SCNLight()
        light.type = .omni
        light.color = NSColor(srgbRed: 0.95, green: 0.48, blue: 0.42, alpha: 1)
        light.intensity = CGFloat(GardenApartmentFiller.lavaLightIntensity)
        light.attenuationStartDistance = CGFloat(GardenApartmentFiller.lavaAttenuationStart)
        light.attenuationEndDistance = CGFloat(GardenApartmentFiller.lavaAttenuationEnd)
        light.attenuationFalloffExponent = 2
        let lightNode = SCNNode()
        lightNode.light = light
        lightNode.position = SCNVector3(0, 0.16, 0)
        lamp.addChildNode(lightNode)
        return lamp
    }

    private func makeCircuit() -> SCNNode {
        let circuit = SCNNode()
        circuit.name = GardenApartmentFiller.circuitName
        for (index, segment) in GardenApartmentFiller.circuitSegments.enumerated() {
            circuit.addChildNode(makeTrace(segment, index: index))
        }
        for index in 0..<GardenApartmentFiller.pulseCount {
            let segment = GardenApartmentFiller.circuitSegments[index % GardenApartmentFiller.circuitSegments.count]
            circuit.addChildNode(makePulse(along: segment, index: index))
        }
        return circuit
    }

    private func makeTrace(_ segment: GardenApartmentFiller.CircuitSegment, index: Int) -> SCNNode {
        let dx = segment.end.x - segment.start.x
        let dz = segment.end.z - segment.start.z
        let length = max(0.01, (dx * dx + dz * dz).squareRoot())
        let box = SCNBox(
            width: CGFloat(length),
            height: 0.004,
            length: CGFloat(GardenApartmentFiller.circuitWidth),
            chamferRadius: 0)
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        let color = segment.violet
            ? NSColor(srgbRed: 0.73, green: 0.40, blue: 1.0, alpha: 0.85)
            : NSColor(srgbRed: 0.00, green: 0.90, blue: 1.0, alpha: 0.85)
        mat.diffuse.contents = color
        mat.emission.contents = color
        box.materials = [mat]
        let node = SCNNode(geometry: box)
        node.position = SCNVector3(
            (segment.start.x + segment.end.x) / 2,
            GardenApartmentFiller.circuitY,
            (segment.start.z + segment.end.z) / 2)
        node.eulerAngles = SCNVector3(0, atan2(dx, dz) - .pi / 2, 0)
        let corner = SCNNode(geometry: SCNSphere(radius: 0.018))
        corner.geometry?.materials = [mat]
        corner.position = SCNVector3(segment.start.x, GardenApartmentFiller.circuitY, segment.start.z)
        let holder = SCNNode()
        holder.name = "circuit_\(index)"
        holder.addChildNode(node)
        holder.addChildNode(corner)
        return holder
    }

    private func makePulse(along segment: GardenApartmentFiller.CircuitSegment, index: Int) -> SCNNode {
        let pulse = SCNNode(geometry: SCNSphere(radius: 0.016))
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = NSColor(srgbRed: 0.85, green: 0.98, blue: 1.0, alpha: 1)
        mat.emission.contents = mat.diffuse.contents
        pulse.geometry?.materials = [mat]
        pulse.position = SCNVector3(segment.start.x, GardenApartmentFiller.circuitY + 0.01, segment.start.z)
        let move = SCNAction.move(
            to: SCNVector3(segment.end.x, GardenApartmentFiller.circuitY + 0.01, segment.end.z),
            duration: 3.2 + Double(index) * 0.18)
        let back = SCNAction.move(
            to: SCNVector3(segment.start.x, GardenApartmentFiller.circuitY + 0.01, segment.start.z),
            duration: 0)
        pulse.runAction(.repeatForever(.sequence([move, back])))
        return pulse
    }
}
