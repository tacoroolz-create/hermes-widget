import Foundation

// Offline checks for image catalog/response parsing and durable spend accounting.
// Compile with GenerationLedger.swift, OpenRouterImages.swift and Keychain.swift.
// No URLSession request is started and no real Application Support file is used.

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}

func decimal(_ value: String) -> Decimal {
    Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))!
}

let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("vera-generation-test-\(UUID().uuidString)", isDirectory: true)
defer { try? FileManager.default.removeItem(at: root) }

// MARK: - Model filtering and prices

let catalog = #"""
{"data":[
  {"id":"vendor/zeta","name":"Zeta","architecture":{"output_modalities":["text","image"]},"pricing":{"image":"0.0250"}},
  {"id":"vendor/alpha","name":"alpha","architecture":{"modality":"text->image"},"pricing":{"image":"0.04"}},
  {"id":"vendor/beta","name":"Beta","architecture":"image","pricing":{"image":"not-a-price"}},
  {"id":"vendor/chat","name":"Chat","architecture":{"modality":"text->text","output_modalities":["text"]},"pricing":{"image":"99"}},
  {"id":"vendor/numeric","name":"Numeric","architecture":{"output_modalities":["IMAGE"]},"pricing":{"image":0.005}},
  {"id":"openrouter/auto","name":"Auto","architecture":{"output_modalities":["image"]}},
  {"id":"vendor/broken","name":"Broken","architecture":42},
  {"name":"Missing ID","architecture":"image"}
]}
"""#
let models = try! OpenRouterImages.parseModels(Data(catalog.utf8))
expect(models.map(\.id) == ["vendor/alpha", "vendor/beta", "vendor/numeric", "vendor/zeta"],
       "image model filtering or name sorting failed: \(models.map(\.id))")
expect(models[0].imageTokenPrice == decimal("0.04"), "decimal string price was not decoded")
expect(models[1].imageTokenPrice == nil, "invalid price should be absent")
expect(models[2].imageTokenPrice == decimal("0.005"), "numeric price compatibility failed")
expect(models[3].imageTokenPrice == decimal("0.025"), "trailing-zero decimal changed value")

let fallbackName = #"""
{"data":[{"id":"vendor/fallback","name":"","architecture":"image"}]}
"""#
expect(try! OpenRouterImages.parseModels(Data(fallbackName.utf8)).first?.name == "vendor/fallback",
       "blank model names should fall back to the id")

let envFixture = """
# existing Hermes configuration
OTHER_KEY=not-the-one
export OPENROUTER_API_KEY="test-openrouter-key"
"""
expect(OpenRouterImages.environmentKey(named: "OPENROUTER_API_KEY", in: envFixture)
       == "test-openrouter-key", "Hermes .env key import parser failed")
expect(OpenRouterImages.environmentKey(named: "MISSING", in: envFixture) == nil,
       "missing environment key should stay absent")

// MARK: - Image responses, actual cost and safe local output

let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x01, 0x02, 0x03])
let base64 = png.base64EncodedString()
let inlineResponse = #"{"data":[{"b64_json":""# + base64 + #""}],"usage":{"cost":"0.0123"}}"#
let inline = try! OpenRouterImages.parseImageResponse(Data(inlineResponse.utf8))
expect(inline.source == .data(png), "base64 image did not round-trip")
expect(inline.actualCost == decimal("0.0123"), "usage.cost was not decoded")

let linkedResponse = #"{"data":[{"url":"https://cdn.example.com/generated/image.png"}],"usage":{"cost":0.02}}"#
let linked = try! OpenRouterImages.parseImageResponse(Data(linkedResponse.utf8))
expect(linked.source == .url(URL(string: "https://cdn.example.com/generated/image.png")!),
       "HTTPS image URL was not decoded")
expect(linked.actualCost == decimal("0.02"), "numeric usage.cost compatibility failed")

let insecureResponse = #"{"data":[{"url":"http://example.com/image.png"}]}"#
do {
    _ = try OpenRouterImages.parseImageResponse(Data(insecureResponse.utf8))
    fatalError("HTTP image URL should be rejected")
} catch OpenRouterImages.Error.insecureImageURL {}

let emptyResponse = #"{"data":[]}"#
do {
    _ = try OpenRouterImages.parseImageResponse(Data(emptyResponse.utf8))
    fatalError("missing image should be rejected")
} catch OpenRouterImages.Error.invalidResponse {}

let imagesDirectory = root.appendingPathComponent("images", isDirectory: true)
let savedPNG = try! OpenRouterImages.saveImage(png, to: imagesDirectory)
expect(savedPNG.pathExtension == "png", "PNG signature should choose .png")
expect(try! Data(contentsOf: savedPNG) == png, "saved PNG bytes changed")
let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 0x00])
let savedJPEG = try! OpenRouterImages.saveImage(jpeg, to: imagesDirectory)
expect(savedJPEG.pathExtension == "jpg", "JPEG signature should choose .jpg")
do {
    _ = try OpenRouterImages.saveImage(Data("not an image".utf8), to: imagesDirectory)
    fatalError("unknown image bytes should be rejected")
} catch OpenRouterImages.Error.unsupportedImage {}

let seedream = OpenRouterImages.generationBody(model: "bytedance/seedream-4", prompt: "a fox")
expect(seedream["model"] as? String == "bytedance/seedream-4", "model missing from request")
expect(seedream["prompt"] as? String == "a fox", "prompt missing from request")
expect(seedream["n"] as? Int == 1, "generation must request one image")
expect(seedream["size"] as? String == "1920x1920", "Seedream size default missing")
expect(seedream["quality"] as? String == "high", "Seedream quality default missing")
let minimal = OpenRouterImages.generationBody(model: "vendor/other", prompt: "a fox")
expect(minimal["size"] == nil && minimal["quality"] == nil,
       "non-Seedream request should remain minimal")

// MARK: - Ledger reservations, cap, completion/failure and months

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(secondsFromGMT: 0)!
let formatter = ISO8601DateFormatter()
var now = formatter.date(from: "2027-01-15T12:00:00Z")!
let ledgerURL = root.appendingPathComponent("support/ledger.json")
let ledger = try! GenerationLedger(url: ledgerURL, now: { now }, calendar: calendar)
expect(ledger.spentThisMonth == 0, "new ledger should be empty")

let first = ledger.reserve(kind: "image", model: "vendor/zeta", prompt: "first",
                           estimatedCost: decimal("4"), cap: decimal("10"))!
expect(ledger.spentThisMonth == decimal("4"), "pending reservation must count immediately")
expect(ledger.reserve(kind: "image", model: "vendor/zeta", prompt: "too expensive",
                      estimatedCost: decimal("7"), cap: decimal("10")) == nil,
       "reservation above monthly cap should be denied")
let failed = ledger.reserve(kind: "image", model: "vendor/zeta", prompt: "will fail",
                            estimatedCost: decimal("6"), cap: decimal("10"))!
expect(ledger.spentThisMonth == decimal("10"), "cap should allow an exact match")
expect(ledger.fail(id: failed.id), "pending reservation should fail successfully")
expect(ledger.spentThisMonth == decimal("4"), "failed generation must count zero")
expect(!ledger.fail(id: failed.id), "failed entries are terminal")

expect(ledger.complete(id: first.id, actualCost: decimal("2.50"), filePath: "/tmp/first.png"),
       "pending reservation should complete")
expect(ledger.spentThisMonth == decimal("2.50"), "actual cost should replace reservation")
expect(!ledger.complete(id: first.id), "completed entries are terminal")
let fallback = ledger.reserve(kind: "image", model: "vendor/zeta", prompt: "no usage",
                              estimatedCost: decimal("2"), cap: decimal("10"))!
expect(ledger.complete(id: fallback.id, actualCost: nil, filePath: nil), "completion without cost failed")
expect(ledger.spentThisMonth == decimal("4.50"), "missing actual cost should retain estimate")

let fileMode = try! FileManager.default.attributesOfItem(atPath: ledgerURL.path)[.posixPermissions] as! Int
let parentMode = try! FileManager.default.attributesOfItem(atPath: ledgerURL.deletingLastPathComponent().path)[.posixPermissions] as! Int
expect(fileMode == 0o600, "ledger file permissions were \(String(fileMode, radix: 8)), expected 600")
expect(parentMode == 0o700, "ledger parent permissions were \(String(parentMode, radix: 8)), expected 700")
let persisted = try! JSONSerialization.jsonObject(with: Data(contentsOf: ledgerURL)) as! [[String: Any]]
expect(persisted.count == 3, "denied reservations must not be persisted")
expect(persisted.contains { $0["status"] as? String == "pending" } == false,
       "test setup should leave no pending entries")
expect(persisted.contains { $0["status"] as? String == "failed" }, "failed state should persist")
expect(persisted.contains { $0["filePath"] as? String == "/tmp/first.png" }, "completed file path should persist")

let reopened = try! GenerationLedger(url: ledgerURL, now: { now }, calendar: calendar)
expect(reopened.spentThisMonth == decimal("4.50"), "reopened ledger total differs")
expect(reopened.reserve(kind: "image", model: "vendor/zeta", prompt: "still capped",
                        estimatedCost: decimal("5.51"), cap: decimal("10")) == nil,
       "persisted completed spend must constrain later reservations")
let pending = reopened.reserve(kind: "image", model: "vendor/zeta", prompt: "pending after restart",
                               estimatedCost: decimal("5.50"), cap: decimal("10"))!
let reopenedAgain = try! GenerationLedger(url: ledgerURL, now: { now }, calendar: calendar)
expect(reopenedAgain.spentThisMonth == decimal("10"), "pending reservation did not survive restart")
expect(reopenedAgain.reserve(kind: "image", model: "vendor/zeta", prompt: "over cap",
                             estimatedCost: decimal("0.01"), cap: decimal("10")) == nil,
       "persisted pending reservation must constrain cap")
expect(reopenedAgain.fail(id: pending.id), "reloaded pending reservation should be actionable")

now = formatter.date(from: "2027-02-01T00:00:00Z")!
expect(reopenedAgain.spentThisMonth == 0, "January entries leaked into February")
_ = reopenedAgain.reserve(kind: "image", model: "vendor/zeta", prompt: "February",
                          estimatedCost: decimal("3"), cap: decimal("3"))
expect(reopenedAgain.spentThisMonth == decimal("3"), "February reservation was not counted")
now = formatter.date(from: "2027-01-31T23:59:59Z")!
expect(reopenedAgain.spentThisMonth == decimal("4.50"), "February entry leaked into January")

print("ok — generation model filters, response parsing, image saving, request defaults, ledger cap/month/persistence")
