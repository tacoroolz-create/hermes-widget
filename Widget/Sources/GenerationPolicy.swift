import Foundation

/// Frequency and confidence rules for conversational images. Model proposals
/// never bypass this gate; "occasionally" is calendar state, not random chance.
struct GenerationPolicy {
    static let automaticConfidence = 0.85
    static let offerConfidence = 0.55
    static let automaticCooldown: TimeInterval = 20 * 3600
    static let offerCooldown: TimeInterval = 6 * 3600

    static func allowsAutomatic(lane: String, confidence: Double, enabled: Bool,
                                requestInFlight: Bool, now: Date, lastAutomatic: Date?) -> Bool {
        guard enabled, !requestInFlight, lane == "generate",
              confidence >= automaticConfidence else { return false }
        if let lastAutomatic {
            guard now.timeIntervalSince(lastAutomatic) >= automaticCooldown else { return false }
            if Calendar.current.isDate(now, inSameDayAs: lastAutomatic) { return false }
        }
        return true
    }

    static func allowsOffer(lane: String, confidence: Double, enabled: Bool,
                            requestInFlight: Bool, now: Date, lastOffer: Date?) -> Bool {
        guard enabled, !requestInFlight, lane == "offer",
              confidence >= offerConfidence else { return false }
        if let lastOffer, now.timeIntervalSince(lastOffer) < offerCooldown { return false }
        return true
    }

    static func boundedPrompt(_ text: String) -> String? {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !prompt.isEmpty && prompt.count <= 4000 ? prompt : nil
    }
}
