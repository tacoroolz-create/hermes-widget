import AppKit
import SceneKit

/// Loads Vera City USDZ files from the app bundle, then from a checkout.
/// Missing meshes become simple placeholder geometry so unit tests and a
/// Mac without the 105 MB asset drop still open the garden.
enum GardenAssetLoader {
    static func resourceRoot() -> URL? {
        GardenAssetPaths.firstExistingRoot(bundleResource: Bundle.main.resourceURL)
    }

    static func loadLayout() -> GardenLayout? {
        loadLayout(stage: .teaGarden)
    }

    static func loadLayout(stage: GardenRoster.Stage) -> GardenLayout? {
        guard let url = GardenAssetPaths.layoutURL(
            stage: stage, bundleResource: Bundle.main.resourceURL) else {
            return fallbackLayout()
        }
        return (try? GardenLayout.load(from: url)) ?? fallbackLayout()
    }

    static func loadNode(asset: String, placeholder: () -> SCNNode) -> SCNNode {
        guard let root = resourceRoot(),
              let url = GardenAssetPaths.resolveUSDZ(asset, root: root),
              let scene = try? SCNScene(url: url, options: [.checkConsistency: false])
        else {
            let node = placeholder()
            softenGardenMaterials(node)
            return node
        }
        let container = SCNNode()
        for child in scene.rootNode.childNodes {
            container.addChildNode(child)
        }
        if container.childNodes.isEmpty {
            container.addChildNode(scene.rootNode.clone())
        }
        stripEmbeddedLights(container)
        softenGardenMaterials(container)
        return container
    }

    /// Character USDZ files can carry faceted specular and decimated normal
    /// maps. Flatten those so garden and apartment lights do not fracture her.
    static func sanitizeCharacterMaterials(_ root: SCNNode) {
        walk(root) { node in
            guard let materials = node.geometry?.materials else { return }
            for material in materials {
                material.isDoubleSided = true
                material.roughness.contents = 1.0
                material.metalness.contents = 0.0
                material.normal.contents = nil
                material.specular.contents = NSColor.black
            }
        }
    }

    /// Garden USDZ materials can be too glossy. Raise roughness and keep
    /// specular dark so night lanterns read as a warm glow, not wet plastic.
    static func softenGardenMaterials(_ root: SCNNode) {
        walk(root) { node in
            guard let materials = node.geometry?.materials else { return }
            for material in materials {
                if let roughness = material.roughness.contents as? NSNumber,
                   roughness.doubleValue < 0.85 {
                    material.roughness.contents = 0.88
                } else if material.roughness.contents == nil {
                    material.roughness.contents = 0.88
                }
                material.specular.contents = NSColor(srgbRed: 0.18, green: 0.16, blue: 0.14, alpha: 1)
            }
        }
    }

    /// USDZ exports sometimes carry their own lights. Those become stray
    /// hotspots, so the garden lighting controller owns every SCNLight.
    static func stripEmbeddedLights(_ root: SCNNode) {
        walk(root) { node in
            if node.light != nil { node.light = nil }
        }
    }

    static func walk(_ node: SCNNode, _ body: (SCNNode) -> Void) {
        body(node)
        for child in node.childNodes { walk(child, body) }
    }

    static func findRightHand(_ root: SCNNode) -> SCNNode? {
        var bones: [SCNNode] = []
        walk(root) { n in if let sk = n.skinner { bones.append(contentsOf: sk.bones) } }
        let candidates: [SCNNode]
        if bones.isEmpty {
            var all: [SCNNode] = []
            walk(root) { all.append($0) }
            candidates = all
        } else {
            candidates = bones
        }
        let norm: (String?) -> String = {
            ($0 ?? "").lowercased()
                .replacingOccurrences(of: "_", with: "")
                .replacingOccurrences(of: ":", with: "")
                .replacingOccurrences(of: ".", with: "")
        }
        if let exact = candidates.first(where: { norm($0.name) == "righthand" }) { return exact }
        if let loose = candidates.first(where: {
            let s = norm($0.name)
            return s.contains("righthand") && !s.contains("end")
        }) { return loose }
        return candidates.first(where: {
            let s = norm($0.name)
            return (s.contains("hand") && s.contains("right")) || s == "handr" || s == "rwrist"
        })
    }

    static func placeholderProp(id: String) -> SCNNode {
        let node = SCNNode()
        node.name = id
        let mat = SCNMaterial()
        mat.lightingModel = .physicallyBased
        mat.roughness.contents = 0.88
        mat.specular.contents = NSColor(srgbRed: 0.18, green: 0.16, blue: 0.14, alpha: 1)
        switch id {
        case "garden_stage":
            let box = SCNBox(width: 10, height: 0.2, length: 9.8, chamferRadius: 0)
            mat.diffuse.contents = NSColor(calibratedRed: 0.42, green: 0.62, blue: 0.34, alpha: 1)
            box.materials = [mat]
            node.geometry = box
            node.position = SCNVector3(0, -0.1, 0)
        case "prop_tea_table":
            let cyl = SCNCylinder(radius: 0.38, height: 0.72)
            mat.diffuse.contents = NSColor(calibratedWhite: 0.92, alpha: 1)
            cyl.materials = [mat]
            node.geometry = cyl
            node.position = SCNVector3(0, 0.36, 0)
        case "chair_vera", "chair_guest":
            let box = SCNBox(width: 0.42, height: 0.46, length: 0.42, chamferRadius: 0.04)
            mat.diffuse.contents = NSColor(calibratedWhite: 0.9, alpha: 1)
            box.materials = [mat]
            node.geometry = box
            node.position = SCNVector3(0, 0.23, 0)
        case "prop_chaise_lounge":
            let box = SCNBox(width: 0.7, height: 0.28, length: 1.7, chamferRadius: 0.04)
            mat.diffuse.contents = NSColor(calibratedRed: 0.85, green: 0.86, blue: 0.82, alpha: 1)
            box.materials = [mat]
            node.geometry = box
            node.position = SCNVector3(0, 0.2, 0)
        case "prop_vintage_radio":
            let box = SCNBox(width: 0.28, height: 0.16, length: 0.12, chamferRadius: 0.02)
            mat.diffuse.contents = NSColor(calibratedRed: 0.45, green: 0.28, blue: 0.16, alpha: 1)
            box.materials = [mat]
            node.geometry = box
        case "prop_teacup":
            let cup = SCNCylinder(radius: 0.03, height: 0.05)
            mat.diffuse.contents = NSColor(calibratedRed: 0.96, green: 0.93, blue: 0.84, alpha: 1)
            cup.materials = [mat]
            node.geometry = cup
            let tea = SCNNode(geometry: SCNCylinder(radius: 0.026, height: 0.004))
            tea.name = "TeaLiquid"
            let teaMat = SCNMaterial()
            teaMat.diffuse.contents = NSColor(calibratedRed: 0.55, green: 0.32, blue: 0.15, alpha: 1)
            tea.geometry?.materials = [teaMat]
            tea.position = SCNVector3(0, 0.02, 0)
            node.addChildNode(tea)
        case "prop_tablet":
            let tablet = SCNBox(width: 0.16, height: 0.008, length: 0.11, chamferRadius: 0.004)
            mat.diffuse.contents = NSColor(calibratedRed: 0.18, green: 0.22, blue: 0.28, alpha: 1)
            mat.emission.contents = NSColor(calibratedRed: 0.35, green: 0.72, blue: 0.88, alpha: 0.55)
            tablet.materials = [mat]
            node.geometry = tablet
        case "prop_hinged_book":
            let root = SCNNode()
            root.name = "BookRoot"
            let left = SCNNode(geometry: SCNBox(width: 0.1, height: 0.01, length: 0.16, chamferRadius: 0))
            left.name = "BookHalf_Left"
            let right = SCNNode(geometry: SCNBox(width: 0.1, height: 0.01, length: 0.16, chamferRadius: 0))
            right.name = "BookHalf_Right"
            let spine = SCNNode(geometry: SCNBox(width: 0.02, height: 0.012, length: 0.16, chamferRadius: 0))
            spine.name = "BookSpine"
            mat.diffuse.contents = NSColor(calibratedRed: 0.35, green: 0.22, blue: 0.18, alpha: 1)
            left.geometry?.materials = [mat]
            right.geometry?.materials = [mat]
            spine.geometry?.materials = [mat]
            left.position = SCNVector3(-0.05, 0, 0)
            right.position = SCNVector3(0.05, 0, 0)
            root.addChildNode(left)
            root.addChildNode(right)
            root.addChildNode(spine)
            node.addChildNode(root)
        default:
            if id.hasPrefix("lamp_") {
                let post = SCNCylinder(radius: 0.04, height: 1.7)
                mat.diffuse.contents = NSColor(calibratedRed: 0.28, green: 0.22, blue: 0.18, alpha: 1)
                post.materials = [mat]
                let postNode = SCNNode(geometry: post)
                postNode.position = SCNVector3(0, 0.85, 0)
                node.addChildNode(postNode)
                let glass = SCNSphere(radius: 0.09)
                let glassMat = SCNMaterial()
                glassMat.lightingModel = .physicallyBased
                glassMat.diffuse.contents = NSColor(calibratedRed: 0.95, green: 0.78, blue: 0.48, alpha: 0.55)
                glassMat.roughness.contents = 0.88
                glassMat.emission.contents = NSColor(srgbRed: 0.95, green: 0.62, blue: 0.25, alpha: 0.45)
                glass.materials = [glassMat]
                let glassNode = SCNNode(geometry: glass)
                glassNode.name = "LanternGlass"
                glassNode.position = SCNVector3(0, 1.85, 0)
                node.addChildNode(glassNode)
            } else {
                let box = SCNBox(width: 0.12, height: 0.12, length: 0.12, chamferRadius: 0.02)
                mat.diffuse.contents = NSColor(calibratedWhite: 0.8, alpha: 1)
                box.materials = [mat]
                node.geometry = box
            }
        }
        return node
    }

    static func placeholderVera() -> SCNNode {
        let root = SCNNode()
        root.name = "Vera"
        let body = SCNCapsule(capRadius: 0.16, height: 1.15)
        let mat = SCNMaterial()
        mat.diffuse.contents = NSColor(calibratedRed: 0.93, green: 0.86, blue: 0.78, alpha: 1)
        mat.lightingModel = .physicallyBased
        body.materials = [mat]
        let bodyNode = SCNNode(geometry: body)
        bodyNode.position = SCNVector3(0, 0.85, 0)
        root.addChildNode(bodyNode)
        let head = SCNNode(geometry: SCNSphere(radius: 0.16))
        head.geometry?.materials = [mat]
        head.position = SCNVector3(0, 1.52, 0)
        head.name = "Head"
        root.addChildNode(head)
        let hand = SCNNode()
        hand.name = "RightHand"
        hand.position = SCNVector3(0.22, 0.95, 0.08)
        root.addChildNode(hand)
        let skeleton = SCNNode()
        skeleton.name = "Skeleton"
        root.addChildNode(skeleton)
        return root
    }

    /// Last-resort layout if the JSON is missing from both the bundle and the checkout.
    static func fallbackLayout() -> GardenLayout? {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("assets/vera-city/garden_layout.json")
        return try? GardenLayout.load(from: url)
    }
}
