import AppKit
import RealityKit

/// Loads Vera City USDZ files from the app bundle, then from a checkout.
/// Missing meshes become simple placeholder geometry so a Mac without the
/// 105 MB asset drop still opens the garden. Runtime loading uses
/// `Entity.load(contentsOf:)` — no `.rkassets`, Reality Composer Pro, or
/// `realitytool`.
@MainActor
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

    static func loadEntity(asset: String, placeholder: () -> Entity) -> Entity {
        guard let root = resourceRoot(),
              let url = GardenAssetPaths.resolveUSDZ(asset, root: root),
              let loaded = try? Entity.load(contentsOf: url)
        else {
            let entity = placeholder()
            softenGardenMaterials(entity)
            return entity
        }
        let container = Entity()
        let children = Array(loaded.children)
        if children.isEmpty {
            container.addChild(loaded)
        } else {
            for child in children {
                container.addChild(child)
            }
        }
        stripEmbeddedLights(container)
        softenGardenMaterials(container)
        return container
    }

    static func loadAnimation(asset: String) -> (entity: Entity, animation: AnimationResource)? {
        guard let root = resourceRoot(),
              let url = GardenAssetPaths.resolveUSDZ(asset, root: root),
              let loaded = try? Entity.load(contentsOf: url)
        else { return nil }
        if let animation = firstAnimation(in: loaded) {
            return (loaded, animation)
        }
        return nil
    }

    static func firstAnimation(in entity: Entity) -> AnimationResource? {
        if let animation = entity.availableAnimations.first { return animation }
        for child in entity.children {
            if let animation = firstAnimation(in: child) { return animation }
        }
        return nil
    }

    static func animatedRoot(in entity: Entity) -> Entity {
        if !entity.availableAnimations.isEmpty { return entity }
        for child in entity.children {
            let found = animatedRoot(in: child)
            if !found.availableAnimations.isEmpty || found !== child || child.availableAnimations.isEmpty == false {
                if firstAnimation(in: child) != nil { return found }
            }
        }
        return entity
    }

    /// Character USDZ files can carry faceted specular and decimated normal
    /// maps. Flatten those so garden and apartment lights do not fracture her.
    static func sanitizeCharacterMaterials(_ root: Entity) {
        walk(root) { entity in
            guard var model = entity.components[ModelComponent.self] else { return }
            let lower = entity.name.lowercased()
            let isPipEntity = lower == "pip" || lower.contains("pip_")
            model.materials = model.materials.map { material in
                var pbr = asPBR(material)
                let mName = (material.name ?? "").lowercased()
                if isPipEntity || mName.contains("pip_") || mName.contains("eyecore") {
                    // Keep Pip's robot metallic sheen and emissive eye core intact.
                    pbr.faceCulling = .none
                    return pbr
                }
                if mName.contains("cyber") || mName.contains("saiyan") {
                    pbr.roughness = .init(floatLiteral: max(0.35, pbr.roughness.scale))
                    pbr.faceCulling = .none
                    return pbr
                }
                pbr.roughness = .init(floatLiteral: 1.0)
                pbr.metallic = .init(floatLiteral: 0.0)
                pbr.normal = .init(texture: nil)
                pbr.faceCulling = .none
                return pbr
            }
            entity.components.set(model)
        }
    }

    /// Garden USDZ materials can be too glossy. Raise roughness so night
    /// lanterns read as a warm glow, not wet plastic.
    static func softenGardenMaterials(_ root: Entity) {
        rewriteMaterials(root) { material in
            var pbr = asPBR(material)
            let current = pbr.roughness.scale
            if current < 0.85 {
                pbr.roughness = .init(floatLiteral: 0.88)
            }
            pbr.metallic = .init(floatLiteral: min(pbr.metallic.scale, 0.08))
            return pbr
        }
    }

    /// USDZ exports sometimes carry their own lights. Those become stray
    /// hotspots, so the garden lighting controller owns every RealityKit light.
    static func stripEmbeddedLights(_ root: Entity) {
        var lights: [Entity] = []
        walk(root) { entity in
            if entity.components[PointLightComponent.self] != nil
                || entity.components[DirectionalLightComponent.self] != nil
                || entity.components[SpotLightComponent.self] != nil {
                lights.append(entity)
            }
        }
        for light in lights {
            if light === root {
                light.components.remove(PointLightComponent.self)
                light.components.remove(DirectionalLightComponent.self)
                light.components.remove(SpotLightComponent.self)
            } else {
                light.removeFromParent()
            }
        }
    }

    static func walk(_ entity: Entity, _ body: (Entity) -> Void) {
        GardenReality.walk(entity, body)
    }

    static func findRightHand(_ root: Entity) -> Entity? {
        findJoint(root, vroid: ["J_Bip_R_Hand"], meshy: ["RightHand", "rightHand", "Hand_R"])
            ?? fuzzyJoint(root, tokens: ["righthand", "handr", "rwrist"], reject: ["end"])
    }

    static func findLeftHand(_ root: Entity) -> Entity? {
        findJoint(root, vroid: ["J_Bip_L_Hand"], meshy: ["LeftHand", "leftHand", "Hand_L"])
            ?? fuzzyJoint(root, tokens: ["lefthand", "handl", "lwrist"], reject: ["end"])
    }

    static func findHead(_ root: Entity) -> Entity? {
        findJoint(root, vroid: ["J_Bip_C_Head"], meshy: ["Head", "head"])
            ?? fuzzyJoint(root, tokens: ["head"], reject: ["end", "top"])
    }

    static func findNeck(_ root: Entity) -> Entity? {
        findJoint(root, vroid: ["J_Bip_C_Neck"], meshy: ["Neck", "neck"])
            ?? fuzzyJoint(root, tokens: ["neck"], reject: ["end"])
    }

    static func findHips(_ root: Entity) -> Entity? {
        findJoint(root, vroid: ["J_Bip_C_Hips"], meshy: ["Hips", "hips", "Pelvis"])
            ?? fuzzyJoint(root, tokens: ["hips", "pelvis"], reject: ["end"])
    }

    static func findJoint(_ root: Entity, vroid: [String], meshy: [String]) -> Entity? {
        for name in vroid + meshy {
            if let match = findNamed(root, name) { return match }
        }
        var named: [Entity] = []
        walk(root) { named.append($0) }
        let wanted = Set((vroid + meshy).map { normalizeJoint($0) })
        return named.first { wanted.contains(normalizeJoint($0.name)) }
    }

    static func ancestryLabel(_ entity: Entity) -> String {
        var names = [entity.name]
        var parent = entity.parent
        while let current = parent {
            names.append(current.name)
            parent = current.parent
        }
        return names.joined(separator: "/")
    }

    static func isProtectedBodyPart(_ label: String) -> Bool {
        let text = label.lowercased()
        return text.contains("skin") || text.contains("face") || text.contains("hair")
            || text.contains("boot") || text.contains("eye") || text.contains("brow")
            || text.contains("lash")
    }

    static func hasVRoidDress(_ root: Entity) -> Bool {
        var found = false
        walk(root) { entity in
            if isVRoidDressEntity(entity) { found = true }
        }
        return found
    }

    static func isVRoidDressEntity(_ entity: Entity) -> Bool {
        let label = ancestryLabel(entity)
        if isProtectedBodyPart(label) { return false }
        return label.contains("VeraDress_BodiceSleeves")
            || label.contains("Dress_SkirtCloth")
            || label.contains("SkirtCloth")
            || label.contains("Mat_VeraDress_Cotton")
            || label.contains("VeraDress")
            || (label.contains("Bodice") && label.contains("Dress"))
    }

    static func skirtClothEntities(in root: Entity) -> [Entity] {
        var found: [Entity] = []
        walk(root) { entity in
            let label = ancestryLabel(entity)
            guard entity.components[ModelComponent.self] != nil else { return }
            guard label.contains("SkirtCloth") else { return }
            guard !label.contains("Bodice") else { return }
            found.append(entity)
        }
        return found
    }

    /// RealityKit keeps USDZ joints on the skeleton, not as child entities.
    static func skeletalEntity(in root: Entity) -> Entity? {
        var found: Entity?
        walk(root) { entity in
            guard found == nil else { return }
            if let model = entity as? ModelEntity, !model.jointNames.isEmpty {
                found = model
            } else if #available(macOS 15.0, *),
                      entity.components[SkeletalPosesComponent.self] != nil {
                found = entity
            }
        }
        return found
    }

    static func jointNames(of entity: Entity) -> [String] {
        if let model = entity as? ModelEntity, !model.jointNames.isEmpty {
            return model.jointNames
        }
        if #available(macOS 15.0, *),
           let poses = entity.components[SkeletalPosesComponent.self],
           let pose = poses.poses.default {
            return pose.jointNames.map { String(describing: $0) }
        }
        return []
    }

    static func jointTransform(of entity: Entity, index: Int) -> Transform? {
        if let model = entity as? ModelEntity,
           index >= 0, index < model.jointTransforms.count {
            return model.jointTransforms[index]
        }
        if #available(macOS 15.0, *),
           let poses = entity.components[SkeletalPosesComponent.self],
           let pose = poses.poses.default,
           index >= 0, index < pose.jointTransforms.count {
            return pose.jointTransforms[index]
        }
        return nil
    }

    static func jointIndex(in entity: Entity, matching names: [String]) -> Int? {
        let joints = jointNames(of: entity)
        let wanted = names.map { normalizeJoint($0) }
        if let exact = joints.firstIndex(where: { wanted.contains(normalizeJoint($0)) }) {
            return exact
        }
        return joints.firstIndex { joint in
            let normalized = normalizeJoint(joint)
            return wanted.contains { normalized.contains($0) || $0.contains(normalized) }
        }
    }

    static func rightHandJointIndex(in entity: Entity) -> Int? {
        jointIndex(in: entity, matching: [
            "J_Bip_R_Hand", "RightHand", "rightHand", "Hand_R", "R_Hand",
        ])
    }

    static func skeletalHand(in root: Entity) -> (Entity, Int)? {
        var match: (Entity, Int)?
        walk(root) { entity in
            guard match == nil else { return }
            if let index = rightHandJointIndex(in: entity) {
                match = (entity, index)
            }
        }
        return match
    }

    static func worldJointTransform(model: Entity, index: Int) -> Transform? {
        guard let local = jointTransform(of: model, index: index) else { return nil }
        let world = model.transformMatrix(relativeTo: nil) * local.matrix
        return Transform(matrix: world)
    }

    private static func fuzzyJoint(_ root: Entity, tokens: [String], reject: [String]) -> Entity? {
        var named: [Entity] = []
        walk(root) { named.append($0) }
        return named.first { entity in
            let joint = normalizeJoint(entity.name)
            guard tokens.contains(where: { joint.contains($0) }) else { return false }
            return !reject.contains(where: { joint.contains($0) })
        }
    }

    private static func normalizeJoint(_ name: String?) -> String {
        (name ?? "").lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: ".", with: "")
    }

    static func findNamed(_ root: Entity, _ name: String) -> Entity? {
        if root.name == name { return root }
        return root.findEntity(named: name)
    }

    static func placeholderProp(id: String) -> Entity {
        let node = Entity()
        node.name = id
        switch id {
        case "garden_stage":
            let box = GardenReality.box(
                width: 10, height: 0.2, depth: 9.8,
                color: GardenReality.color(0.42, 0.62, 0.34))
            box.position = SIMD3(0, -0.1, 0)
            node.addChild(box)
        case "prop_tea_table":
            let cyl = GardenReality.cylinder(
                radius: 0.38, height: 0.72,
                material: GardenReality.pbr(GardenReality.color(0.92, 0.92, 0.92)))
            cyl.position = SIMD3(0, 0.36, 0)
            node.addChild(cyl)
        case "chair_vera", "chair_guest":
            let box = GardenReality.box(
                width: 0.42, height: 0.46, depth: 0.42,
                color: GardenReality.color(0.9, 0.9, 0.9), chamfer: 0.04)
            box.position = SIMD3(0, 0.23, 0)
            node.addChild(box)
        case "prop_chaise_lounge":
            let box = GardenReality.box(
                width: 0.7, height: 0.28, depth: 1.7,
                color: GardenReality.color(0.85, 0.86, 0.82), chamfer: 0.04)
            box.position = SIMD3(0, 0.2, 0)
            node.addChild(box)
        case "prop_vintage_radio":
            node.addChild(GardenReality.box(
                width: 0.28, height: 0.16, depth: 0.12,
                color: GardenReality.color(0.45, 0.28, 0.16), chamfer: 0.02))
        case "prop_teacup":
            let cup = GardenReality.cylinder(
                radius: 0.03, height: 0.05,
                material: GardenReality.pbr(GardenReality.color(0.96, 0.93, 0.84)))
            node.addChild(cup)
            let tea = GardenReality.cylinder(
                radius: 0.026, height: 0.004,
                material: GardenReality.pbr(GardenReality.color(0.55, 0.32, 0.15)),
                name: "TeaLiquid")
            tea.position = SIMD3(0, 0.02, 0)
            node.addChild(tea)
        case "prop_tablet":
            var mat = GardenReality.pbr(GardenReality.color(0.18, 0.22, 0.28))
            mat.emissiveColor = .init(color: GardenReality.color(0.35, 0.72, 0.88))
            mat.emissiveIntensity = 0.55
            node.addChild(GardenReality.model(
                .generateBox(width: 0.16, height: 0.008, depth: 0.11, cornerRadius: 0.004),
                mat))
        case "prop_hinged_book":
            let root = Entity()
            root.name = "BookRoot"
            let cover = GardenReality.pbr(GardenReality.color(0.35, 0.22, 0.18))
            let left = GardenReality.model(
                .generateBox(width: 0.1, height: 0.01, depth: 0.16), cover, name: "BookHalf_Left")
            let right = GardenReality.model(
                .generateBox(width: 0.1, height: 0.01, depth: 0.16), cover, name: "BookHalf_Right")
            let spine = GardenReality.model(
                .generateBox(width: 0.02, height: 0.012, depth: 0.16), cover, name: "BookSpine")
            left.position = SIMD3(-0.05, 0, 0)
            right.position = SIMD3(0.05, 0, 0)
            root.addChild(left)
            root.addChild(right)
            root.addChild(spine)
            node.addChild(root)
        default:
            if id.hasPrefix("lamp_") {
                let post = GardenReality.cylinder(
                    radius: 0.04, height: 1.7,
                    material: GardenReality.pbr(GardenReality.color(0.28, 0.22, 0.18)))
                post.position = SIMD3(0, 0.85, 0)
                node.addChild(post)
                var glassMat = GardenReality.pbr(
                    GardenReality.color(0.95, 0.78, 0.48, 0.55),
                    roughness: 0.88,
                    emission: GardenReality.color(0.95, 0.62, 0.25),
                    emissionIntensity: 0.45,
                    opacity: 0.55)
                glassMat.blending = .transparent(opacity: .init(floatLiteral: 0.55))
                let glass = GardenReality.sphere(radius: 0.09, material: glassMat, name: "LanternGlass")
                glass.position = SIMD3(0, 1.85, 0)
                node.addChild(glass)
            } else {
                node.addChild(GardenReality.box(
                    width: 0.12, height: 0.12, depth: 0.12,
                    color: GardenReality.color(0.8, 0.8, 0.8), chamfer: 0.02))
            }
        }
        return node
    }

    static func placeholderVera() -> Entity {
        let root = Entity()
        root.name = "Vera"
        let mat = GardenReality.pbr(GardenReality.color(0.93, 0.86, 0.78), roughness: 1.0)
        let body = GardenReality.cylinder(radius: 0.16, height: 1.15, material: mat)
        body.position = SIMD3(0, 0.85, 0)
        root.addChild(body)
        let head = GardenReality.sphere(radius: 0.16, material: mat, name: "Head")
        head.position = SIMD3(0, 1.52, 0)
        root.addChild(head)
        let hand = Entity()
        hand.name = "RightHand"
        hand.position = SIMD3(0.22, 0.95, 0.08)
        root.addChild(hand)
        let skeleton = Entity()
        skeleton.name = "Skeleton"
        root.addChild(skeleton)
        return root
    }

    /// Last-resort layout if the JSON is missing from both the bundle and the checkout.
    static func fallbackLayout() -> GardenLayout? {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("assets/vera-city/garden_layout.json")
        return try? GardenLayout.load(from: url)
    }

    static func rewriteMaterials(_ root: Entity, _ transform: (any Material) -> any Material) {
        walk(root) { entity in
            guard var model = entity.components[ModelComponent.self] else { return }
            model.materials = model.materials.map(transform)
            entity.components.set(model)
        }
    }

    static func asPBR(_ material: any Material) -> PhysicallyBasedMaterial {
        if let pbr = material as? PhysicallyBasedMaterial { return pbr }
        var converted = PhysicallyBasedMaterial()
        if let simple = material as? SimpleMaterial {
            if let tex = simple.color.texture {
                converted.baseColor = .init(tint: simple.color.tint, texture: tex)
            } else {
                converted.baseColor = .init(tint: simple.color.tint)
            }
            converted.roughness = .init(floatLiteral: scalar(simple.roughness))
            converted.metallic = .init(floatLiteral: scalar(simple.metallic))
        } else if material is UnlitMaterial {
            converted.roughness = .init(floatLiteral: 1)
            converted.metallic = .init(floatLiteral: 0)
        }
        return converted
    }

    static func scalar(_ value: MaterialScalarParameter) -> Float {
        if case .float(let number) = value { return number }
        return 0
    }
}
