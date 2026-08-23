import Foundation

/// Podcasts, which are RSS feeds whose `<enclosure>` tags point at audio files.
///
/// AVPlayer plays an enclosure URL exactly like a radio stream, so a podcast is
/// stored as a `Station` with `kind == .podcast` and the only extra step is the
/// one here: resolve the feed to its newest episode just before playing. That
/// keeps one favorites list, one window, and one playback path for both.
///
/// Feeds are big — Sleep With Me ships 750 episodes in 3.5MB, Magic Tavern 596
/// in 4.9MB — and the whole thing is read every time.
///
/// A `Range: bytes=0-199999` probe was tried first and taken back out. URLSession
/// asks for gzip, and a server compressing a response is entitled to ignore the
/// range: Sleep With Me sent all 3.5MB anyway and Magic Tavern applied the range
/// to the *compressed* bytes, so neither did what the header asked. It saved
/// ~340ms when it worked, and cost a second fetch whenever an episode turned out
/// to be past the end of the window. Measured, gzip alone is enough — the worst
/// of these two feeds parses in well under a second.
enum Podcast {

    /// One episode: what to play and what to call it.
    struct Episode: Equatable {
        let title: String
        let url: URL
    }

    /// The feed's episodes, newest first. `feed` is the RSS URL, not an
    /// episode URL. Empty means the feed didn't load or isn't a podcast.
    static func episodes(feed: String, completion: @escaping ([Episode]) -> Void) {
        Net.get(feed, parse: { episodes(in: body($0)) }) { completion($0 ?? []) }
    }

    /// Feed body plus its channel title, for the add sheet: it names the entry
    /// so the user doesn't have to, and a nil result means "not a podcast".

    static func identify(feed: String, completion: @escaping ((title: String, episode: URL)?) -> Void) {
        Net.get(feed, parse: { data -> (title: String, episode: URL)? in
            let xml = body(data)
            guard let episode = enclosure(in: xml) else { return nil }
            return (title: title(in: xml) ?? "", episode: episode)
        }, completion: completion)
    }

    // MARK: - Parsing

    /// Bytes → text, lossily. `String(data:encoding:.utf8)` returns nil on a
    /// single malformed byte, which would turn one bad character anywhere in a
    /// 3.5MB feed into "this isn't a podcast"; `String(decoding:)` substitutes
    /// U+FFFD for it and reads the rest.
    private static func body(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }

    /// Every `<item>` that has an enclosure, in feed order — which RSS writes
    /// newest first, and both feeds tried do. An item without audio (some feeds
    /// carry trailers or notes as bare items) is skipped rather than left in
    /// the list as an episode that won't play.
    ///
    /// An item without a closing `</item>` — a truncated or malformed feed —
    /// ends the scan rather than being guessed at.
    static func episodes(in xml: String) -> [Episode] {
        var out: [Episode] = []
        var cursor = xml.startIndex
        while let open = xml.range(of: "<item", range: cursor..<xml.endIndex),
              let close = xml.range(of: "</item>", range: open.upperBound..<xml.endIndex) {
            let item = String(xml[open.upperBound..<close.lowerBound])
            cursor = close.upperBound
            guard let url = enclosure(in: item) else { continue }
            out.append(Episode(title: itemTitle(in: item) ?? "Untitled episode", url: url))
        }
        return out
    }

    /// An `<item>`'s own title, unwrapped the same way the channel's is.
    private static func itemTitle(in item: String) -> String? {
        guard let open = item.range(of: "<title>"),
              let close = item.range(of: "</title>", range: open.upperBound..<item.endIndex)
        else { return nil }
        return unwrap(String(item[open.upperBound..<close.lowerBound]))
    }

    /// First `<enclosure url="...">` in an RSS body. Doubles as the "is this a
    /// podcast?" test when a URL is added — a radio stream has no such tag.
    ///
    /// ponytail: a regex, not XMLParser. XMLParser wants a delegate class and
    /// chokes on a body truncated mid-tag, which is every Range response we
    /// make. Move to XMLParser if a feed shows up that this can't read.
    static func enclosure(in xml: String) -> URL? {
        // `[^>]+` before `url=` so attribute order doesn't matter — plenty of
        // feeds write `type=` or `length=` first.
        guard let range = xml.range(of: "<enclosure[^>]+url=\"([^\"]+)\"",
                                    options: .regularExpression),
              let quoted = xml[range].range(of: "(?<=url=\")[^\"]+",
                                            options: .regularExpression)
        else { return nil }
        // RSS escapes ampersands, so a URL with more than one query parameter
        // arrives as `?a=1&amp;b=2` and is a 404 until this is undone.
        let raw = String(xml[range][quoted])
            .replacingOccurrences(of: "&amp;", with: "&")
        return URL(string: raw)
    }

    /// The channel's `<title>`, which RSS puts before the first `<item>`. Cut
    /// the body at that boundary first, or a feed whose newest episode is
    /// titled "…" hands back the episode name instead of the show's.
    static func title(in xml: String) -> String? {
        let channel = xml.range(of: "<item").map { String(xml[xml.startIndex..<$0.lowerBound]) } ?? xml
        guard let open = channel.range(of: "<title>"),
              let close = channel.range(of: "</title>", range: open.upperBound..<channel.endIndex)
        else { return nil }
        return unwrap(String(channel[open.upperBound..<close.lowerBound]))
    }

    /// Title text as a human would read it: CDATA unwrapped, ampersands
    /// unescaped, trimmed. Empty reads as nil so callers can fall back.
    private static func unwrap(_ raw: String) -> String? {
        var t = raw
        // Titles are routinely wrapped in CDATA.
        if let c = t.range(of: "<![CDATA["), let e = t.range(of: "]]>") {
            t = String(t[c.upperBound..<e.lowerBound])
        }
        t = t.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
