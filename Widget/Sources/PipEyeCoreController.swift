import AppKit
import Foundation
import RealityKit
import simd

/// Drives Pip's emissive red `Pip_EyeCore` material & entity: calm breathing idle glow
/// when silent, pulsing emissive intensity and subtle scale in sync with live TTS audio level & formants.
@MainActor
final class PipEyeCoreController {
    private weak var hostModelEntity: Entity?
    private var eyeMaterialIndex: Int?
    private weak var eyeChildEntity: Entity?
    private var restScale = SIMD3<Float>(1, 1, 1)
    private var speaking = false
    private var targetLevel: Float = 0
    private var smoothedLevel: Float = 0
    private var phase: Double = 0
    private var lastTick = Date()

    func attach(to root: Entity) {
        detach()
        findEyeTargets(in: root)
        guard isAttached else { return }
        if let eyeChildEntity {
            restScale = eyeChildEntity.scale
        }
        lastTick = Date()
        applyVisual(intensity: 1.25, scaleBoost: 0)
    }

    func detach() {
        if let eyeChildEntity {
            eyeChildEntity.scale = restScale
        }
        hostModelEntity = nil
        eyeMaterialIndex = nil
        eyeChildEntity = nil
        speaking = false
        targetLevel = 0
        smoothedLevel = 0
        phase = 0
    }

    var isAttached: Bool {
        (hostModelEntity != nil && eyeMaterialIndex != nil) || eyeChildEntity != nil
    }

    func setSpeaking(_ on: Bool) {
        speaking = on
        if !on {
            targetLevel = 0
        }
    }

    func setSpeech(level: Float) {
        let clamped = max(0, min(1, level))
        if clamped > 0.01 {
            speaking = true
        }
        targetLevel = max(targetLevel * 0.5, clamped)
    }

    func setFormants(_ weights: FormantWeights) {
        let energy = max(0, min(1, weights.maxWeight * 1.15))
        if energy > 0.01 {
            speaking = true
            targetLevel = max(targetLevel * 0.4, energy)
        } else if !speaking {
            targetLevel = 0
        }
    }

    func tick() {
        guard isAttached else { return }
        let now = Date()
        let dt = min(0.1, max(1.0 / 120.0, now.timeIntervalSince(lastTick)))
        lastTick = now
        phase += dt

        let desired: Float = speaking ? max(0.20, targetLevel) : 0
        let alpha: Float = desired > smoothedLevel ? 0.35 : 0.14
        smoothedLevel += (desired - smoothedLevel) * alpha
        targetLevel *= 0.86

        let idleBreath = Float(0.5 + 0.5 * sin(phase * 2.3))
        let speakingFlicker = speaking ? Float(0.5 + 0.5 * sin(phase * 15.0)) * 0.28 * smoothedLevel : 0
        let intensity = 1.15 + idleBreath * 0.30 + smoothedLevel * 3.1 + speakingFlicker
        let scaleBoost = smoothedLevel * 0.10 + (speaking ? idleBreath * 0.015 : idleBreath * 0.006)
        applyVisual(intensity: intensity, scaleBoost: scaleBoost)
    }

    private func applyVisual(intensity: Float, scaleBoost: Float) {
        if let eyeChildEntity {
            let s = 1.0 + scaleBoost
            eyeChildEntity.scale = restScale * SIMD3<Float>(s, s, s)
        }
        guard let hostModelEntity,
              let idx = eyeMaterialIndex,
              var model = hostModelEntity.components[ModelComponent.self],
              idx < model.materials.count
        else { return }

        let greenBoost = CGFloat(min(0.20, smoothedLevel * 0.20))
        let redGlow = NSColor(srgbRed: 1.0, green: 0.04 + greenBoost, blue: 0.02, alpha: 1.0)
        var pbr = GardenAssetLoader.asPBR(model.materials[idx])
        pbr.baseColor = .init(tint: NSColor(srgbRed: 0.90, green: 0.03, blue: 0.02, alpha: 1.0))
        pbr.roughness = .init(floatLiteral: 0.16)
        pbr.metallic = .init(floatLiteral: 0.08)
        pbr.emissiveColor = .init(color: redGlow)
        pbr.emissiveIntensity = intensity
        model.materials[idx] = pbr
        hostModelEntity.components.set(model)
    }

    private func findEyeTargets(in root: Entity) {
        GardenAssetLoader.walk(root) { entity in
            let lower = entity.name.lowercased()
            if eyeChildEntity == nil && (lower == "pip_eyecore" || lower.contains("eyecore")) {
                eyeChildEntity = entity
            }
            if hostModelEntity == nil, let mc = entity.components[ModelComponent.self] {
                if let idx = mc.materials.firstIndex(where: { ($0.name ?? "").lowercased().contains("eyecore") }) {
                    hostModelEntity = entity
                    eyeMaterialIndex = idx
                } else if lower.contains("eyecore") && !mc.materials.isEmpty {
                    hostModelEntity = entity
                    eyeMaterialIndex = 0
                }
            }
        }
    }
}
