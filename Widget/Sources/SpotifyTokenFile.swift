import Foundation

/// File-backed Spotify OAuth credentials. Everything Spotify needs lives in
/// this `0600` file under Application Support/VeraCity. If an older install
/// stored credentials in the macOS Keychain, `loadOrMigrate` copies them once
/// and never touches Keychain again.
enum SpotifyTokenFile {
    static let directoryName = "VeraCity"
    static let fileName = "spotify_tokens.json"

    struct Record: Equatable {
        var clientID: String
        var accessToken: String
        var refreshToken: String
        var expiresAt: Date?

        var hasClientID: Bool {
            !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        var hasRefreshToken: Bool {
            !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static var attemptedDefaultMigration = false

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

    static func loadRecord(base: URL? = nil) -> Record? {
        guard let raw = load(base: base) else { return nil }
        return parseRecord(from: raw)
    }

    static func parseRecord(from raw: String) -> Record? {
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let expires: Date?
        if let stamp = json["expiresAt"] as? String {
            expires = ISO8601DateFormatter().date(from: stamp)
        } else {
            expires = nil
        }
        return Record(
            clientID: (json["clientID"] as? String) ?? (json["clientId"] as? String) ?? "",
            accessToken: json["accessToken"] as? String ?? "",
            refreshToken: json["refreshToken"] as? String ?? "",
            expiresAt: expires)
    }

    /// Prefer the private file. When either `clientID` or `refreshToken` is
    /// missing from the file, run a one-time migration from Keychain and write
    /// the combined record back to disk so future reads never touch Keychain.
    static func loadOrMigrate(
        clientIDFromKeychain: () -> String,
        tokensJSONFromKeychain: () -> String,
        base: URL? = nil
    ) -> Record? {
        var record = loadRecord(base: base) ?? Record(
            clientID: "", accessToken: "", refreshToken: "", expiresAt: nil)
        if record.hasClientID && record.hasRefreshToken {
            return record
        }
        if base == nil && attemptedDefaultMigration {
            return (record.hasClientID || record.hasRefreshToken) ? record : nil
        }
        if base == nil { attemptedDefaultMigration = true }

        var changed = false
        if !record.hasClientID {
            let migratedID = clientIDFromKeychain().trimmingCharacters(in: .whitespacesAndNewlines)
            if !migratedID.isEmpty {
                record.clientID = migratedID
                changed = true
            }
        }
        if !record.hasRefreshToken {
            let rawTokens = tokensJSONFromKeychain().trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawTokens.isEmpty, let parsed = parseRecord(from: rawTokens) {
                if !record.hasClientID && parsed.hasClientID {
                    record.clientID = parsed.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                }
                if parsed.hasRefreshToken {
                    record.accessToken = parsed.accessToken
                    record.refreshToken = parsed.refreshToken
                    record.expiresAt = parsed.expiresAt
                    changed = true
                }
            }
        }
        if changed {
            _ = saveRecord(record, base: base)
        }
        return (record.hasClientID || record.hasRefreshToken) ? record : nil
    }

    /// Clear OAuth tokens (e.g. after `invalid_grant`) while keeping `clientID`.
    @discardableResult
    static func clearTokens(base: URL? = nil) -> Bool {
        var record = loadRecord(base: base) ?? Record(
            clientID: "", accessToken: "", refreshToken: "", expiresAt: nil)
        record.accessToken = ""
        record.refreshToken = ""
        record.expiresAt = nil
        return saveRecord(record, base: base)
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

    @discardableResult
    static func saveRecord(_ record: Record, base: URL? = nil) -> Bool {
        var json: [String: Any] = [
            "clientID": record.clientID,
            "accessToken": record.accessToken,
            "refreshToken": record.refreshToken,
        ]
        if let expires = record.expiresAt {
            json["expiresAt"] = ISO8601DateFormatter().string(from: expires)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return false }
        return save(text, base: base)
    }

    static func permissions(of url: URL) -> Int? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.posixPermissions] as? NSNumber)?.intValue
    }
}
