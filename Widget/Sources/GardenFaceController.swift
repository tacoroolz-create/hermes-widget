import Foundation
import RealityKit

/// Drives VRoid `Fcl_*` facial blendshapes. Meshy rigs without those weights
/// stay unchanged.
@MainActor
final class GardenFaceController {
    private weak var faceEntity: Entity?
    private var timer: Timer?
    private var nextBlink = Date().addingTimeInterval(4.2)
    private var blinkStarted: Date?
    private var expression: [String: Float] = [:]
    private var expressionTarget: [String: Float] = [:]
    private var speaking = false
    private var started = Date()

    func attach(to root: Entity) {
        faceEntity = findFace(in: root)
        expression = [:]
        expressionTarget = relaxedSmile()
        started = Date()
        scheduleBlink()
        start()
        applyWeights()
    }

    func detach() {
        timer?.invalidate()
        timer = nil
        faceEntity = nil
        expression = [:]
        expressionTarget = [:]
        speaking = false
    }

    func setSpeaking(_ on: Bool) {
        speaking = on
    }

    func setClip(_ clip: String) {
        expressionTarget = weights(for: clip)
    }

    func petReaction() {
        expressionTarget = [
            "Fcl_ALL_Joy": 0.85,
            "Fcl_ALL_Fun": 0.45,
        ]
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.expressionTarget = self?.relaxedSmile() ?? [:]
        }
    }

    private func start() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            GardenActor.onMain { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard faceEntity != nil else { return }
        blendExpression()
        updateBlink()
        applyWeights()
        if Date() >= nextBlink, blinkStarted == nil, !eyesClosedByExpression {
            blinkStarted = Date()
        }
    }

    private func blendExpression() {
        let keys = Set(expression.keys).union(expressionTarget.keys)
        for key in keys {
            let current = expression[key] ?? 0
            let target = expressionTarget[key] ?? 0
            expression[key] = current + (target - current) * 0.18
        }
    }

    private func updateBlink() {
        guard let blinkStarted else { return }
        let t = Date().timeIntervalSince(blinkStarted)
        if t >= 0.12 {
            self.blinkStarted = nil
            scheduleBlink()
        }
    }

    private var blinkWeight: Float {
        guard let blinkStarted else { return 0 }
        let t = Date().timeIntervalSince(blinkStarted)
        if t < 0.05 { return Float(t / 0.05) }
        if t < 0.12 { return Float(1 - (t - 0.05) / 0.07) }
        return 0
    }

    private var eyesClosedByExpression: Bool {
        (expression["Fcl_ALL_Joy"] ?? 0) > 0.45
            || (expressionTarget["Fcl_ALL_Joy"] ?? 0) > 0.45
    }

    private func applyWeights() {
        guard let faceEntity else { return }
        var weights = expression
        if !eyesClosedByExpression {
            weights["Fcl_EYE_Close"] = max(weights["Fcl_EYE_Close"] ?? 0, blinkWeight)
        }
        if speaking {
            let t = Date().timeIntervalSince(started)
            weights["Fcl_MTH_A"] = Float(0.18 + 0.22 * (0.5 + 0.5 * sin(t * 11.0)))
            weights["Fcl_MTH_O"] = Float(0.10 + 0.16 * (0.5 + 0.5 * sin(t * 8.4 + 0.8)))
            weights["Fcl_MTH_E"] = Float(0.08 + 0.12 * (0.5 + 0.5 * sin(t * 13.2 + 1.6)))
        }
        setWeights(weights, on: faceEntity)
    }

    private func scheduleBlink() {
        let delay = 3.5 + Double.random(in: 0...3.0)
        nextBlink = Date().addingTimeInterval(delay)
    }

    private func weights(for clip: String) -> [String: Float] {
        switch clip {
        case "laugh", "dance", "sit_chair_tea_sip":
            return clip == "sit_chair_tea_sip"
                ? relaxedSmile()
                : ["Fcl_ALL_Joy": 0.9, "Fcl_ALL_Fun": 0.35]
        case "sad":
            return ["Fcl_ALL_Sorrow": 0.85]
        case "shrug":
            return ["Fcl_ALL_Surprised": 0.4]
        case "look_around":
            return ["Fcl_ALL_Fun": 0.28]
        case "idle", "walk", "sit_chair_tea", "sit_lounge_read":
            return relaxedSmile()
        default:
            return relaxedSmile()
        }
    }

    private func relaxedSmile() -> [String: Float] {
        ["Fcl_ALL_Fun": 0.16, "Fcl_MTH_A": 0.04]
    }

    private func findFace(in root: Entity) -> Entity? {
        var match: Entity?
        GardenAssetLoader.walk(root) { entity in
            if match != nil { return }
            if let component = entity.components[BlendShapeWeightsComponent.self],
               containsFaceWeights(component) {
                match = entity
                return
            }
            guard let model = entity.components[ModelComponent.self] else { return }
            let mapping = BlendShapeWeightsMapping(meshResource: model.mesh)
            let component = BlendShapeWeightsComponent(weightsMapping: mapping)
            if containsFaceWeights(component) {
                entity.components.set(component)
                match = entity
            }
        }
        return match
    }

    private func containsFaceWeights(_ component: BlendShapeWeightsComponent) -> Bool {
        for data in component.weightSet {
            if data.weightNames.contains(where: { $0.hasPrefix("Fcl_") }) {
                return true
            }
        }
        return false
    }

    private func setWeights(_ values: [String: Float], on entity: Entity) {
        guard var component = entity.components[BlendShapeWeightsComponent.self] else { return }
        var set = component.weightSet
        for data in set {
            var next = data
            var weights = next.weights
            let names = next.weightNames
            for (offset, name) in names.enumerated() {
                guard name.hasPrefix("Fcl_") else { continue }
                let index = weights.index(weights.startIndex, offsetBy: offset)
                guard index < weights.endIndex else { continue }
                weights[index] = values[name] ?? 0
            }
            next.weights = weights
            _ = set.set(next)
        }
        component.weightSet = set
        entity.components.set(component)
    }
}
