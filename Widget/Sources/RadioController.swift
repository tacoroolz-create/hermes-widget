import Foundation
import AVFoundation

/// Internet radio playback via AVPlayer and the free radio-browser.info API.
///
/// AVPlayer plays HTTP/HTTPS stream URLs directly — no app, no account. The
/// controller owns a strong reference to the player, without which the stream
/// stops within seconds (AVPlayer's default weak ref would let it dealloc).
///
/// Ducking mirrors MediaController: `pause()` on the wake word, `resume()`
/// when she finishes speaking. Only pauses if actually playing — a blind
/// resume would start a stream that was never on.
final class RadioController {

    // MARK: - Station model

    struct Station: Equatable {
        let name: String
        let url: URL        // the stream URL (url_resolved preferred over url)
        let tags: [String]  // genre list
        let country: String
    }

    // MARK: - Playback

    private var player: AVPlayer?
    /// True while a stream is loaded and playing. The wake-word duck path
    /// checks this so it doesn't start a stream that was never on.
    private(set) var isPlaying = false
    /// The station currently on, if any. Used by "what station is this" and
    /// "save this station".
    private(set) var current: Station?

    /// Play a station and remember it as current. Convenience for callers
    /// that have a full `Station` (search results, favorites) — sets
    /// `current` then calls `play(url:)`.
    func play(station: Station) {
        current = station
        play(url: station.url)
    }

    /// Play an internet radio stream URL. Replaces the previous player
    /// (the old AVPlayer deallocs when the strong ref drops) so we never
    /// hold two at once. A short delay checks the stream actually started —
    /// if the URL is dead, AVPlayer sits silent and we'd never know.
    func play(url: URL) {
        player?.pause()
        let p = AVPlayer(url: url)
        self.player = p
        isPlaying = true
        p.play()
        // Dead-stream detection: if the player hasn't started producing
        // audio after 5s, the URL is unreachable. Clear state so "what
        // station" and "save station" don't report a silent stream.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            // isPlaying also guards the duck path: a wake-word pause() within
            // the 5s window sets rate to 0 on a perfectly healthy stream.
            guard let self, self.player === p, self.isPlaying else { return }
            if p.rate == 0 {
                self.isPlaying = false
                self.current = nil
                self.onDeadStream?()
            }
        }
    }

    /// Fires when a stream URL turns out to be unreachable. main.swift
    /// speaks an apology so the user isn't left in silence.
    var onDeadStream: (() -> Void)?

    /// Stop playback and clear the current station.
    func stop() {
        player?.pause()
        player = nil
        isPlaying = false
        current = nil
    }

    // MARK: - Ducking

    /// Pause the stream while she listens/speaks. No-op if not playing so the
    /// wake word doesn't start a stream that was never on.
    func pause() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
    }

    /// Resume after ducking. Only resumes if we were playing before `pause()`.
    func resume() {
        guard player != nil, !isPlaying else { return }
        player?.play()
        isPlaying = true
    }

    // MARK: - Station directory (radio-browser.info)

    /// Base API host. radio-browser.info runs many mirrors; de1 is a stable,
    /// keyless endpoint that doesn't require round-robin DNS selection.
    private static let api = "https://de1.api.radio-browser.info/json"

    /// Search stations by genre/tag. "play some jazz" → tag=jazz. Results
    /// sorted by popularity (clickcount desc).
    func searchByTag(tag: String, completion: @escaping ([Station]) -> Void) {
        let enc = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag
        guard let url = URL(string: "\(Self.api)/stations/bytag/\(enc)?limit=10&order=clickcount&reverse=true")
        else { return completion([]) }
        get(url, completion: completion)
    }

    /// Search stations by name. The fallback when a tag search finds nothing —
    /// "play plaza one radio" isn't a genre, it's a station called Plaza One.
    /// radio-browser matches names as a substring, so the spoken phrase works
    /// as-is.
    /// Two passes. The plain phrase first — "plaza one" already matches
    /// "Plaza One 128k MP3". When that finds nothing the spoken name and the
    /// listed one differ in punctuation or filler ("plaza one" vs "plaza.one"),
    /// so retry on the phrase's most distinctive word and rank what comes back
    /// by normalized name. Longest word, not first: "radio paradise" has to
    /// query "paradise", since "radio" alone returns the whole directory.
    func searchByName(name: String, completion: @escaping ([Station]) -> Void) {
        fetchByName(name, limit: 10) { [weak self] direct in
            guard let self else { return completion(direct) }
            if !direct.isEmpty { return completion(direct) }
            let words: [String] = name.components(separatedBy: " ").filter { !$0.isEmpty }
            let token: String = words.max(by: { $0.count < $1.count }) ?? name
            guard Self.normalize(token) != Self.normalize(name) else { return completion([]) }
            // Wider limit: ranking needs candidates to choose between.
            self.fetchByName(token, limit: 40) { wide in
                completion(Self.ranked(wide, matching: name))
            }
        }
    }

    private func fetchByName(_ name: String, limit: Int, completion: @escaping ([Station]) -> Void) {
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        guard let url = URL(string: "\(Self.api)/stations/byname/\(enc)?limit=\(limit)&order=clickcount&reverse=true")
        else { return completion([]) }
        get(url, completion: completion)
    }

    /// Lowercase, letters and digits only. Collapses the spoken/written gap:
    /// "plaza one", "Plaza.One" and "PLAZA-ONE" all become "plazaone".
    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Keep only stations whose normalized name relates to the target, exact
    /// matches first, then names that merely contain it ("Plaza One 128k MP3"
    /// contains "plazaone"). Results already arrive popularity-sorted, so
    /// within a tier that order is left alone. Nothing related means an empty
    /// list — a wrong station is worse than "no stations found".
    static func ranked(_ stations: [Station], matching target: String) -> [Station] {
        let t = normalize(target)
        guard !t.isEmpty else { return [] }
        let exact = stations.filter { normalize($0.name) == t }
        let partial = stations.filter { normalize($0.name) != t && normalize($0.name).contains(t) }
        return exact + partial
    }

    /// Parse the radio-browser JSON array into `Station`s. Uses
    /// `url_resolved` when present — some entries redirect, and the resolved
    /// URL is the one AVPlayer can actually open.
    private func get(_ url: URL, completion: @escaping ([Station]) -> Void) {
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data,
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
            else { return DispatchQueue.main.async { completion([]) } }
            let stations = raw.compactMap { Self.parse($0) }
            DispatchQueue.main.async { completion(stations) }
        }.resume()
    }

    /// One JSON object → `Station`. Skips entries with no playable URL.
    private static func parse(_ d: [String: Any]) -> Station? {
        let resolved = d["url_resolved"] as? String ?? d["url"] as? String
        guard let raw = resolved, let url = URL(string: raw), url.scheme != nil else { return nil }
        let name = (d["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = ((d["tags"] as? String) ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let country = d["country"] as? String ?? ""
        return Station(name: name, url: url, tags: tags, country: country)
    }

    // MARK: - Favorites

    /// JSON file at ~/HermesReading/.radio-favorites.json — the same folder
    /// the audiobook reader uses; created on first save if it's not there yet.
    private var favoritesURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("HermesReading/.radio-favorites.json")
    }

    /// All saved favorites, in file order. Empty if the file is missing or
    /// unparseable — never crashes on a corrupt file.
    func favorites() -> [(name: String, url: URL)] {
        guard let data = try? Data(contentsOf: favoritesURL),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return arr.compactMap {
            guard let name = $0["name"] as? String,
                  let raw = $0["url"] as? String,
                  let url = URL(string: raw)
            else { return nil }
            return (name: name, url: url)
        }
    }

    /// Add a station to favorites. Dedupes on URL — saving the same station
    /// twice shouldn't grow the list.
    func addFavorite(name: String, url: URL) {
        var favs = favorites()
        if favs.contains(where: { $0.url == url }) { return }
        favs.append((name: name, url: url))
        let arr = favs.map { ["name": $0.name, "url": $0.url.absoluteString] }
        if let data = try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted]) {
            // The folder only exists once the reader has run; create it so
            // "save this station" works on a fresh install too.
            try? FileManager.default.createDirectory(
                at: favoritesURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try? data.write(to: favoritesURL, options: .atomic)
        }
    }

    /// Fuzzy-match a saved favorite by name. Substring in either direction on
    /// the normalized form, so "jazz" finds "Jazz24", "Jazz24" finds "jazz",
    /// and spoken "plaza one" finds a saved "plaza.one".
    func favoriteNamed(_ name: String) -> URL? {
        let target = Self.normalize(name)
        guard !target.isEmpty else { return nil }
        let favs = favorites()
        // Exact first.
        if let exact = favs.first(where: { Self.normalize($0.name) == target }) {
            return exact.url
        }
        // Then either contains the other.
        return favs.first(where: {
            Self.normalize($0.name).contains(target) || target.contains(Self.normalize($0.name))
        })?.url
    }
}