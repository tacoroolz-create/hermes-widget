import AppKit
import SceneKit

/// Butterflies, dragonflies, drifting petals, and two quiet ladybugs.
/// Visible in daylight and Even Light; fades out as dusk fireflies fade in.
final class GardenDayLifeController {
    let root = SCNNode()
    let butterfliesRoot = SCNNode()
    let dragonfliesRoot = SCNNode()
    let breezeRoot = SCNNode()
    let ladybugsRoot = SCNNode()

    init() {
        root.name = GardenDayLife.rootName
        butterfliesRoot.name = GardenDayLife.butterfliesRootName
        dragonfliesRoot.name = GardenDayLife.dragonfliesRootName
        breezeRoot.name = GardenDayLife.breezeRootName
        ladybugsRoot.name = GardenDayLife.ladybugsRootName
        root.opacity = 0
        root.isHidden = true
        root.addChildNode(butterfliesRoot)
        root.addChildNode(dragonfliesRoot)
        root.addChildNode(breezeRoot)
        root.addChildNode(ladybugsRoot)

        for (index, spec) in GardenDayLife.butterflies.enumerated() {
            butterfliesRoot.addChildNode(makeButterfly(index: index, spec: spec))
        }
        for (index, spec) in GardenDayLife.dragonflies.enumerated() {
            dragonfliesRoot.addChildNode(makeDragonfly(index: index, spec: spec))
        }
        for (index, spec) in GardenDayLife.petals.enumerated() {
            breezeRoot.addChildNode(makePetal(index: index, spec: spec))
        }
        for (index, spec) in GardenDayLife.ladybugs.enumerated() {
            ladybugsRoot.addChildNode(makeLadybug(index: index, spec: spec))
        }
    }

    func apply(sample: GardenLighting.Sample, evenLight: Bool, animated: Bool) {
        let opacity = CGFloat(GardenDayLife.opacity(sample: sample, evenLight: evenLight))
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.8 : 0
        root.opacity = opacity
        root.isHidden = opacity <= 0.02
        SCNTransaction.commit()
    }

    private func makeButterfly(index: Int, spec: GardenDayLife.Butterfly) -> SCNNode {
        let node = SCNNode()
        node.name = "butterfly_\(index)"
        node.position = scn(spec.path[0])
        node.castsShadow = false

        let body = SCNCapsule(capRadius: 0.006, height: 0.038)
        body.materials = [matte(NSColor(calibratedWhite: 0.16, alpha: 1))]
        let bodyNode = SCNNode(geometry: body)
        bodyNode.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
        node.addChildNode(bodyNode)

        let color = butterflyColor(spec.tint)
        let left = wingPivot(name: "leftWing", x: -0.004, color: color, mirrored: false)
        let right = wingPivot(name: "rightWing", x: 0.004, color: color, mirrored: true)
        node.addChildNode(left)
        node.addChildNode(right)
        left.runAction(flapAction(duration: spec.flapDuration, sign: 1), forKey: "flap")
        right.runAction(flapAction(duration: spec.flapDuration, sign: -1), forKey: "flap")
        node.runAction(wanderAction(path: spec.path, travel: spec.travel, pause: spec.pause), forKey: "wander")
        return node
    }

    private func makeDragonfly(index: Int, spec: GardenDayLife.Dragonfly) -> SCNNode {
        let node = SCNNode()
        node.name = "dragonfly_\(index)"
        node.position = scn(spec.path[0])
        node.castsShadow = false

        let body = SCNCapsule(capRadius: 0.0045, height: 0.075)
        let bodyMat = SCNMaterial()
        bodyMat.lightingModel = .physicallyBased
        bodyMat.diffuse.contents = NSColor(calibratedRed: 0.18, green: 0.52, blue: 0.58, alpha: 1)
        bodyMat.metalness.contents = 0.35
        bodyMat.roughness.contents = 0.28
        body.materials = [bodyMat]
        let bodyNode = SCNNode(geometry: body)
        bodyNode.eulerAngles = SCNVector3(CGFloat.pi / 2, 0, 0)
        node.addChildNode(bodyNode)

        let wingColor = NSColor(calibratedRed: 0.78, green: 0.90, blue: 0.94, alpha: 0.42)
        for (wingIndex, offset) in [(-0.012, 0.012), (0.012, 0.012), (-0.012, -0.010), (0.012, -0.010)].enumerated() {
            let wing = SCNPlane(width: 0.034, height: 0.010)
            let mat = SCNMaterial()
            mat.lightingModel = .physicallyBased
            mat.diffuse.contents = wingColor
            mat.transparency = 0.55
            mat.isDoubleSided = true
            mat.roughness.contents = 0.22
            mat.metalness.contents = 0.18
            wing.materials = [mat]
            let pivot = SCNNode()
            pivot.name = "dragonWing_\(wingIndex)"
            pivot.position = SCNVector3(offset.0, 0.002, offset.1)
            let wingNode = SCNNode(geometry: wing)
            wingNode.position = SCNVector3(offset.0 < 0 ? -0.016 : 0.016, 0, 0)
            pivot.addChildNode(wingNode)
            node.addChildNode(pivot)
            let sign: CGFloat = offset.0 < 0 ? 1 : -1
            pivot.runAction(flutterAction(sign: sign), forKey: "flutter")
        }

        node.runAction(dragonflyAction(spec), forKey: "dart")
        return node
    }

    private func makePetal(index: Int, spec: GardenDayLife.Petal) -> SCNNode {
        let plane = SCNPlane(width: CGFloat(spec.size), height: CGFloat(spec.size * 0.62))
        let palette = [
            NSColor(calibratedRed: 0.96, green: 0.78, blue: 0.82, alpha: 0.92),
            NSColor(calibratedRed: 0.98, green: 0.94, blue: 0.86, alpha: 0.92),
            NSColor(calibratedWhite: 0.98, alpha: 0.90),
        ]
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = palette[index % palette.count]
        mat.isDoubleSided = true
        mat.roughness.contents = 0.72
        plane.materials = [mat]

        let node = SCNNode(geometry: plane)
        node.name = "petal_\(index)"
        node.position = scn(spec.start)
        node.opacity = 0
        node.castsShadow = false
        node.runAction(petalAction(spec), forKey: "breeze")
        return node
    }

    private func makeLadybug(index: Int, spec: GardenDayLife.Ladybug) -> SCNNode {
        let node = SCNNode()
        node.name = "ladybug_\(index)"
        node.position = scn(spec.position)
        node.castsShadow = false

        let shell = SCNSphere(radius: 0.008)
        let shellMat = SCNMaterial()
        shellMat.lightingModel = .physicallyBased
        shellMat.diffuse.contents = NSColor(calibratedRed: 0.78, green: 0.12, blue: 0.10, alpha: 1)
        shellMat.roughness.contents = 0.22
        shellMat.metalness.contents = 0.08
        shell.materials = [shellMat]
        let shellNode = SCNNode(geometry: shell)
        shellNode.scale = SCNVector3(1.0, 0.62, 1.15)
        node.addChildNode(shellNode)

        let head = SCNSphere(radius: 0.0034)
        head.materials = [matte(NSColor(calibratedWhite: 0.08, alpha: 1))]
        let headNode = SCNNode(geometry: head)
        headNode.position = SCNVector3(0, 0.001, 0.009)
        node.addChildNode(headNode)

        for (dotIndex, offset) in [(-0.003, 0.002), (0.003, 0.002), (-0.0025, -0.002), (0.0025, -0.002)].enumerated() {
            let dot = SCNSphere(radius: 0.0015)
            dot.materials = [matte(NSColor(calibratedWhite: 0.06, alpha: 1))]
            let dotNode = SCNNode(geometry: dot)
            dotNode.name = "ladybugDot_\(dotIndex)"
            dotNode.position = SCNVector3(offset.0, 0.0045, offset.1)
            node.addChildNode(dotNode)
        }

        let crawl = CGFloat(spec.crawl)
        let out = SCNAction.moveBy(x: crawl, y: 0, z: crawl * 0.4, duration: 6.5)
        let back = SCNAction.moveBy(x: -crawl, y: 0, z: -crawl * 0.4, duration: 6.5)
        out.timingMode = .easeInEaseOut
        back.timingMode = .easeInEaseOut
        node.runAction(SCNAction.repeatForever(SCNAction.sequence([
            out, SCNAction.wait(duration: 2.4), back, SCNAction.wait(duration: 3.1),
        ])), forKey: "crawl")
        return node
    }

    private func wingPivot(name: String, x: CGFloat, color: NSColor, mirrored: Bool) -> SCNNode {
        let wing = SCNPlane(width: 0.028, height: 0.018)
        let mat = matte(color)
        mat.isDoubleSided = true
        wing.materials = [mat]
        let wingNode = SCNNode(geometry: wing)
        wingNode.position = SCNVector3(mirrored ? 0.014 : -0.014, 0, 0)
        wingNode.eulerAngles = SCNVector3(-0.35, 0, 0)
        let pivot = SCNNode()
        pivot.name = name
        pivot.position = SCNVector3(x, 0.002, 0)
        pivot.addChildNode(wingNode)
        return pivot
    }

    private func flapAction(duration: Double, sign: CGFloat) -> SCNAction {
        let up = SCNAction.rotateTo(x: 0, y: 0, z: 0.55 * sign, duration: duration, usesShortestUnitArc: true)
        let down = SCNAction.rotateTo(x: 0, y: 0, z: -0.35 * sign, duration: duration, usesShortestUnitArc: true)
        up.timingMode = .easeInEaseOut
        down.timingMode = .easeInEaseOut
        return SCNAction.repeatForever(SCNAction.sequence([up, down]))
    }

    private func flutterAction(sign: CGFloat) -> SCNAction {
        let up = SCNAction.rotateTo(x: 0, y: 0, z: 0.12 * sign, duration: 0.05, usesShortestUnitArc: true)
        let down = SCNAction.rotateTo(x: 0, y: 0, z: -0.12 * sign, duration: 0.05, usesShortestUnitArc: true)
        return SCNAction.repeatForever(SCNAction.sequence([up, down]))
    }

    private func wanderAction(path: [GardenVec3], travel: Double, pause: Double) -> SCNAction {
        var steps: [SCNAction] = []
        for index in path.indices {
            let next = path[(index + 1) % path.count]
            let current = path[index]
            steps.append(faceAction(from: current, to: next, duration: 0.45))
            let move = SCNAction.move(to: scn(next), duration: travel)
            move.timingMode = .easeInEaseOut
            steps.append(move)
            steps.append(SCNAction.wait(duration: pause))
        }
        return SCNAction.repeatForever(SCNAction.sequence(steps))
    }

    private func dragonflyAction(_ spec: GardenDayLife.Dragonfly) -> SCNAction {
        var steps: [SCNAction] = []
        for index in spec.path.indices {
            let bobUp = SCNAction.moveBy(x: 0, y: 0.03, z: 0, duration: spec.hover * 0.5)
            let bobDown = SCNAction.moveBy(x: 0, y: -0.03, z: 0, duration: spec.hover * 0.5)
            bobUp.timingMode = .easeInEaseOut
            bobDown.timingMode = .easeInEaseOut
            steps.append(SCNAction.sequence([bobUp, bobDown]))
            let next = spec.path[(index + 1) % spec.path.count]
            steps.append(faceAction(from: spec.path[index], to: next, duration: 0.28))
            let dart = SCNAction.move(to: scn(next), duration: spec.dart)
            dart.timingMode = .easeInEaseOut
            steps.append(dart)
        }
        return SCNAction.repeatForever(SCNAction.sequence(steps))
    }

    private func petalAction(_ spec: GardenDayLife.Petal) -> SCNAction {
        let appear = SCNAction.fadeOpacity(to: 0.9, duration: 0.6)
        let vanish = SCNAction.fadeOpacity(to: 0.0, duration: 0.7)
        let mid = GardenVec3(
            x: (spec.start.x + spec.end.x) * 0.5,
            y: spec.start.y + spec.bob,
            z: (spec.start.z + spec.end.z) * 0.5)
        let first = SCNAction.move(to: scn(mid), duration: spec.duration * 0.5)
        let second = SCNAction.move(to: scn(spec.end), duration: spec.duration * 0.5)
        first.timingMode = .easeInEaseOut
        second.timingMode = .easeInEaseOut
        let tumble = SCNAction.rotateBy(x: 1.4, y: 0.8, z: 1.1, duration: spec.duration)
        let drift = SCNAction.group([SCNAction.sequence([first, second]), tumble])
        let reset = SCNAction.run { node in
            node.position = SCNVector3(spec.start.x, spec.start.y, spec.start.z)
            node.opacity = 0
        }
        return SCNAction.sequence([
            SCNAction.wait(duration: spec.startDelay),
            SCNAction.repeatForever(SCNAction.sequence([
                appear, drift, vanish, reset, SCNAction.wait(duration: spec.pause),
            ])),
        ])
    }

    private func faceAction(from: GardenVec3, to: GardenVec3, duration: Double) -> SCNAction {
        let yaw = atan2(to.x - from.x, to.z - from.z)
        let turn = SCNAction.rotateTo(x: 0, y: CGFloat(yaw), z: 0, duration: duration, usesShortestUnitArc: true)
        turn.timingMode = .easeInEaseOut
        return turn
    }

    private func butterflyColor(_ tint: GardenDayLife.ButterflyTint) -> NSColor {
        switch tint {
        case .monarch: return NSColor(calibratedRed: 0.90, green: 0.52, blue: 0.18, alpha: 1)
        case .sky: return NSColor(calibratedRed: 0.62, green: 0.78, blue: 0.92, alpha: 1)
        case .cream: return NSColor(calibratedRed: 0.95, green: 0.88, blue: 0.58, alpha: 1)
        case .lavender: return NSColor(calibratedRed: 0.72, green: 0.64, blue: 0.82, alpha: 1)
        }
    }

    private func matte(_ color: NSColor) -> SCNMaterial {
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.diffuse.contents = color
        mat.roughness.contents = 0.62
        mat.metalness.contents = 0.04
        mat.isDoubleSided = true
        return mat
    }

    private func scn(_ v: GardenVec3) -> SCNVector3 {
        SCNVector3(v.x, v.y, v.z)
    }
}
