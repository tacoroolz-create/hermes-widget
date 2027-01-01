import Foundation
import RealityKit
import simd

/// Live skirt cloth for VRoid `*SkirtCloth*` meshes on macOS 27.
/// If RealityKit cannot build a cloth proxy, the skirt keeps its baked skin weights.
@MainActor
final class GardenClothController {
    private weak var simulationRoot: Entity?
    private var colliderEntities: [Entity] = []

    func attach(
        characterRoot: Entity,
        hips: Entity?,
        outdoor: Bool,
        breeze: Double
    ) {
        detach()
        #if compiler(>=6.0)
        if #available(macOS 27.0, *) {
            attachCloth(characterRoot: characterRoot, hips: hips, outdoor: outdoor, breeze: breeze)
        }
        #endif
    }

    func setBreeze(_ breeze: Double, outdoor: Bool) {
        #if compiler(>=6.0)
        if #available(macOS 27.0, *) {
            applyWind(breeze: breeze, outdoor: outdoor)
        }
        #endif
    }

    func detach() {
        for collider in colliderEntities {
            collider.removeFromParent()
        }
        colliderEntities.removeAll()
        if #available(macOS 27.0, *) {
            simulationRoot?.components.remove(ClothSimulationComponent.self)
        }
        simulationRoot = nil
    }

    #if compiler(>=6.0)
    @available(macOS 27.0, *)
    private func attachCloth(
        characterRoot: Entity,
        hips: Entity?,
        outdoor: Bool,
        breeze: Double
    ) {
        let skirts = GardenAssetLoader.skirtClothEntities(in: characterRoot)
        guard !skirts.isEmpty else { return }

        var simulation = ClothSimulationComponent()
        simulation.gravity = SIMD3<Float>(0, -6.4, 0)
        simulation.dampingFactor = 0.34
        characterRoot.components.set(simulation)
        simulationRoot = characterRoot
        applyWind(breeze: breeze, outdoor: outdoor)

        var attachedAny = false
        for skirt in skirts {
            if attachSkirt(skirt) {
                attachedAny = true
            }
        }
        guard attachedAny else {
            characterRoot.components.remove(ClothSimulationComponent.self)
            simulationRoot = nil
            return
        }
        addLegColliders(hips: hips ?? characterRoot)
    }

    @available(macOS 27.0, *)
    private func attachSkirt(_ skirt: Entity) -> Bool {
        guard let model = skirt.components[ModelComponent.self] else { return false }
        do {
            let clothMesh = try ClothMeshResource(from: model.mesh)
            var body = ClothBodyComponent(mesh: clothMesh)
            let pinned = waistVertices(in: clothMesh)
            // A loose waist lets the cloth proxy drift off the skinned bodice.
            // If the seam band cannot be pinned, keep the baked skin weights.
            guard pinned.count >= 6 else { return false }
            body.motionTypes.set(vertexIndices: pinned, value: .kinematic)
            skirt.components.set(body)
            return true
        } catch {
            return false
        }
    }

    @available(macOS 27.0, *)
    private func waistVertices(in mesh: ClothMeshResource) -> [UInt32] {
        let count = mesh.vertexCount
        guard count > 0 else { return [] }
        var maxY = -Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(count)
        for index in 0..<count {
            let position = mesh.position(at: UInt32(index))
            positions.append(position)
            maxY = max(maxY, position.y)
            minY = min(minY, position.y)
        }
        let span = max(0.001, maxY - minY)
        let band = max(0.06, span * 0.24)
        var pinned: [UInt32] = []
        for (index, position) in positions.enumerated() {
            if position.y >= maxY - band {
                pinned.append(UInt32(index))
            }
        }
        if pinned.count < 6 {
            let wider = max(band, span * 0.32)
            pinned.removeAll()
            for (index, position) in positions.enumerated() {
                if position.y >= maxY - wider {
                    pinned.append(UInt32(index))
                }
            }
        }
        return pinned
    }

    @available(macOS 27.0, *)
    private func addLegColliders(hips: Entity) {
        let pelvis = makeCapsule(name: "ClothPelvis", height: 0.16, radius: 0.11)
        pelvis.position = SIMD3(0, -0.02, 0)
        hips.addChild(pelvis)
        colliderEntities.append(pelvis)

        let left = makeCapsule(name: "ClothLeftThigh", height: 0.28, radius: 0.07)
        left.position = SIMD3(-0.08, -0.22, 0)
        hips.addChild(left)
        colliderEntities.append(left)

        let right = makeCapsule(name: "ClothRightThigh", height: 0.28, radius: 0.07)
        right.position = SIMD3(0.08, -0.22, 0)
        hips.addChild(right)
        colliderEntities.append(right)
    }

    @available(macOS 27.0, *)
    private func makeCapsule(name: String, height: Float, radius: Float) -> Entity {
        let entity = Entity()
        entity.name = name
        entity.components.set(
            ClothColliderComponent(shape: .capsule(ClothCapsuleShape(height: height, radius: radius))))
        return entity
    }

    @available(macOS 27.0, *)
    private func applyWind(breeze: Double, outdoor: Bool) {
        guard let simulationRoot,
              var simulation = simulationRoot.components[ClothSimulationComponent.self]
        else { return }
        if outdoor {
            let strength = Float(max(0, min(1, breeze)))
            simulation.wind = SIMD3<Float>(0.35 * strength, 0, 0.18 * strength)
        } else {
            simulation.wind = .zero
        }
        simulationRoot.components.set(simulation)
    }
    #endif
}
