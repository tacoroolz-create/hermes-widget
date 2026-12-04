import Foundation

/// Coordinates native memory with the active Swift app's bundled proxy.
///
/// The proxy performs one stateless model call and returns structured candidates.
/// Nothing is remembered there: this object validates the candidates and writes
/// them to the native SQLite store. Network and extraction failures only skip
/// automatic capture; explicit memories and follow-ups continue to work.
final class MemoryEngine {
    let store: MemoryStore
    var onChange: (() -> Void)?
    /// Optional structured visual proposal returned by the same sidecar call.
    /// Native GenerationController owns frequency, budget, and final eligibility.
    var onImageProposal: ((ImageProposal) -> Void)?
    var allowsImageProposals = false
    /// One extra model call per completed reply is a real cost, so it gets a
    /// visible native toggle. Explicit and manual memories never use it.
    var automaticCaptureEnabled = UserDefaults.standard.object(forKey: "memory.automaticCapture") == nil
        ? true : UserDefaults.standard.bool(forKey: "memory.automaticCapture") {
        didSet { UserDefaults.standard.set(automaticCaptureEnabled, forKey: "memory.automaticCapture") }
    }

    private let extractURL: URL
    private var phraseURL: URL {
        extractURL.deletingLastPathComponent().appendingPathComponent("phrase")
    }
    private var explicitTurns: Set<String> = []

    init(store: MemoryStore, extractURL: URL) {
        self.store = store
        self.extractURL = extractURL
    }

    /// "Remember ..." is an instruction, not a model classification problem.
    /// Returns the saved row so the host can acknowledge exactly what persisted.
    @discardableResult
    func rememberExplicit(_ text: String) -> MemoryStore.Item? {
        guard let content = Self.explicitContent(text) else { return nil }
        do {
            let item = try store.add(summary: content, kind: "note", sourceExcerpt: text,
                                     importance: 4, confidence: 1)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") {
                explicitTurns.insert(Self.turnKey(text))
            }
            DispatchQueue.main.async { [weak self] in self?.onChange?() }
            return item
        } catch {
            NSLog("explicit memory failed: %@", error.localizedDescription)
            return nil
        }
    }

    /// Capture a completed exchange. The assistant text supplies context for
    /// resolving "that"/"it", but the extraction prompt forbids treating an
    /// assistant's unsupported claims as facts about the user.
    func capture(user: String, assistant: String) {
        let key = Self.turnKey(user)
        if explicitTurns.remove(key) != nil { return }
        guard automaticCaptureEnabled || allowsImageProposals else { return }
        let cleanUser = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAssistant = assistant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty, !cleanAssistant.isEmpty else { return }

        let payload: [String: Any] = [
            "user": String(cleanUser.prefix(8000)),
            "assistant": String(cleanAssistant.prefix(8000)),
            "include_image": allowsImageProposals,
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        var request = URLRequest(url: extractURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            if let error { NSLog("memory extraction unavailable: %@", error.localizedDescription); return }
            guard let self, let data,
                  (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0),
                  let result = try? JSONDecoder().decode(ExtractionResponse.self, from: data)
            else {
                if let data, let text = String(data: data.prefix(500), encoding: .utf8) {
                    NSLog("memory extraction rejected: %@", text)
                }
                return
            }
            DispatchQueue.main.async {
                if self.automaticCaptureEnabled {
                    self.apply(result.memories, source: cleanUser)
                }
                if self.allowsImageProposals, let proposal = result.image,
                   ["generate", "offer"].contains(proposal.lane),
                   !proposal.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.onImageProposal?(proposal)
                }
            }
        }.resume()
    }

    /// Phrase an already-selected opening in the selected character's voice.
    /// The canonical question is both the fallback and the only text persisted;
    /// a model failure can change the delivery style, never lose the follow-up.
    func phrase(item: MemoryStore.Item, character: String, persona: String,
                completion: @escaping (String) -> Void) {
        let canonical = item.followUp?.question ?? ""
        guard !canonical.isEmpty else { completion(""); return }
        let payload: [String: Any] = ["question": canonical, "summary": item.summary,
                                      "character": character, "persona": persona]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            completion(canonical)
            return
        }
        var request = URLRequest(url: phraseURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        func finish(_ text: String) {
            DispatchQueue.main.async { completion(text) }
        }
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                NSLog("memory phrasing unavailable; using canonical question: %@", error.localizedDescription)
                finish(canonical)
                return
            }
            guard let data, (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0),
                  let result = try? JSONDecoder().decode(PhraseResponse.self, from: data)
            else {
                if let data, let text = String(data: data.prefix(300), encoding: .utf8) {
                    NSLog("memory phrasing rejected; using canonical question: %@", text)
                }
                finish(canonical)
                return
            }
            finish(Self.cleanedPhrase(result.text, fallback: canonical))
        }.resume()
    }

    static func cleanedPhrase(_ text: String, fallback: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !clean.isEmpty && clean.count <= 1000 ? clean : fallback
    }

    func nextOpening(now: Date = Date()) -> MemoryStore.Item? {
        do { return try store.nextOpening(now: now) }
        catch { NSLog("memory opening failed: %@", error.localizedDescription); return nil }
    }

    @discardableResult
    func markAsked(_ item: MemoryStore.Item) -> Bool {
        do {
            try store.markAsked(id: item.id)
            onChange?()
            return true
        } catch {
            NSLog("memory ask was not saved: %@", error.localizedDescription)
            return false
        }
    }

    func apply(_ candidates: [Candidate], source: String) {
        var changed = false
        for candidate in candidates {
            let summary = candidate.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            let confidence = min(max(candidate.confidence ?? 0.5, 0), 1)
            guard !summary.isEmpty, confidence >= 0.45 else { continue }
            let pending = candidate.sensitive == true || confidence < 0.70
            let draft: MemoryStore.FollowUpDraft?
            if pending {
                // Pending items are reviewable, but deliberately have no
                // follow-up row and therefore cannot become an opening.
                draft = nil
            } else if let followUp = candidate.followUp,
                      let question = followUp.question?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !question.isEmpty {
                draft = .init(question: String(question.prefix(1000)), dueAt: Self.dueDate(followUp))
            } else {
                draft = nil
            }
            do {
                _ = try store.add(summary: summary, kind: candidate.kind ?? "note",
                                  sourceExcerpt: source, topics: candidate.topics ?? [],
                                  importance: candidate.importance ?? 3, confidence: confidence,
                                  status: pending ? "pending" : "active", followUp: draft)
                changed = true
            } catch {
                NSLog("memory candidate failed: %@", error.localizedDescription)
            }
        }
        if changed { onChange?() }
    }

    private static func explicitContent(_ text: String) -> String? {
        var clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["/remember ", "please remember that ", "please remember ",
                       "remember that ", "remember "] {
            if clean.lowercased().hasPrefix(prefix) {
                clean = String(clean.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return clean.isEmpty ? nil : String(clean.prefix(1000))
            }
        }
        return nil
    }

    private static func turnKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func dueDate(_ candidate: Candidate.FollowUp) -> Date? {
        if let raw = candidate.dueAt {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: raw) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: raw) { return date }
        }
        if let days = candidate.dueInDays {
            return Date().addingTimeInterval(TimeInterval(min(max(days, 0), 3650)) * 86400)
        }
        return nil
    }

    struct PhraseResponse: Decodable {
        var text: String
    }

    struct ExtractionResponse: Decodable {
        var memories: [Candidate]
        var image: ImageProposal?
    }

    struct ImageProposal: Decodable {
        var lane: String
        var prompt: String
        var caption: String
        var reason: String
        var confidence: Double
    }

    struct Candidate: Decodable {
        struct FollowUp: Decodable {
            var question: String?
            var dueAt: String?
            var dueInDays: Double?

            enum CodingKeys: String, CodingKey {
                case question, dueAt = "due_at", dueInDays = "due_in_days"
            }
        }

        var summary: String
        var kind: String?
        var importance: Int?
        var confidence: Double?
        var topics: [String]?
        var sensitive: Bool?
        var followUp: FollowUp?

        enum CodingKeys: String, CodingKey {
            case summary, kind, importance, confidence, topics, sensitive
            case followUp = "follow_up"
        }
    }
}
