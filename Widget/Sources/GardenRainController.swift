import AppKit
import SceneKit

/// Soft translucent rain streaks. Hidden until the rain slider leaves zero.
final class GardenRainController {
    let root = SCNNode()
    private var streaks: [SCNNode] = []

    init() {
        root.name = "gardenRainRoot"
        root.opacity = 0
        root.isHidden = true
        for index in 0..<42 {
            let streak = makeStreak(index: index)
            streaks.append(streak)
            root.addChildNode(streak)
        }
    }

    func apply(rain: Double, animated: Bool) {
        let opacity = CGFloat(GardenAmbience.rainVisualOpacity(rain))
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.45 : 0
        root.opacity = opacity
        root.isHidden = opacity <= 0.01
        SCNTransaction.commit()
    }

    private func makeStreak(index: Int) -> SCNNode {
        let height = CGFloat(0.28 + Double(index % 5) * 0.04)
        let plane = SCNBox(width: 0.008, height: height, length: 0.008, chamferRadius: 0)
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = NSColor(srgbRed: 0.78, green: 0.86, blue: 0.92, alpha: 0.55)
        mat.transparency = 0.55
        plane.materials = [mat]
        let node = SCNNode(geometry: plane)
        let x = Float(-3.8 + Double(index % 11) * 0.74)
        let z = Float(-3.4 + Double((index * 3) % 10) * 0.72)
        node.position = SCNVector3(x, 2.4, z)
        node.castsShadow = false
        let fall = SCNAction.moveBy(x: 0, y: -3.1, z: 0, duration: 0.85 + Double(index % 4) * 0.08)
        let reset = SCNAction.run { n in
            n.position.y = 2.6
        }
        node.runAction(.repeatForever(.sequence([fall, reset])))
        return node
    }
}
