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

    /// Headers first, then a short body prefix when the type is missing.
    /// `icy` is the Shoutcast header pair (`icy-name` / `icy-metaint`).
    static func classify(status: Int, contentType: String?, icy: Bool,
                         url: URL, body: Data) -> Finding {
        if status >= 400 { return .reject }
        if icy { return .audio }
        if isPlaylist(contentType: contentType, url: url, body: body) { return .playlist }
        if isAudio(contentType: contentType) { return .audio }
        if isDocument(contentType: contentType) { return .reject }
        if body.isEmpty { return .inconclusive }
        let prefix = String(decoding: body.prefix(64), as: UTF8.self).lowercased()
        if prefix.contains("<html") || prefix.contains("<!doctype") { return .reject }
        if prefix.contains("#extm3u") || prefix.contains("[playlist]") { return .playlist }
        return .audio
    }

    static func isPlaylist(contentType: String?, url: URL, body: Data) -> Bool {
        let type = (contentType ?? "").lowercased()
        if type.contains("mpegurl") || type.contains("scpls")
            || type.contains("x-pls") || type.contains("playlist") {
            return true
        }
        let path = url.path.lowercased()
        if path.hasSuffix(".m3u") || path.hasSuffix(".m3u8") || path.hasSuffix(".pls") {
            return true
        }
        let prefix = String(decoding: body.prefix(80), as: UTF8.self).lowercased()
        return prefix.contains("#extm3u") || prefix.contains("[playlist]")
    }

    static func isAudio(contentType: String?) -> Bool {
        let type = (contentType ?? "").lowercased()
        if type.hasPrefix("audio/") { return true }
        if type.contains("ogg") || type.contains("mpeg") || type.contains("aac")
            || type.contains("flac") {
            return true
        }
        return type == "application/octet-stream"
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
