import AppKit
import RealityKit
import simd

/// Shared RealityKit helpers for the Vera City garden. AppKit `NSColor` is the
/// macOS RealityKit color type (`SimpleMaterial.Color`, light colors, tints).
enum GardenActor {
    /// Timers and AppKit callbacks already run on the main thread.
    static func onMain(_ body: @MainActor () -> Void) {
        MainActor.assumeIsolated(body)
    }
}

@MainActor
enum GardenReality {
    static func vec(_ v: GardenVec3) -> SIMD3<Float> {
        SIMD3(Float(v.x), Float(v.y), Float(v.z))
    }

    static func vec(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Float> {
        SIMD3(Float(x), Float(y), Float(z))
    }

    static func color(_ rgb: GardenLighting.RGB, alpha: CGFloat = 1) -> NSColor {
        NSColor(calibratedRed: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: alpha)
    }

    static func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
        NSColor(calibratedRed: r, green: g, blue: b, alpha: a)
    }

    static func yaw(_ radians: Double) -> simd_quatf {
        simd_quatf(angle: Float(radians), axis: SIMD3<Float>(0, 1, 0))
    }

    static func euler(x: Float, y: Float, z: Float) -> simd_quatf {
        let qx = simd_quatf(angle: x, axis: SIMD3<Float>(1, 0, 0))
        let qy = simd_quatf(angle: y, axis: SIMD3<Float>(0, 1, 0))
        let qz = simd_quatf(angle: z, axis: SIMD3<Float>(0, 0, 1))
        return qy * qx * qz
    }

    static func setOpacity(_ entity: Entity, _ opacity: Float) {
        entity.components.set(OpacityComponent(opacity: max(0, min(1, opacity))))
    }

    static func opacity(of entity: Entity) -> Float {
        entity.components[OpacityComponent.self]?.opacity ?? 1
    }

    static func pbr(
        _ color: NSColor,
        roughness: Float = 0.88,
        metallic: Float = 0,
        emission: NSColor? = nil,
        emissionIntensity: Float = 0,
        opacity: Float = 1,
        doubleSided: Bool = false
    ) -> PhysicallyBasedMaterial {
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color)
        material.roughness = .init(floatLiteral: roughness)
        material.metallic = .init(floatLiteral: metallic)
        material.faceCulling = doubleSided ? .none : .back
        if let emission {
            material.emissiveColor = .init(color: emission)
            material.emissiveIntensity = emissionIntensity
        }
        if opacity < 0.999 {
            material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        }
        return material
    }

    static func unlit(_ color: NSColor, opacity: Float = 1) -> UnlitMaterial {
        var material = UnlitMaterial(color: color)
        if opacity < 0.999 {
            material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        }
        return material
    }

    static func model(_ mesh: MeshResource, _ material: any Material, name: String? = nil) -> ModelEntity {
        let entity = ModelEntity(mesh: mesh, materials: [material])
        if let name { entity.name = name }
        return entity
    }

    static func box(
        width: Float, height: Float, depth: Float,
        color: NSColor,
        roughness: Float = 0.88,
        metallic: Float = 0,
        chamfer: Float = 0,
        name: String? = nil
    ) -> ModelEntity {
        model(
            .generateBox(width: width, height: height, depth: depth, cornerRadius: chamfer),
            pbr(color, roughness: roughness, metallic: metallic),
            name: name)
    }

    static func sphere(radius: Float, material: any Material, name: String? = nil) -> ModelEntity {
        model(.generateSphere(radius: radius), material, name: name)
    }

    static func cylinder(radius: Float, height: Float, material: any Material, name: String? = nil) -> ModelEntity {
        model(.generateCylinder(height: height, radius: radius), material, name: name)
    }

    static func plane(width: Float, height: Float, material: any Material, name: String? = nil) -> ModelEntity {
        model(.generatePlane(width: width, height: height), material, name: name)
    }

    static func walk(_ entity: Entity, _ body: (Entity) -> Void) {
        body(entity)
        for child in entity.children { walk(child, body) }
    }

    static func enableCollision(_ entity: Entity) {
        entity.generateCollisionShapes(recursive: true)
    }

    static func addCollisionBox(_ entity: Entity, size: SIMD3<Float>, offset: SIMD3<Float> = .zero) {
        _ = offset
        let shape = ShapeResource.generateBox(size: size)
        entity.components.set(CollisionComponent(shapes: [shape]))
    }
}

/// Cloth-ready character slots. Vera and Mia stay rigid today; a later robe
/// can parent a simulated mesh under `clothRoot` and add macOS 27 cloth
/// components without rebuilding the garden hierarchy.
@MainActor
enum GardenClothReady {
    static let bodyName = "CharacterBody"
    static let clothRootName = "ClothRoot"
    static let colliderRootName = "ClothColliders"

    static func makeHierarchy(named name: String) -> (root: Entity, body: Entity, cloth: Entity, colliders: Entity) {
        let root = Entity()
        root.name = name
        let body = Entity()
        body.name = bodyName
        let cloth = Entity()
        cloth.name = clothRootName
        let colliders = Entity()
        colliders.name = colliderRootName
        root.addChild(body)
        root.addChild(cloth)
        root.addChild(colliders)
        return (root, body, cloth, colliders)
    }
}
