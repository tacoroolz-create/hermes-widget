import Foundation

// Native memory store checks. No app, network, model, or real Application
// Support directory involved: every run gets a fresh temporary database.
let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("vera-memory-test-\(UUID().uuidString)")
let dbURL = directory.appendingPathComponent("memory.db")
let now = Date(timeIntervalSince1970: 1_800_000_000)
let day: TimeInterval = 86400

let store = try! MemoryStore(url: dbURL)

// Stable facts do not spontaneously become follow-ups.
let preference = try! store.add(summary: "Charles enjoys death metal", kind: "preference",
                                topics: ["music"], importance: 4, now: now)
assert(preference.followUp == nil)
assert(try! store.nextOpening(now: now + 30 * day) == nil)

// A future event stays quiet until it is due; its explicit date outranks every
// undated open loop. The opening is the stored question, not a generated guess.
let camping = try! store.add(summary: "Charles is taking his daughter camping",
                             kind: "event", importance: 4,
                             followUp: .init(question: "How was the camping trip with your daughter?",
                                             dueAt: now.addingTimeInterval(3 * day)), now: now)
assert(try! store.nextOpening(now: now) == nil)
assert(try! store.nextOpening(now: now.addingTimeInterval(2 * day)) == nil)
assert(try! store.nextOpening(now: now.addingTimeInterval(3 * day))?.id == camping.id)

// An undated open loop becomes eligible after two days, never by random choice.
let car = try! store.add(summary: "The car repair is stuck on a seized bolt", kind: "open_loop",
                         importance: 3,
                         followUp: .init(question: "Any movement on that seized bolt?", dueAt: nil),
                         now: now.addingTimeInterval(3 * day))
assert(try! store.nextOpening(now: now.addingTimeInterval(3 * day))?.id == camping.id)
assert(try! store.nextOpening(now: now.addingTimeInterval(4 * day))?.id == camping.id)
try! store.resolve(id: camping.id, now: now.addingTimeInterval(4 * day))
assert(try! store.nextOpening(now: now.addingTimeInterval(5 * day))?.id == car.id)

// Asking is a durable state transition and imposes a cooldown. Without this,
// every relaunch would repeat the same opening.
try! store.markAsked(id: car.id, now: now.addingTimeInterval(5 * day))
assert(try! store.nextOpening(now: now.addingTimeInterval(6 * day)) == nil)
let asked = try! store.item(id: car.id)!
assert(asked.followUp?.state == "asked" && asked.followUp?.askCount == 1)
assert(asked.lastUsedAt == now.addingTimeInterval(5 * day))
assert(try! store.nextOpening(now: now.addingTimeInterval(8 * day))?.id == car.id)

// Resolve is terminal until deliberately reopened. Snooze has its own clock.
try! store.resolve(id: car.id, now: now.addingTimeInterval(8 * day))
assert(try! store.nextOpening(now: now.addingTimeInterval(100 * day)) == nil)
try! store.reopen(id: car.id, askNow: true, now: now.addingTimeInterval(100 * day))
assert(try! store.nextOpening(now: now.addingTimeInterval(100 * day))?.id == car.id)
try! store.snooze(id: car.id, days: 4, now: now.addingTimeInterval(100 * day))
assert(try! store.nextOpening(now: now.addingTimeInterval(103 * day)) == nil)
assert(try! store.nextOpening(now: now.addingTimeInterval(104 * day))?.id == car.id)

// Pending/sensitive candidates are visible for review but cannot speak first.
let pending = try! store.add(summary: "A private matter", importance: 5, status: "pending",
                             followUp: .init(question: "This must not be asked yet", dueAt: now),
                             now: now)
assert(pending.status == "pending" && pending.followUp == nil)
assert(try! store.list(status: "pending").map(\.id) == [pending.id])
do {
    try store.addFollowUp(id: pending.id, question: "Not before review", dueAt: now)
    assert(false, "pending candidate scheduled a follow-up")
} catch {}
_ = try! store.add(summary: "A private matter", followUp: .init(question: "Still not reviewed", dueAt: now))
assert(try! store.item(id: pending.id)?.followUp == nil)
try! store.activate(id: pending.id)
assert(try! store.item(id: pending.id)?.status == "active")
try! store.addFollowUp(id: pending.id, question: "Approved follow-up", dueAt: now)
assert(try! store.item(id: pending.id)?.followUp?.question == "Approved follow-up")

// Exact normalized duplicates reinforce the original row instead of creating a
// new follow-up queue entry every time a conversation mentions the same thing.
let originalCount = try! store.list().count
let duplicate = try! store.add(summary: "Charles enjoys death metal!", kind: "preference",
                               sourceExcerpt: "I still love death metal", now: now.addingTimeInterval(day))
assert(duplicate.id == preference.id)
assert(try! store.list().count == originalCount)
assert(try! store.item(id: preference.id)?.sourceExcerpt == "I still love death metal")
assert(try! store.item(id: preference.id)?.importance == 4)
assert(try! store.item(id: preference.id)?.topics == ["music"])

// Editing, history and export are real persisted behavior, not UI decoration.
try! store.updateSummary(id: preference.id, summary: "Charles finds joy in death metal")
assert(try! store.item(id: preference.id)?.summary == "Charles finds joy in death metal")
assert(try! store.events(memoryID: car.id).map(\.event).contains("snoozed"))
let exported = try! store.exportData()
let exportObject = try! JSONSerialization.jsonObject(with: exported) as! [String: Any]
assert(exportObject["format"] as? String == "vera-memory-v1")
assert((exportObject["memories"] as? [Any])?.count == originalCount)

// Reopening the same file proves the state is on disk, not just in this object.
let reopened = try! MemoryStore(url: dbURL)
assert(try! reopened.item(id: car.id)?.followUp?.state == "snoozed")
assert(try! reopened.list().count == originalCount)
try! reopened.delete(id: pending.id)
assert(try! reopened.item(id: pending.id) == nil)

// The native engine accepts only the proxy's validated candidate shape. An
// explicit remember bypasses the model; a sensitive candidate remains pending
// and has no follow-up even if the model supplied one.
let engine = MemoryEngine(store: reopened, extractURL: URL(string: "http://127.0.0.1:1/api/memory/extract")!)
let explicit = engine.rememberExplicit("Remember that Trees of Grace is my fantasy project")
assert(explicit?.summary == "Trees of Grace is my fantasy project")
assert(try! reopened.list().contains { $0.id == explicit?.id && $0.followUp == nil })
let candidateJSON = """
{"memories":[
  {"summary":"Charles has a gallery opening","kind":"event","importance":5,"confidence":0.95,
   "topics":["art"],"follow_up":{"question":"How was the gallery opening?","due_at":"2027-01-15T09:00:00-06:00"}},
  {"summary":"A sensitive health concern","kind":"note","confidence":0.95,"sensitive":true,
   "follow_up":{"question":"This must stay pending","due_at":"2027-01-15T09:00:00-06:00"}},
  {"summary":"Too uncertain to store","kind":"note","confidence":0.2}
]}
"""
let decoded = try! JSONDecoder().decode(MemoryEngine.ExtractionResponse.self, from: Data(candidateJSON.utf8))
engine.apply(decoded.memories, source: "source exchange")
let gallery = try! reopened.list().first { $0.summary == "Charles has a gallery opening" }
assert(gallery?.followUp?.question == "How was the gallery opening?")
assert(gallery?.followUp?.dueAt != nil)
let sensitive = try! reopened.list().first { $0.summary == "A sensitive health concern" }
assert(sensitive?.status == "pending" && sensitive?.followUp == nil)
assert(try! reopened.list().contains { $0.summary == "Too uncertain to store" } == false)
assert(MemoryEngine.cleanedPhrase("  Yes sir! How was it?  ", fallback: "canonical") == "Yes sir! How was it?")
assert(MemoryEngine.cleanedPhrase("   ", fallback: "canonical") == "canonical")
assert(MemoryEngine.cleanedPhrase(String(repeating: "x", count: 1001), fallback: "canonical") == "canonical")

try? FileManager.default.removeItem(at: directory)
print("ok — native memory store, extraction review, follow-up states, ranking, persistence, export")
