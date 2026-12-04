import Foundation

let now = Date()
let earlier = now.addingTimeInterval(-3600)
assert(GenerationPolicy.allowsAutomatic(lane: "generate", confidence: 0.95,
    enabled: true, requestInFlight: false, now: now, lastAutomatic: nil))
assert(!GenerationPolicy.allowsAutomatic(lane: "offer", confidence: 0.99,
    enabled: true, requestInFlight: false, now: now, lastAutomatic: nil))
assert(!GenerationPolicy.allowsAutomatic(lane: "generate", confidence: 0.70,
    enabled: true, requestInFlight: false, now: now, lastAutomatic: nil))
assert(!GenerationPolicy.allowsAutomatic(lane: "generate", confidence: 0.95,
    enabled: false, requestInFlight: false, now: now, lastAutomatic: nil))
assert(!GenerationPolicy.allowsAutomatic(lane: "generate", confidence: 0.95,
    enabled: true, requestInFlight: true, now: now, lastAutomatic: nil))
assert(!GenerationPolicy.allowsAutomatic(lane: "generate", confidence: 0.95,
    enabled: true, requestInFlight: false, now: now, lastAutomatic: earlier))
assert(GenerationPolicy.allowsAutomatic(lane: "generate", confidence: 0.95,
    enabled: true, requestInFlight: false, now: now,
    lastAutomatic: now.addingTimeInterval(-25 * 3600)))

assert(GenerationPolicy.allowsOffer(lane: "offer", confidence: 0.60,
    enabled: true, requestInFlight: false, now: now, lastOffer: nil))
assert(!GenerationPolicy.allowsOffer(lane: "offer", confidence: 0.60,
    enabled: true, requestInFlight: false, now: now, lastOffer: earlier))
assert(GenerationPolicy.allowsOffer(lane: "offer", confidence: 0.60,
    enabled: true, requestInFlight: false, now: now,
    lastOffer: now.addingTimeInterval(-7 * 3600)))
assert(!GenerationPolicy.allowsOffer(lane: "generate", confidence: 0.99,
    enabled: true, requestInFlight: false, now: now, lastOffer: nil))

assert(GenerationPolicy.boundedPrompt("  a glass forest  ") == "a glass forest")
assert(GenerationPolicy.boundedPrompt("   ") == nil)
assert(GenerationPolicy.boundedPrompt(String(repeating: "x", count: 4001)) == nil)
print("ok — hybrid image lanes, confidence, daily/cooldown gates, prompt limits")
