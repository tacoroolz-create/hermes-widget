import Foundation
import SQLite3

/// Vera's own durable memory, independent of chat history and Hermes profiles.
///
/// Selection lives here rather than in a prompt. A follow-up becomes eligible
/// because its due date arrived or its undated open loop aged past two days;
/// asking it creates a three-day cooldown. The model can suggest memories and
/// questions, but cannot make an unresolved item eligible by chance.
final class MemoryStore {
    struct FollowUpDraft: Equatable {
        var question: String
        var dueAt: Date?
    }

    struct FollowUp: Codable, Equatable {
        var question: String
        var dueAt: Date?
        var state: String
        var lastAskedAt: Date?
        var askCount: Int
        var cooldownUntil: Date?
        var snoozeUntil: Date?
        var createdAt: Date
    }

    struct Item: Codable, Equatable {
        var id: String
        var summary: String
        var kind: String
        var sourceExcerpt: String
        var topics: [String]
        var importance: Int
        var confidence: Double
        var status: String
        var createdAt: Date
        var lastMentionedAt: Date
        var lastUsedAt: Date?
        var followUp: FollowUp?
    }

    struct Event: Codable, Equatable {
        var memoryID: String
        var event: String
        var detail: String
        var createdAt: Date
    }

    struct Error: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Hermes/Memory/vera_memory.db")
    }

    let url: URL
    private var db: OpaquePointer?

    init(url: URL = MemoryStore.defaultURL) throws {
        self.url = url
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else {
            let message = Self.lastError(db)
            sqlite3_close(db)
            throw Error(message: "Could not open Vera's memory: \(message)")
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try exec("""
            PRAGMA journal_mode=WAL;
            PRAGMA foreign_keys=ON;
            CREATE TABLE IF NOT EXISTS memories (
                id TEXT PRIMARY KEY,
                summary TEXT NOT NULL,
                kind TEXT NOT NULL,
                source_excerpt TEXT NOT NULL DEFAULT '',
                topics TEXT NOT NULL DEFAULT '[]',
                importance INTEGER NOT NULL DEFAULT 3,
                confidence REAL NOT NULL DEFAULT 1,
                status TEXT NOT NULL DEFAULT 'active',
                dedupe_key TEXT NOT NULL,
                created_at REAL NOT NULL,
                last_mentioned_at REAL NOT NULL,
                last_used_at REAL
            );
            CREATE UNIQUE INDEX IF NOT EXISTS memories_dedupe_live
                ON memories(dedupe_key) WHERE status IN ('active', 'pending');
            CREATE TABLE IF NOT EXISTS followups (
                memory_id TEXT PRIMARY KEY REFERENCES memories(id) ON DELETE CASCADE,
                question TEXT NOT NULL,
                due_at REAL,
                state TEXT NOT NULL DEFAULT 'open',
                last_asked_at REAL,
                ask_count INTEGER NOT NULL DEFAULT 0,
                cooldown_until REAL,
                snooze_until REAL,
                created_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS memory_events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                memory_id TEXT REFERENCES memories(id) ON DELETE CASCADE,
                event TEXT NOT NULL,
                detail TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL
            );
            PRAGMA user_version=1;
            """)
    }

    deinit { sqlite3_close(db) }

    // MARK: - Writing

    @discardableResult
    func add(summary rawSummary: String, kind: String = "note", sourceExcerpt: String = "",
             topics: [String] = [], importance: Int = 3, confidence: Double = 1,
             status: String = "active", followUp: FollowUpDraft? = nil,
             now: Date = Date()) throws -> Item {
        let summary = rawSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { throw Error(message: "A memory needs some text.") }
        let cleanKind = Self.kind(kind)
        let key = Self.dedupeKey(summary: summary, kind: cleanKind)
        if let existing = try first(where: "dedupe_key = ? AND status IN ('active', 'pending')",
                                    values: [key]) {
            let mergedTopics = topics.isEmpty ? existing.topics : topics
            let mergedSource = sourceExcerpt.isEmpty ? existing.sourceExcerpt : String(sourceExcerpt.prefix(2000))
            try run("UPDATE memories SET last_mentioned_at=?, source_excerpt=?, topics=?, importance=?, confidence=? WHERE id=?",
                    [now, mergedSource, Self.encodeTopics(mergedTopics),
                     max(existing.importance, min(max(importance, 1), 5)),
                     max(existing.confidence, min(max(confidence, 0), 1)), existing.id])
            if existing.status == "active", existing.followUp == nil, let followUp {
                try insertFollowUp(memoryID: existing.id, draft: followUp, now: now)
            }
            try record(existing.id, "mentioned", summary, now)
            return try item(id: existing.id)!
        }

        let id = UUID().uuidString
        let encodedTopics = Self.encodeTopics(topics)
        do {
            try exec("BEGIN IMMEDIATE")
            try run("""
                INSERT INTO memories
                    (id, summary, kind, source_excerpt, topics, importance, confidence,
                     status, dedupe_key, created_at, last_mentioned_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [id, String(summary.prefix(1000)), cleanKind, String(sourceExcerpt.prefix(2000)),
                      encodedTopics, min(max(importance, 1), 5), min(max(confidence, 0), 1),
                      status == "pending" ? "pending" : "active", key, now, now])
            if status != "pending", let followUp {
                try insertFollowUp(memoryID: id, draft: followUp, now: now)
            }
            try record(id, "created", status, now)
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
        return try item(id: id)!
    }

    func updateSummary(id: String, summary: String) throws {
        let clean = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw Error(message: "A memory cannot be empty.") }
        guard let old = try item(id: id) else { return }
        try run("UPDATE memories SET summary=?, dedupe_key=? WHERE id=?",
                [String(clean.prefix(1000)), Self.dedupeKey(summary: clean, kind: old.kind), id])
        try record(id, "edited", old.summary, Date())
    }

    func activate(id: String) throws {
        try run("UPDATE memories SET status='active' WHERE id=?", [id])
        try record(id, "approved", "", Date())
    }

    func resolve(id: String, now: Date = Date()) throws {
        try run("UPDATE followups SET state='resolved', cooldown_until=NULL, snooze_until=NULL WHERE memory_id=?", [id])
        try record(id, "resolved", "", now)
    }

    func snooze(id: String, days: Int = 3, now: Date = Date()) throws {
        let until = now.addingTimeInterval(TimeInterval(max(days, 1)) * 86400)
        try run("UPDATE followups SET state='snoozed', snooze_until=?, cooldown_until=? WHERE memory_id=?",
                [until, until, id])
        try record(id, "snoozed", ISO8601DateFormatter().string(from: until), now)
    }

    /// Make an open loop explicitly eligible now. This is the Memory window's
    /// "Ask next start" action, not a random prompt injection.
    func reopen(id: String, askNow: Bool = false, now: Date = Date()) throws {
        if askNow {
            try run("""
                UPDATE followups SET state='open', due_at=?, cooldown_until=NULL,
                    snooze_until=NULL WHERE memory_id=?
                """, [now, id])
        } else {
            try run("""
                UPDATE followups SET state='open', cooldown_until=NULL,
                    snooze_until=NULL WHERE memory_id=?
                """, [id])
        }
        try record(id, "reopened", askNow ? "due now" : "", now)
    }

    func delete(id: String) throws {
        try run("DELETE FROM memories WHERE id=?", [id])
    }

    /// Attach a deliberate follow-up to an existing approved memory. This also
    /// gives an approved pending candidate a way to regain a useful check-in
    /// without ever allowing the unreviewed candidate to schedule itself.
    func addFollowUp(id: String, question: String, dueAt: Date? = nil,
                     now: Date = Date()) throws {
        guard let existing = try item(id: id), existing.status == "active" else {
            throw Error(message: "Approve the memory before adding a follow-up.")
        }
        guard existing.followUp == nil else {
            throw Error(message: "This memory already has a follow-up.")
        }
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Error(message: "A follow-up needs a question.")
        }
        try insertFollowUp(memoryID: id, draft: .init(question: question, dueAt: dueAt), now: now)
        try record(id, "follow_up_added", question, now)
    }

    // MARK: - Opening selection

    /// The single most deserving opening, or nil when a normal greeting is the
    /// correct behavior. Dated items outrank undated ones; ties are stable.
    func nextOpening(now: Date = Date()) throws -> Item? {
        let eligible = try list(status: "active").filter { item in
            guard let f = item.followUp, !f.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  f.state != "resolved" else { return false }
            if let until = f.cooldownUntil, until > now { return false }
            if let until = f.snoozeUntil, until > now { return false }
            if let due = f.dueAt { return due <= now }
            // Undated open loops are real follow-ups too, but never interrupt
            // the very next launch. Two days gives the original conversation
            // room to be finished before Vera revisits it.
            return now >= f.createdAt.addingTimeInterval(2 * 86400)
        }
        return eligible.sorted { a, b in
            let sa = Self.openingScore(a, now: now)
            let sb = Self.openingScore(b, now: now)
            if sa != sb { return sa > sb }
            let ad = a.followUp?.dueAt ?? a.followUp?.createdAt ?? a.createdAt
            let bd = b.followUp?.dueAt ?? b.followUp?.createdAt ?? b.createdAt
            if ad != bd { return ad < bd }
            return a.id < b.id
        }.first
    }

    /// Persist the ask before delivering it. If WebKit is suspended or the app
    /// quits mid-greeting, relaunching must not ask the same thing in a loop.
    func markAsked(id: String, now: Date = Date(), cooldownDays: Int = 3) throws {
        let until = now.addingTimeInterval(TimeInterval(max(cooldownDays, 1)) * 86400)
        do {
            try exec("BEGIN IMMEDIATE")
            try run("""
                UPDATE followups SET state='asked', last_asked_at=?, ask_count=ask_count+1,
                    cooldown_until=?, snooze_until=NULL WHERE memory_id=?
                """, [now, until, id])
            try run("UPDATE memories SET last_used_at=? WHERE id=?", [now, id])
            try record(id, "asked", "", now)
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    // MARK: - Reading and export

    func item(id: String) throws -> Item? {
        try first(where: "m.id = ?", values: [id])
    }

    func list(status: String? = nil) throws -> [Item] {
        var sql = Self.select
        var values: [Any?] = []
        if let status {
            sql += " WHERE m.status = ?"
            values.append(status)
        }
        sql += """
             ORDER BY CASE m.status WHEN 'pending' THEN 0 WHEN 'active' THEN 1 ELSE 2 END,
                      m.last_mentioned_at DESC, m.id
            """
        let statement = try prepare(sql, values: values)
        defer { sqlite3_finalize(statement) }
        var out: [Item] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            out.append(try decodeItem(statement))
        }
        return out
    }

    func events(memoryID: String? = nil) throws -> [Event] {
        var sql = "SELECT memory_id, event, detail, created_at FROM memory_events"
        var values: [Any?] = []
        if let memoryID {
            sql += " WHERE memory_id = ?"
            values.append(memoryID)
        }
        sql += " ORDER BY id"
        let statement = try prepare(sql, values: values)
        defer { sqlite3_finalize(statement) }
        var out: [Event] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            out.append(Event(memoryID: Self.text(statement, 0) ?? "",
                             event: Self.text(statement, 1) ?? "",
                             detail: Self.text(statement, 2) ?? "",
                             createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))))
        }
        return out
    }

    func exportData() throws -> Data {
        struct Backup: Codable {
            var format: String
            var exportedAt: Date
            var memories: [Item]
            var events: [Event]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Backup(format: "vera-memory-v1", exportedAt: Date(),
                                        memories: try list(), events: try events()))
    }

    // MARK: - Scoring and normalization

    private static func openingScore(_ item: Item, now: Date) -> Double {
        guard let f = item.followUp else { return 0 }
        let importance = Double(item.importance)
        if let due = f.dueAt {
            let overdueDays = max(0, now.timeIntervalSince(due) / 86400)
            // Explicit dates dominate every undated item, even an important one.
            return 100_000 + min(overdueDays, 365) * 100 + importance * 10
                + (f.state == "asked" ? 500 : 0)
        }
        let ageDays = max(0, now.timeIntervalSince(f.createdAt) / 86400)
        return importance * 100 + min(ageDays, 365) + (f.state == "asked" ? 50 : 0)
    }

    private static func kind(_ raw: String) -> String {
        let value = raw.lowercased()
        return ["preference", "event", "project", "open_loop", "note"].contains(value)
            ? value : "note"
    }

    private static func dedupeKey(summary: String, kind: String) -> String {
        let words = summary.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
        return kind + ":" + words
    }

    private static func encodeTopics(_ topics: [String]) -> String {
        let clean = Array(topics.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.prefix(8))
        return String(data: (try? JSONEncoder().encode(clean)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
    }

    // MARK: - SQLite plumbing

    private static let select = """
        SELECT m.id, m.summary, m.kind, m.source_excerpt, m.topics, m.importance,
               m.confidence, m.status, m.created_at, m.last_mentioned_at, m.last_used_at,
               f.question, f.due_at, f.state, f.last_asked_at, f.ask_count,
               f.cooldown_until, f.snooze_until, f.created_at
        FROM memories m LEFT JOIN followups f ON f.memory_id = m.id
        """

    private func first(where clause: String, values: [Any?]) throws -> Item? {
        let statement = try prepare(Self.select + " WHERE " + clause + " LIMIT 1", values: values)
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? try decodeItem(statement) : nil
    }

    private func decodeItem(_ statement: OpaquePointer) throws -> Item {
        let topicsData = (Self.text(statement, 4) ?? "[]").data(using: .utf8) ?? Data("[]".utf8)
        let topics = (try? JSONDecoder().decode([String].self, from: topicsData)) ?? []
        let followUp: FollowUp?
        if let question = Self.text(statement, 11) {
            followUp = FollowUp(question: question,
                                dueAt: Self.date(statement, 12),
                                state: Self.text(statement, 13) ?? "open",
                                lastAskedAt: Self.date(statement, 14),
                                askCount: Int(sqlite3_column_int(statement, 15)),
                                cooldownUntil: Self.date(statement, 16),
                                snoozeUntil: Self.date(statement, 17),
                                createdAt: Self.date(statement, 18) ?? Date(timeIntervalSince1970: 0))
        } else {
            followUp = nil
        }
        return Item(id: Self.text(statement, 0) ?? "",
                    summary: Self.text(statement, 1) ?? "",
                    kind: Self.text(statement, 2) ?? "note",
                    sourceExcerpt: Self.text(statement, 3) ?? "",
                    topics: topics,
                    importance: Int(sqlite3_column_int(statement, 5)),
                    confidence: sqlite3_column_double(statement, 6),
                    status: Self.text(statement, 7) ?? "active",
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 8)),
                    lastMentionedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 9)),
                    lastUsedAt: Self.date(statement, 10), followUp: followUp)
    }

    private func insertFollowUp(memoryID: String, draft: FollowUpDraft, now: Date) throws {
        let question = draft.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        try run("""
            INSERT INTO followups (memory_id, question, due_at, state, created_at)
            VALUES (?, ?, ?, 'open', ?)
            """, [memoryID, String(question.prefix(1000)), draft.dueAt, now])
    }

    private func record(_ id: String, _ event: String, _ detail: String, _ date: Date) throws {
        try run("INSERT INTO memory_events (memory_id, event, detail, created_at) VALUES (?, ?, ?, ?)",
                [id, event, String(detail.prefix(2000)), date])
    }

    private func run(_ sql: String, _ values: [Any?] = []) throws {
        let statement = try prepare(sql, values: values)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw Error(message: "Memory write failed: \(Self.lastError(db))")
        }
    }

    private func prepare(_ sql: String, values: [Any?] = []) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Error(message: "Memory query failed: \(Self.lastError(db))")
        }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case nil:
                result = sqlite3_bind_null(statement, index)
            case let text as String:
                result = sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case let date as Date:
                result = sqlite3_bind_double(statement, index, date.timeIntervalSince1970)
            case let number as Int:
                result = sqlite3_bind_int(statement, index, Int32(number))
            case let number as Double:
                result = sqlite3_bind_double(statement, index, number)
            default:
                sqlite3_finalize(statement)
                throw Error(message: "Unsupported memory value: \(String(describing: value))")
            }
            guard result == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw Error(message: "Memory binding failed: \(Self.lastError(db))")
            }
        }
        return statement
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw Error(message: "Memory database failed: \(Self.lastError(db))")
        }
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL,
              let raw = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: raw)
    }

    private static func date(_ statement: OpaquePointer, _ column: Int32) -> Date? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(statement, column))
    }

    private static func lastError(_ db: OpaquePointer?) -> String {
        guard let message = sqlite3_errmsg(db) else { return "unknown SQLite error" }
        return String(cString: message)
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
