import Foundation

/// Durable monthly accounting for paid generations. Reservations are written
/// before a request starts, so an interrupted request still counts against the cap.
final class GenerationLedger {
    struct Reservation: Equatable {
        let id: UUID
        let estimatedCost: Decimal
    }

    private enum Status: String, Codable {
        case pending, completed, failed
    }

    private struct Entry: Codable {
        var id: UUID
        var kind: String
        var model: String
        var prompt: String
        var estimatedCost: Decimal
        var actualCost: Decimal?
        var filePath: String?
        var status: Status
        var createdAt: Date
    }

    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Hermes/Generation/ledger.json")
    }

    let url: URL
    private let now: () -> Date
    private let calendar: Calendar
    private var entries: [Entry]

    init(url: URL = GenerationLedger.defaultURL,
         now: @escaping () -> Date = Date.init,
         calendar: Calendar = .current) throws {
        self.url = url
        self.now = now
        self.calendar = calendar
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            entries = try decoder.decode([Entry].self, from: data)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } else {
            entries = []
        }
    }

    /// The current calendar month's pending and completed spend. Failed entries
    /// count zero; completed entries prefer the provider's actual cost.
    var spentThisMonth: Decimal {
        let current = now()
        return entries.reduce(into: Decimal.zero) { total, entry in
            guard calendar.isDate(entry.createdAt, equalTo: current, toGranularity: .month),
                  entry.status != .failed
            else { return }
            total += entry.status == .completed
                ? (entry.actualCost ?? entry.estimatedCost)
                : entry.estimatedCost
        }
    }

    /// Returns nil when the reservation would exceed `cap` or cannot be persisted.
    @discardableResult
    func reserve(kind: String, model: String, prompt: String,
                 estimatedCost: Decimal, cap: Decimal) -> Reservation? {
        guard estimatedCost >= 0, cap >= 0,
              spentThisMonth + estimatedCost <= cap
        else { return nil }
        let entry = Entry(id: UUID(), kind: kind, model: model, prompt: prompt,
                          estimatedCost: estimatedCost, actualCost: nil, filePath: nil,
                          status: .pending, createdAt: now())
        entries.append(entry)
        do {
            try persist()
        } catch {
            entries.removeLast()
            return nil
        }
        return Reservation(id: entry.id, estimatedCost: estimatedCost)
    }

    @discardableResult
    func complete(id: UUID, actualCost: Decimal? = nil, filePath: String? = nil) -> Bool {
        update(id: id) { entry in
            entry.status = .completed
            entry.actualCost = actualCost
            entry.filePath = filePath
        }
    }

    @discardableResult
    func fail(id: UUID) -> Bool {
        update(id: id) { entry in
            entry.status = .failed
            entry.actualCost = nil
            entry.filePath = nil
        }
    }

    private func update(id: UUID, _ change: (inout Entry) -> Void) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.status == .pending })
        else { return false }
        let old = entries[index]
        change(&entries[index])
        do {
            try persist()
            return true
        } catch {
            entries[index] = old
            return false
        }
    }

    private func persist() throws {
        let directory = url.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        // Give a new destination restrictive permissions before Foundation's
        // atomic replacement, then reapply them for platforms that replace modes.
        if !manager.fileExists(atPath: url.path) {
            guard manager.createFile(atPath: url.path, contents: nil,
                                     attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(entries).write(to: url, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
