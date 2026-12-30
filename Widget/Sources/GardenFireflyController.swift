import AppKit
import SceneKit

/// Tiny chartreuse fireflies that drift and blink after dusk.
/// They use constant shading so they glow without lighting the lawn.
final class GardenFireflyController {
    let root = SCNNode()

    init() {
        root.name = "firefliesRoot"
        root.opacity = 0
        root.isHidden = true
        for (index, spec) in GardenFireflies.specs.enumerated() {
            root.addChildNode(makeFirefly(index: index, spec: spec))
        }
    }

    func apply(sample: GardenLighting.Sample, evenLight: Bool, animated: Bool) {
        let opacity = CGFloat(GardenFireflies.opacity(sample: sample, evenLight: evenLight))
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.8 : 0
        root.opacity = opacity
        root.isHidden = opacity <= 0.02
        SCNTransaction.commit()
    }

    private func makeFirefly(index: Int, spec: GardenFireflies.Spec) -> SCNNode {
        let sphere = SCNSphere(radius: CGFloat(GardenFireflies.radius))
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        let glow = NSColor(srgbRed: 0.88, green: 1.0, blue: 0.42, alpha: 1)
        mat.diffuse.contents = glow
        mat.emission.contents = glow
        sphere.materials = [mat]

        let node = SCNNode(geometry: sphere)
        node.name = "firefly_\(index)"
        node.position = SCNVector3(spec.position.x, spec.position.y, spec.position.z)
        node.opacity = 0
        node.castsShadow = false
        node.runAction(driftAction(spec), forKey: "drift")
        node.runAction(blinkAction(spec), forKey: "blink")
        return node
    }

    private func driftAction(_ spec: GardenFireflies.Spec) -> SCNAction {
        let d = CGFloat(spec.drift)
        let t = spec.driftDuration
        let lift = d * 0.18
        let legs = [
            SCNAction.moveBy(x: d, y: lift, z: d * 0.55, duration: t),
            SCNAction.moveBy(x: -d * 0.35, y: -lift * 0.4, z: d * 0.70, duration: t),
            SCNAction.moveBy(x: -d, y: -lift, z: -d * 0.55, duration: t),
            SCNAction.moveBy(x: d * 0.35, y: lift * 0.4, z: -d * 0.70, duration: t),
        ]
        for leg in legs { leg.timingMode = .easeInEaseOut }
        return SCNAction.repeatForever(SCNAction.sequence(legs))
    }

    private func blinkAction(_ spec: GardenFireflies.Spec) -> SCNAction {
        let fadeIn = SCNAction.fadeOpacity(to: 0.95, duration: spec.fadeIn)
        fadeIn.timingMode = .easeInEaseOut
        let fadeOut = SCNAction.fadeOpacity(to: 0.0, duration: spec.fadeOut)
        fadeOut.timingMode = .easeInEaseOut
        let cycle = SCNAction.sequence([
            SCNAction.wait(duration: spec.darkPause),
            fadeIn,
            SCNAction.wait(duration: spec.hold),
            fadeOut,
        ])
        return SCNAction.sequence([
            SCNAction.wait(duration: spec.startDelay),
            SCNAction.repeatForever(cycle),
        ])
    }
}
