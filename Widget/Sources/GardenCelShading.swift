import AppKit
import Foundation
import Metal
import RealityKit

/// Live PBR / Cel-Shaded shading controller for characters, props, and stages.
///
/// Compiles the bundled CelShading.metal shader at runtime via
/// MTLDevice.makeLibrary(source:options:) (so Command Line Tools builds work
/// without Xcode's metal compiler), converts opaque PBR/Simple materials to
/// CustomMaterial while caching each entity's original PBR materials for
/// lossless restoration when switching back to PBR.
///
/// Eye/iris/highlight/lash/brow/mouth-interior, glass, Pip's live EyeCore,
/// alpha-blended (.transparent), and unsupported/ShaderGraph materials are
/// explicitly skipped so they always keep their original PBR materials intact.
@MainActor
final class GardenCelShading {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case pbr
        case cel

        var id: String { rawValue }

        var label: String {
            switch self {
            case .pbr: return "PBR"
            case .cel: return "Cel-Shaded"
            }
        }

        static let defaultsKey = "veraCity.shading.mode"

        static func restore(defaults: UserDefaults = .standard) -> Mode {
            guard let raw = defaults.string(forKey: defaultsKey),
                  let mode = Mode(rawValue: raw) else {
                return .pbr
            }
            return mode
        }

        func persist(defaults: UserDefaults = .standard) {
            defaults.set(rawValue, forKey: Self.defaultsKey)
        }
    }

    private(set) var mode: Mode = Mode.restore()
    private var originalMaterials: [ObjectIdentifier: [any Material]] = [:]
    private var surfaceShader: CustomMaterial.SurfaceShader?
    private var shaderAttempted = false

    /// Case-insensitive tokens for eye, face-detail, glass, and FX materials
    /// that must always keep their original PBR / alpha-blended materials.
    private static let skippedMaterialTokens: [String] = [
        "eyeiris", "eyehighlight", "eyewhite", "eyeline", "eyelash",
        "eyebrow", "facebrow", "cornea", "iris", "pupil", "sclera",
        "facemouth", "mouth", "teeth", "tongue",
        "pip_eyecore", "eyecore", "lanternglass", "glass", "sky",
    ]

    func setMode(_ next: Mode, roots: [Entity]) {
        mode = next
        next.persist()
        apply(to: roots)
    }

    /// Re-apply the active shading mode to one or more entity subtrees.
    func apply(to roots: [Entity]) {
        switch mode {
        case .cel:
            guard let shader = loadShaderIfNeeded() else { return }
            for root in roots {
                applyCel(to: root, shader: shader)
            }
        case .pbr:
            for root in roots {
                restorePBR(on: root)
            }
        }
    }

    /// Drop cached original materials for an entity subtree before replacing it
    /// (e.g. when swapping characters, outfits, or stages) so cache entries do
    /// not accumulate.
    func clearCache(under root: Entity) {
        walk(root) { entity in
            originalMaterials.removeValue(forKey: ObjectIdentifier(entity))
        }
    }

    /// Temporarily restore PBR materials on a subtree without changing mode
    /// (used before mutating PBR dress presets so originalDressMaterials stays pure PBR).
    func setTemporaryPBR(on root: Entity) {
        restorePBR(on: root)
    }

    /// Update the cached original PBR materials for an entity subtree (e.g.
    /// after applying a Vera dress color preset) and re-apply cel shading if
    /// currently active.
    func refreshMaterials(under root: Entity) {
        guard mode == .cel, let shader = loadShaderIfNeeded() else { return }
        walk(root) { entity in
            guard !shouldSkip(entity: entity) else { return }
            guard var model = entity.components[ModelComponent.self], !model.materials.isEmpty else { return }
            let hasConvertibleNonCustom = model.materials.contains { mat in
                !(mat is CustomMaterial) && !shouldSkip(material: mat, entityName: entity.name)
            }
            if hasConvertibleNonCustom {
                originalMaterials[ObjectIdentifier(entity)] = model.materials
                let (converted, changed) = convertMaterials(model.materials, shader: shader, entityName: entity.name)
                if changed {
                    model.materials = converted
                    entity.components.set(model)
                }
            }
        }
    }

    // MARK: - Metal Shader Loading

    func loadShaderIfNeeded() -> CustomMaterial.SurfaceShader? {
        if let surfaceShader { return surfaceShader }
        if shaderAttempted { return nil }
        shaderAttempted = true

        guard let device = MTLCreateSystemDefaultDevice(),
              let source = loadMetalSource() else {
            return nil
        }
        do {
            let library = try device.makeLibrary(source: source, options: nil)
            let shader = CustomMaterial.SurfaceShader(named: "veraCelSurface", in: library)
            self.surfaceShader = shader
            return shader
        } catch {
            NSLog("GardenCelShading: failed to compile CelShading.metal: %@", String(describing: error))
            return nil
        }
    }

    private func loadMetalSource() -> String? {
        var candidates: [URL] = []
        if let bundled = Bundle.main.url(forResource: "CelShading", withExtension: "metal") {
            candidates.append(bundled)
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("build/VeraCity.app/Contents/Resources/CelShading.metal"))
        candidates.append(cwd.appendingPathComponent("Widget/Sources/CelShading.metal"))
        for url in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
                return text
            }
        }
        return nil
    }

    // MARK: - Conversion & Restoration

    private func applyCel(to root: Entity, shader: CustomMaterial.SurfaceShader) {
        walk(root) { entity in
            guard !shouldSkip(entity: entity) else { return }
            guard var model = entity.components[ModelComponent.self], !model.materials.isEmpty else { return }
            let key = ObjectIdentifier(entity)
            let sourceMaterials: [any Material]
            if let cached = originalMaterials[key] {
                sourceMaterials = cached
            } else {
                originalMaterials[key] = model.materials
                sourceMaterials = model.materials
            }
            let (converted, changed) = convertMaterials(sourceMaterials, shader: shader, entityName: entity.name)
            if changed {
                model.materials = converted
                entity.components.set(model)
            }
        }
    }

    private func restorePBR(on root: Entity) {
        walk(root) { entity in
            let key = ObjectIdentifier(entity)
            guard let original = originalMaterials[key],
                  var model = entity.components[ModelComponent.self] else { return }
            model.materials = original
            entity.components.set(model)
        }
    }

    private func shouldSkip(entity: Entity) -> Bool {
        let lower = entity.name.lowercased()
        // Keep Pip's live TTS-pulsing emissive eye core, lantern glass, and sky/fx entities untouched.
        if lower.contains("pip_eyecore") || lower.contains("eyecore")
            || lower.contains("lanternglass") || lower.contains("sky") {
            return true
        }
        return false
    }

    /// Returns true when a material should remain untouched original PBR/alpha
    /// rather than being converted to a cel-shaded CustomMaterial.
    func shouldSkip(material: any Material, entityName: String) -> Bool {
        // Leave already-custom, unlit (fireflies/rain/glows), and occlusion materials intact.
        if material is CustomMaterial || material is UnlitMaterial || material is OcclusionMaterial {
            return true
        }
        // Only convert known PBR or Simple materials; fall back safely to original
        // material for ShaderGraphMaterial or any other unsupported type so nothing
        // is ever wiped to solid white.
        guard material is PhysicallyBasedMaterial || material is SimpleMaterial else {
            return true
        }

        let matLower = (material.name ?? "").lowercased()
        let entLower = entityName.lowercased()
        for token in Self.skippedMaterialTokens {
            if matLower.contains(token) || entLower.contains(token) {
                return true
            }
        }

        // Preserve all alpha-blended (.transparent) materials (eyes, lashes, brows,
        // hair cards, glass vessels, foliage) as original PBR so CustomMaterial
        // never breaks alpha blending or hides irises.
        if let pbr = material as? PhysicallyBasedMaterial {
            if case .transparent = pbr.blending {
                return true
            }
        }
        return false
    }

    private func convertMaterials(
        _ materials: [any Material],
        shader: CustomMaterial.SurfaceShader,
        entityName: String
    ) -> ([any Material], Bool) {
        var changed = false
        let out = materials.map { material -> any Material in
            let converted = convertMaterial(material, shader: shader, entityName: entityName)
            if converted is CustomMaterial && !(material is CustomMaterial) {
                changed = true
            }
            return converted
        }
        return (out, changed)
    }

    private func convertMaterial(
        _ material: any Material,
        shader: CustomMaterial.SurfaceShader,
        entityName: String
    ) -> any Material {
        if shouldSkip(material: material, entityName: entityName) {
            return material
        }

        let pbr: PhysicallyBasedMaterial
        if let existing = material as? PhysicallyBasedMaterial {
            pbr = existing
        } else if let simple = material as? SimpleMaterial {
            var converted = PhysicallyBasedMaterial()
            if let tex = simple.color.texture {
                converted.baseColor = .init(tint: simple.color.tint, texture: tex)
            } else {
                converted.baseColor = .init(tint: simple.color.tint)
            }
            pbr = converted
        } else {
            return material
        }

        do {
            var custom = try CustomMaterial(surfaceShader: shader, lightingModel: .unlit)
            custom.faceCulling = pbr.faceCulling

            // Base color tint + optional texture.
            let hasBaseTex: Float = pbr.baseColor.texture != nil ? 1.0 : 0.0
            if let tex = pbr.baseColor.texture {
                custom.baseColor = CustomMaterial.BaseColor(
                    tint: pbr.baseColor.tint,
                    texture: CustomMaterial.Texture(tex.resource)
                )
            } else {
                custom.baseColor = CustomMaterial.BaseColor(tint: pbr.baseColor.tint)
            }

            // Emissive color + optional texture + intensity.
            let hasEmissiveTex: Float = pbr.emissiveColor.texture != nil ? 1.0 : 0.0
            let emissiveIntensity = max(0.0, pbr.emissiveIntensity)
            if let emTex = pbr.emissiveColor.texture {
                custom.emissiveColor = CustomMaterial.EmissiveColor(
                    color: pbr.emissiveColor.color,
                    texture: CustomMaterial.Texture(emTex.resource)
                )
            } else {
                custom.emissiveColor = CustomMaterial.EmissiveColor(color: pbr.emissiveColor.color)
            }

            // Opaque (and optional alpha-cutout threshold for hair fringes / skin borders).
            custom.blending = .opaque
            if let threshold = pbr.opacityThreshold {
                custom.opacityThreshold = threshold
            }

            custom.custom.value = SIMD4<Float>(hasBaseTex, hasEmissiveTex, 0.0, emissiveIntensity)
            return custom
        } catch {
            NSLog("GardenCelShading: CustomMaterial creation failed on %@: %@", entityName, String(describing: error))
            return material
        }
    }

    private func walk(_ entity: Entity, _ visit: (Entity) -> Void) {
        visit(entity)
        for child in entity.children {
            walk(child, visit)
        }
    }
}
