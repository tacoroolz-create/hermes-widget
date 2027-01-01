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
    private static let mouthKeys = [
        "Fcl_MTH_A", "Fcl_MTH_I", "Fcl_MTH_U", "Fcl_MTH_E", "Fcl_MTH_O",
    ]
    private var speechLevel: Float = 0
    private var speechSnippet = ""
    private var viseme: [String: Float] = [:]
    private var visemeTarget: [String: Float] = [:]
    static let formantLipSyncKey = "veraCity.voice.formantLipSync"
    var formantLipSyncEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.formantLipSyncKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: Self.formantLipSyncKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.formantLipSyncKey)
            if !newValue {
                usingFormants = false
                visemeTarget = [:]
            }
        }
    }
    private var usingFormants = false

    func attach(to root: Entity) {
        faceEntity = findFace(in: root)
        expression = [:]
        expressionTarget = relaxedSmile()
        viseme = [:]
        visemeTarget = [:]
        usingFormants = false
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
        speechLevel = 0
        speechSnippet = ""
        viseme = [:]
        visemeTarget = [:]
        usingFormants = false
    }

    func setSpeaking(_ on: Bool) {
        speaking = on
        if !on {
            usingFormants = false
            speechLevel = 0
            speechSnippet = ""
            visemeTarget = [:]
        }
    }

    func setFormants(_ weights: FormantWeights) {
        guard formantLipSyncEnabled else {
            usingFormants = false
            return
        }
        if weights.maxWeight > 0.001 {
            usingFormants = true
            speaking = true
            visemeTarget = weights.blendShapeWeights
        } else {
            visemeTarget = [:]
            if !speaking {
                usingFormants = false
            }
        }
    }

    func setSpeech(level: Float, snippet: String) {
        speechLevel = max(0, min(1, level))
        speechSnippet = snippet
        if speechLevel <= 0.02 && !speaking {
            usingFormants = false
            visemeTarget = [:]
            return
        }
        speaking = speaking || speechLevel > 0.02
        // When live LPC formant weights are active (AVAudioEngine TTS playback),
        // let them drive the 5 vowel blendshapes without being overwritten by
        // the text-snippet fallback.
        if !usingFormants {
            visemeTarget = Self.visemes(snippet: snippet, open: speechLevel)
        }
    }

    func setClip(_ clip: String) {
        expressionTarget = weights(for: clip)
    }

    func setMood(_ raw: String) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "happy", "excited", "joy":
            expressionTarget = ["Fcl_ALL_Joy": 0.88, "Fcl_ALL_Fun": 0.32]
        case "sad", "flustered", "sorrow":
            expressionTarget = ["Fcl_ALL_Sorrow": 0.86]
        case "surprised", "thinking", "confused":
            expressionTarget = ["Fcl_ALL_Surprised": 0.62]
        case "angry":
            expressionTarget = ["Fcl_ALL_Angry": 0.8]
        case "neutral":
            expressionTarget = relaxedSmile()
        default:
            break
        }
    }

    func petReaction() {
        expressionTarget = [
            "Fcl_ALL_Joy": 0.72,
            "Fcl_ALL_Fun": 0.38,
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
        blendViseme()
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

    private func blendViseme() {
        let target = speaking ? visemeTarget : [:]
        for key in Self.mouthKeys {
            let current = viseme[key] ?? 0
            let goal = target[key] ?? 0
            viseme[key] = current + (goal - current) * (speaking ? 0.55 : 0.45)
        }
        if !speaking, (viseme.values.max() ?? 0) < 0.01 {
            viseme = [:]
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
            || (expression["Fcl_EYE_Close"] ?? 0) > 0.35
            || (expressionTarget["Fcl_EYE_Close"] ?? 0) > 0.35
    }

    private func applyWeights() {
        guard let faceEntity else { return }
        var weights = expression
        if !eyesClosedByExpression {
            weights["Fcl_EYE_Close"] = max(weights["Fcl_EYE_Close"] ?? 0, blinkWeight)
        }
        if speaking || (viseme.values.max() ?? 0) > 0.02 {
            for (name, value) in viseme {
                weights[name] = max(weights[name] ?? 0, value)
            }
        } else {
            for name in Self.mouthKeys {
                weights[name] = expression[name] ?? 0
            }
        }
        setWeights(weights, on: faceEntity)
    }

    private func scheduleBlink() {
        let delay = 3.5 + Double.random(in: 0...3.0)
        nextBlink = Date().addingTimeInterval(delay)
    }

    private func weights(for clip: String) -> [String: Float] {
        GardenEmotes.faceWeights(for: clip)
    }

    private func relaxedSmile() -> [String: Float] {
        ["Fcl_ALL_Fun": 0.16]
    }

    static func visemes(snippet: String, open: Float) -> [String: Float] {
        let closed: [String: Float] = [
            "Fcl_MTH_A": 0, "Fcl_MTH_I": 0, "Fcl_MTH_U": 0, "Fcl_MTH_E": 0, "Fcl_MTH_O": 0,
        ]
        guard open > 0.03 else { return closed }
        var counts: [Swift.Character: Float] = ["a": 0, "i": 0, "u": 0, "e": 0, "o": 0]
        for scalar in snippet.lowercased() {
            switch scalar {
            case "a": counts["a", default: 0] += 1
            case "i", "y": counts["i", default: 0] += 1
            case "u", "w": counts["u", default: 0] += 1
            case "e": counts["e", default: 0] += 1
            case "o": counts["o", default: 0] += 1
            default: break
            }
        }
        let total = counts.values.reduce(0, +)
        let gain = min(1, open)
        if total <= 0 {
            return [
                "Fcl_MTH_A": 0.55 * gain,
                "Fcl_MTH_I": 0, "Fcl_MTH_U": 0, "Fcl_MTH_E": 0, "Fcl_MTH_O": 0.12 * gain,
            ]
        }
        return [
            "Fcl_MTH_A": (counts["a"] ?? 0) / total * gain,
            "Fcl_MTH_I": (counts["i"] ?? 0) / total * gain,
            "Fcl_MTH_U": (counts["u"] ?? 0) / total * gain,
            "Fcl_MTH_E": (counts["e"] ?? 0) / total * gain,
            "Fcl_MTH_O": (counts["o"] ?? 0) / total * gain,
        ]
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
