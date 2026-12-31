import Foundation

/// File-backed Spotify OAuth credentials. The rebuilt app is ad-hoc signed, so
/// any Keychain read pops a macOS password dialog. Everything Spotify needs
/// lives in this `0600` file instead.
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
        guard let raw = load(base: base),
              let data = raw.data(using: .utf8),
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
