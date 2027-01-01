import AppKit
import RealityKit

/// Optional garden cat. Missing USDZ means the node is never added.
@MainActor
final class GardenCatController {
    let root = Entity()
    private(set) var assetPresent = false
    private var visible = GardenCat.defaultVisible
    private var breathTimer: Timer?
    private var started = Date()
    private var petStarted: Date?
    private var heart: Entity?

    init() {
        root.name = GardenCat.nodeName
        if let loaded = loadAsset() {
            assetPresent = true
            root.addChild(loaded)
        }
        root.position = GardenReality.vec(GardenCat.position)
        root.orientation = GardenReality.yaw(GardenCat.facingYaw())
        GardenReality.addCollisionBox(root, size: SIMD3(0.28, 0.22, 0.36))
        applyVisibility()
        startBreathing()
    }

    func setVisible(_ on: Bool) {
        visible = on
        applyVisibility()
    }

    func contains(_ entity: Entity) -> Bool {
        var current: Entity? = entity
        while let item = current {
            if item === root || item.name == GardenCat.nodeName { return true }
            current = item.parent
        }
        return false
    }

    func pet() {
        guard assetPresent, visible else { return }
        petStarted = Date()
        showHeart()
    }

    private func applyVisibility() {
        let show = GardenCat.shouldRender(assetPresent: assetPresent, visible: visible)
        root.isEnabled = show
        GardenReality.setOpacity(root, show ? 1 : 0)
    }

    private func startBreathing() {
        breathTimer?.invalidate()
        started = Date()
        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            GardenActor.onMain {
                guard let self, self.root.isEnabled else { return }
                self.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        breathTimer = timer
    }

    private func tick() {
        var scale = Float(GardenCat.breathScale(at: Date().timeIntervalSince(started)))
        var yaw = GardenCat.facingYaw()
        var roll: Float = 0
        if let petStarted {
            let t = Date().timeIntervalSince(petStarted)
            if t < GardenCat.petDuration {
                if t < 0.28 {
                    scale *= Float(1 + 0.08 * (t / 0.28))
                } else if t < 0.50 {
                    scale *= 1.08
                    yaw += 0.18
                    roll = 0.08
                } else if t < 0.72 {
                    scale *= 1.08
                    yaw -= 0.18
                    roll = -0.08
                } else {
                    scale *= Float(1.08 - 0.08 * ((t - 0.72) / 0.32))
                }
            } else {
                self.petStarted = nil
            }
        }
        root.scale = SIMD3(repeating: scale)
        root.orientation = GardenReality.euler(x: 0, y: Float(yaw), z: roll)
        if let heart {
            let age = Date().timeIntervalSince(heartBorn)
            heart.position = SIMD3(0, 0.28 + Float(age / 0.9) * 0.35, 0)
            GardenReality.setOpacity(heart, Float(max(0, 1 - age / 0.9)))
            if age >= 0.9 {
                heart.removeFromParent()
                self.heart = nil
            }
        }
    }

    private var heartBorn = Date()

    private func showHeart() {
        heart?.removeFromParent()
        let glow = GardenReality.sphere(
            radius: 0.045,
            material: GardenReality.unlit(GardenReality.color(0.86, 0.42, 0.48), opacity: 0.9))
        glow.position = SIMD3(0, 0.28, 0)
        root.addChild(glow)
        heart = glow
        heartBorn = Date()
    }

    private func loadAsset() -> Entity? {
        guard let rootURL = GardenAssetLoader.resourceRoot(),
              GardenAssetPaths.resolveUSDZ(GardenCat.assetFile, root: rootURL) != nil
        else { return nil }
        return GardenAssetLoader.loadEntity(asset: GardenCat.assetFile) { Entity() }
    }
}
