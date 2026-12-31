import Foundation

/// File-backed Spotify OAuth tokens. Avoids the macOS Keychain password prompt
/// that appears when a rebuilt ad-hoc signature no longer matches the old ACL.
enum SpotifyTokenFile {
    static let directoryName = "VeraCity"
    static let fileName = "spotify_tokens.json"

    static func directory(base: URL? = nil) -> URL {
        let root = base ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                    in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support")
        return root.appendingPathComponent(directoryName, isDirectory: true)
    }

    static func fileURL(base: URL? = nil) -> URL {
        directory(base: base).appendingPathComponent(fileName)
    }

    static func load(base: URL? = nil) -> String? {
        let url = fileURL(base: base)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    @discardableResult
    static func save(_ json: String, base: URL? = nil) -> Bool {
        let dir = directory(base: base)
        let url = fileURL(base: base)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try json.data(using: .utf8)?.write(to: url, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    static func permissions(of url: URL) -> Int? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.posixPermissions] as? NSNumber)?.intValue
    }

    /// Prefer the private file. If it is missing, migrate a Keychain payload
    /// once and keep using the file afterwards.
    static func loadOrMigrate(keychainJSON: String, base: URL? = nil) -> String? {
        if let existing = load(base: base) { return existing }
        let trimmed = keychainJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        _ = save(trimmed, base: base)
        return trimmed
    }
}
