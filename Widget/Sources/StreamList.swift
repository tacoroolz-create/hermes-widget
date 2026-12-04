import Foundation

/// Playlist bodies and the headers in front of a stream.
///
/// A station URL from the directory is often a PLS or M3U, not audio.
/// `AVPlayer` sometimes follows those and sometimes sits silent, which is
/// the usual "it didn't connect". Parsing them here is pure text, so the
/// decision can be checked without a player or a network.
enum StreamList {

    /// What a probe should do with one HTTP response.
    enum Finding: Equatable {
        case audio
        case playlist
        case reject
        case inconclusive
    }

    /// What the response is.
    ///
    /// An ICY header or an explicit `audio/*` type wins over the URL. A
    /// `.m3u` address often redirects to the stream itself and the server
    /// says `audio/mpeg`; treating the extension as a playlist would try to
    /// parse audio bytes. The extension decides only when the type is missing
    /// or generic (`application/octet-stream`, `text/plain`). Playlist types
    /// such as `audio/x-mpegurl` and `audio/x-scpls` are still playlists.
    static func classify(status: Int, contentType: String?, icy: Bool,
                         url: URL, body: Data) -> Finding {
        if status >= 400 { return .reject }
        if icy { return .audio }
        let type = mediaType(contentType)
        if isPlaylistType(type) { return .playlist }
        if type.hasPrefix("audio/") { return .audio }
        if isDocument(contentType: type) { return .reject }
        if isPlaylistExtension(url), type.isEmpty || isGeneric(type) { return .playlist }
        if body.isEmpty { return .inconclusive }
        let prefix = String(decoding: body.prefix(80), as: UTF8.self).lowercased()
        if prefix.contains("<html") || prefix.contains("<!doctype") { return .reject }
        if prefix.contains("#extm3u") || prefix.contains("[playlist]") { return .playlist }
        return .audio
    }

    /// True when the response should be read as a playlist. Same precedence
    /// as `classify`: a declared audio type is not a playlist.
    static func isPlaylist(contentType: String?, url: URL, body: Data) -> Bool {
        classify(status: 200, contentType: contentType, icy: false, url: url, body: body) == .playlist
    }

    /// The type, without parameters (`audio/mpeg; charset=binary` → `audio/mpeg`).
    private static func mediaType(_ contentType: String?) -> String {
        (contentType ?? "")
            .split(separator: ";", maxSplits: 1)
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
    }

    private static func isPlaylistType(_ type: String) -> Bool {
        type.contains("mpegurl") || type.contains("scpls")
            || type.contains("x-pls") || type.contains("playlist")
    }

    private static func isPlaylistExtension(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.hasSuffix(".m3u") || path.hasSuffix(".m3u8") || path.hasSuffix(".pls")
    }

    /// No opinion. The path or the body has to decide.
    private static func isGeneric(_ type: String) -> Bool {
        type == "application/octet-stream" || type == "binary/octet-stream"
            || type == "text/plain" || type == "application/binary"
    }

    static func isAudio(contentType: String?) -> Bool {
        let type = mediaType(contentType)
        if isPlaylistType(type) { return false }
        return type.hasPrefix("audio/")
    }

    static func isDocument(contentType: String?) -> Bool {
        let type = (contentType ?? "").lowercased()
        return type.contains("text/html") || type.contains("application/json")
            || type.contains("text/xml") || type.contains("application/xhtml")
    }

    /// Stream URLs inside an M3U, M3U8, or PLS body. Relative paths resolve
    /// against the playlist's own URL. Comment and tag lines are skipped.
    static func streams(in body: Data, base: URL) -> [URL] {
        let text = String(data: body, encoding: .utf8)
            ?? String(data: body, encoding: .isoLatin1)
            ?? ""
        if text.lowercased().contains("[playlist]") {
            var urls: [URL] = []
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard line.lowercased().hasPrefix("file"),
                      let eq = line.firstIndex(of: "=") else { continue }
                let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if let url = resolve(String(value), base: base) { urls.append(url) }
            }
            return urls
        }
        var urls: [URL] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let url = resolve(line, base: base) { urls.append(url) }
        }
        return urls
    }

    /// An absolute http(s) URL is used as written. Anything else is a path
    /// relative to the playlist file.
    ///
    /// Resolved by hand, not with `URL(string:relativeTo:)`. On Apple's
    /// Foundation a base whose path does not end in `/` — every `.m3u` —
    /// does not replace the last segment the way RFC 3986 does, so `alt.mp3`
    /// next to `stations/jazz.m3u` does not become `stations/alt.mp3`.
    static func resolve(_ raw: String, base: URL) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return url
        }
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: true),
              components.host != nil else { return nil }

        let (refPath, query, fragment) = splitReference(trimmed)
        if refPath.hasPrefix("//") {
            let scheme = components.scheme ?? "http"
            return URL(string: scheme + ":" + trimmed)
        }

        let basePath = components.path.isEmpty ? "/" : components.path
        let directory: String
        if basePath.hasSuffix("/") {
            directory = basePath
        } else if let slash = basePath.lastIndex(of: "/") {
            directory = String(basePath[...slash])
        } else {
            directory = "/"
        }

        let merged = refPath.hasPrefix("/") ? refPath : directory + refPath
        let path = normalizePath(merged)
        components.path = path.isEmpty ? "/" : path
        components.query = query
        components.fragment = fragment
        return components.url
    }

    /// Path, query, and fragment of a relative playlist reference.
    private static func splitReference(_ raw: String) -> (String, String?, String?) {
        var rest = raw
        var fragment: String?
        if let hash = rest.firstIndex(of: "#") {
            fragment = String(rest[rest.index(after: hash)...])
            rest = String(rest[..<hash])
        }
        var query: String?
        if let mark = rest.firstIndex(of: "?") {
            query = String(rest[rest.index(after: mark)...])
            rest = String(rest[..<mark])
        }
        return (rest, query, fragment)
    }

    /// Collapse `.` and `..` so a playlist entry like `../live.mp3` leaves
    /// the playlist's directory.
    private static func normalizePath(_ path: String) -> String {
        let absolute = path.hasPrefix("/")
        var parts: [String] = []
        for segment in path.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." { continue }
            if segment == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(String(segment))
        }
        let joined = parts.joined(separator: "/")
        if absolute { return "/" + joined }
        return joined
    }
}
