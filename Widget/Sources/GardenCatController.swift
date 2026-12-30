import AppKit
import SceneKit

/// Optional garden cat. Missing USDZ means the node is never added.
final class GardenCatController {
    let root = SCNNode()
    private(set) var assetPresent = false
    private var visible = GardenCat.defaultVisible
    private var breathTimer: Timer?
    private var started = Date()

    init() {
        root.name = GardenCat.nodeName
        if let loaded = loadAsset() {
            assetPresent = true
            root.addChildNode(loaded)
        }
        root.position = SCNVector3(GardenCat.position.x, GardenCat.position.y, GardenCat.position.z)
        root.eulerAngles = SCNVector3(0, GardenCat.facingYaw(), 0)
        applyVisibility()
        startBreathing()
    }

    func setVisible(_ on: Bool) {
        visible = on
        applyVisibility()
    }

    func contains(_ node: SCNNode) -> Bool {
        var current: SCNNode? = node
        while let item = current {
            if item === root || item.name == GardenCat.nodeName { return true }
            current = item.parent
        }
        return false
    }

    func pet() {
        guard assetPresent, visible else { return }
        let stretch = SCNAction.sequence([
            SCNAction.scale(to: 1.08, duration: 0.28),
            SCNAction.rotateBy(x: 0, y: 0.18, z: 0.08, duration: 0.22),
            SCNAction.rotateBy(x: 0, y: -0.18, z: -0.08, duration: 0.22),
            SCNAction.scale(to: 1.0, duration: 0.32),
        ])
        stretch.timingMode = .easeInEaseOut
        root.runAction(stretch, forKey: "catPet")
        showHeart()
    }

    private func applyVisibility() {
        let show = GardenCat.shouldRender(assetPresent: assetPresent, visible: visible)
        root.isHidden = !show
        root.opacity = show ? 1 : 0
    }

    private func startBreathing() {
        breathTimer?.invalidate()
        started = Date()
        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            guard let self, !self.root.isHidden else { return }
            let scale = GardenCat.breathScale(at: Date().timeIntervalSince(self.started))
            self.root.scale = SCNVector3(scale, scale, scale)
        }
        RunLoop.main.add(timer, forMode: .common)
        breathTimer = timer
    }

    private func showHeart() {
        let heart = SCNNode(geometry: SCNSphere(radius: 0.045))
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = NSColor(srgbRed: 0.86, green: 0.42, blue: 0.48, alpha: 0.9)
        heart.geometry?.materials = [mat]
        heart.position = SCNVector3(0, 0.28, 0)
        root.addChildNode(heart)
        heart.runAction(.sequence([
            .group([
                .moveBy(x: 0, y: 0.35, z: 0, duration: 0.9),
                .fadeOut(duration: 0.9),
            ]),
            .removeFromParentNode(),
        ]))
    }

    private func loadAsset() -> SCNNode? {
        guard let rootURL = GardenAssetLoader.resourceRoot(),
              GardenAssetPaths.resolveUSDZ(GardenCat.assetFile, root: rootURL) != nil
        else { return nil }
        return GardenAssetLoader.loadNode(asset: GardenCat.assetFile) { SCNNode() }
    }
}
