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

    /// What `url` points at. A station's URL is audio AVPlayer opens directly;
    /// a podcast's is an RSS feed that resolves to an episode first. One list
    /// holds both, so this is the only thing that tells them apart.
    enum Kind: String, Equatable {
        case station, podcast
    }

    struct Station: Equatable {
        let name: String
        let url: URL        // stream URL for a station, RSS feed for a podcast
        let tags: [String]  // genre list
        let country: String
        /// Defaults to .station so radio-browser parsing and every existing
        /// call site stay as they were.
        var kind: Kind = .station
    }

    // MARK: - Playback

    private var player: AVPlayer?
    /// True while a stream is loaded and playing. The wake-word duck path
    /// checks this so it doesn't start a stream that was never on.
    private(set) var isPlaying = false
    /// The station currently on, if any. Used by "what station is this" and
    /// "save this station".
    private(set) var current: Station?

    /// The current podcast's episodes, newest first, and where in them we are.
    /// Empty for a radio station, which has no episodes to walk.
    private(set) var episodes: [Podcast.Episode] = []
    private(set) var episodeIndex = 0
    /// The episode playing right now, for "what episode is this".
    var currentEpisode: Podcast.Episode? {
        episodes.indices.contains(episodeIndex) ? episodes[episodeIndex] : nil
    }

    /// Paused because the user said so, as opposed to ducked for the wake word.
    /// The two must not be confused: without this, saying "pause" and then
    /// anything else would have her finish the reply and helpfully un-pause
    /// the episode the user just stopped.
    private(set) var userPaused = false

    /// Removed before the player is replaced — a periodic observer outlives its
    /// player otherwise, and keeps writing positions for an episode that ended.
    private var timeObserver: Any?
    /// Seeking has to wait for the item to be ready; on a not-yet-ready item
    /// the seek is silently dropped and the episode starts from zero.
    private var readyObserver: NSKeyValueObservation?

    /// Play a station and remember it as current. Convenience for callers
    /// that have a full `Station` (search results, favorites) — sets
    /// `current` then calls `play(url:)`.
    ///
    /// A podcast detours through its feed first. Every caller routes here —
    /// voice, favorites, "next station", the window's Play button — so this
    /// one branch is all that podcasts cost.
    func play(station: Station, episode index: Int = 0) {
        savePosition()   // whatever was playing keeps its place
        current = station
        episodes = []
        episodeIndex = 0
        guard station.kind == .podcast else { return play(url: station.url) }
        Podcast.episodes(feed: station.url.absoluteString) { [weak self] list in
            guard let self, self.current == station else { return }  // superseded mid-fetch
            guard !list.isEmpty else {
                self.current = nil
                self.onDeadStream?()
                return
            }
            self.episodes = list
            // Past the end asks for the oldest there is, rather than nothing.
            self.playEpisode(at: min(index, list.count - 1))
        }
        // ponytail: isPlaying stays false across the fetch, so a wake word in
        // that ~1s window doesn't duck the episode that is about to start.
        // Worth a real ducking queue only if the overlap turns out to be audible.
    }

    /// Play one of the loaded episodes, picking up where it was left off.
    /// Out of range is a no-op returning false, so callers can say so.
    @discardableResult
    func playEpisode(at index: Int) -> Bool {
        guard episodes.indices.contains(index) else { return false }
        savePosition()   // the episode being left, before the index moves off it
        episodeIndex = index
        let episode = episodes[index]
        play(url: episode.url, resumeAt: position(for: episode.url))
        onEpisodeChange?(episode)
        return true
    }

    /// Step through the loaded episodes. The list is newest first, so "next"
    /// goes back in time — the direction you listen an archive in, and the
    /// same direction "next station" walks its results. False at either end.
    @discardableResult
    func nextEpisode() -> Bool { playEpisode(at: episodeIndex + 1) }

    @discardableResult
    func previousEpisode() -> Bool { playEpisode(at: episodeIndex - 1) }

    /// Fires when the episode changes, so the app can say which one it is.
    var onEpisodeChange: ((Podcast.Episode) -> Void)?

    /// Play an internet radio stream URL. Replaces the previous player
    /// (the old AVPlayer deallocs when the strong ref drops) so we never
    /// hold two at once. A short delay checks the stream actually started —
    /// if the URL is dead, AVPlayer sits silent and we'd never know.
    func play(url: URL, resumeAt: Double? = nil) {
        teardownObservers()
        player?.pause()
        let p = AVPlayer(url: url)
        self.player = p
        isPlaying = true
        userPaused = false
        p.play()
        if let resumeAt, resumeAt > 0 { seekWhenReady(p, to: resumeAt) }
        trackPosition(of: p, url: url)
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

    /// Stop playback and clear the current station. The place is written down
    /// first: "stop the podcast" and "pause" should both be resumable, and only
    /// finishing an episode should forget where it got to.
    func stop() {
        savePosition()
        teardownObservers()
        player?.pause()
        player = nil
        isPlaying = false
        userPaused = false
        current = nil
        episodes = []
        episodeIndex = 0
    }

    // MARK: - Ducking

    /// Get out of the microphone's way *before* the wake word has landed.
    ///
    /// Pausing needs a full match, and a loud stream is exactly what stops one
    /// happening — so a half-heard name drops the volume instead. Restores
    /// itself if nothing comes of it, since a near-wake that never becomes a
    /// command reaches no resume path.
    func duckVolume() {
        player?.volume = 0.12
        duckToken += 1
        let token = duckToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.duckToken == token else { return }
            self.unduckVolume()
        }
    }

    func unduckVolume() {
        duckToken += 1
        player?.volume = 1
    }

    private var duckToken = 0

    /// Pause the stream while she listens/speaks. No-op if not playing so the
    /// wake word doesn't start a stream that was never on.
    func pause() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
    }

    /// Resume after ducking. Only resumes if we were playing before `pause()`,
    /// and never against a pause the user asked for — she finishes her reply
    /// and leaves the episode where they stopped it.
    func resume() {
        guard player != nil, !isPlaying, !userPaused else { return }
        unduckVolume()
        player?.play()
        isPlaying = true
    }

    // MARK: - Pausing on purpose

    /// Pause because the user said "pause", not because she is talking. Keeps
    /// the place so "resume" carries on, and survives her next reply.
    /// False when there was nothing playing to pause.
    @discardableResult
    func userPause() -> Bool {
        guard player != nil, current != nil else { return false }
        savePosition()
        player?.pause()
        isPlaying = false
        userPaused = true
        return true
    }

    /// Carry on from a `userPause`. False when nothing was paused.
    @discardableResult
    func userResume() -> Bool {
        guard player != nil, userPaused else { return false }
        userPaused = false
        player?.play()
        isPlaying = true
        return true
    }

    // MARK: - Where the episode got to

    /// Seconds into an episode, keyed by its audio URL, at
    /// ~/HermesReading/.podcast-positions.json. Overridable for the same
    /// reason `favoritesURL` is.
    var positionsURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("HermesReading/.podcast-positions.json")

    /// Under this and there is nothing to resume; the listener barely started.
    private static let minimumResume: Double = 30
    /// Within this of the end counts as finished — a resume there would drop
    /// you into the outro every time.
    private static let finishedWithin: Double = 60

    /// Where `url` got to, or nil for an episode not started or finished.
    func position(for url: URL) -> Double? {
        let saved = positions()[url.absoluteString]
        return (saved ?? 0) >= Self.minimumResume ? saved : nil
    }

    private func positions() -> [String: Double] {
        guard let data = try? Data(contentsOf: positionsURL),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Double]
        else { return [:] }
        return dict
    }

    /// Write down where the current episode is. Called every ten seconds while
    /// it plays and once more on pause or stop, so quitting mid-episode loses
    /// ten seconds at worst.
    ///
    /// An episode played to its end is removed rather than saved: next time is
    /// a fresh listen, not a jump to the credits.
    func savePosition() {
        guard current?.kind == .podcast, let player, let url = currentEpisode?.url else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds > 0 else { return }
        let duration = player.currentItem?.duration.seconds ?? .nan
        let finished = duration.isFinite && seconds >= duration - Self.finishedWithin
        var all = positions()
        if finished || seconds < Self.minimumResume {
            all.removeValue(forKey: url.absoluteString)
        } else {
            all[url.absoluteString] = seconds
        }
        guard let data = try? JSONSerialization.data(withJSONObject: all) else { return }
        try? FileManager.default.createDirectory(
            at: positionsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: positionsURL, options: .atomic)
    }

    /// Save every ten seconds. Long enough not to churn the file, short enough
    /// that a crash or a force-quit costs nothing anyone would notice.
    private func trackPosition(of player: AVPlayer, url: URL) {
        guard current?.kind == .podcast else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 10, preferredTimescale: 1),
            queue: .main) { [weak self, weak player] _ in
                guard let self, self.player === player else { return }
                self.savePosition()
            }
    }

    /// Seek once the item can actually be seeked. AVPlayer drops a seek on an
    /// item that isn't ready yet, silently, which reads as "resume is broken".
    private func seekWhenReady(_ player: AVPlayer, to seconds: Double) {
        guard let item = player.currentItem else { return }
        let go = { player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                               toleranceBefore: .zero, toleranceAfter: .positiveInfinity) }
        if item.status == .readyToPlay { return go() }
        readyObserver = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .readyToPlay else { return }
            go()
            self?.readyObserver = nil   // one seek per episode, not one per status change
        }
    }

    /// Drop both observers before the player they belong to goes away.
    private func teardownObservers() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        readyObserver = nil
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
    ///
    /// Overridable only so the self-check can round-trip the file without
    /// touching the real one. Nothing in the app passes anything else.
    var favoritesURL = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("HermesReading/.radio-favorites.json")

    /// All saved favorites, in file order. Empty if the file is missing or
    /// unparseable — never crashes on a corrupt file.
    ///
    /// A missing `kind` reads as `.station`, which is what every entry written
    /// before podcasts existed is.
    func favorites() -> [Station] {
        guard let data = try? Data(contentsOf: favoritesURL),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return arr.compactMap {
            guard let name = $0["name"] as? String,
                  let raw = $0["url"] as? String,
                  let url = URL(string: raw)
            else { return nil }
            let kind = Kind(rawValue: $0["kind"] as? String ?? "") ?? .station
            return Station(name: name, url: url, tags: [], country: "", kind: kind)
        }
    }

    /// Add a station or podcast to favorites. Dedupes on URL — saving the same
    /// one twice shouldn't grow the list.
    func addFavorite(name: String, url: URL, kind: Kind = .station) {
        var favs = favorites()
        if favs.contains(where: { $0.url == url }) { return }
        favs.append(Station(name: name, url: url, tags: [], country: "", kind: kind))
        write(favs)
    }

    /// Forget a favorite. Matches on URL, since two shows can share a name and
    /// the URL is what the list dedupes on.
    func removeFavorite(url: URL) {
        write(favorites().filter { $0.url != url })
    }

    /// Persist the list. The folder only exists once the reader has run; create
    /// it so saving works on a fresh install too.
    private func write(_ favs: [Station]) {
        let arr = favs.map {
            ["name": $0.name, "url": $0.url.absoluteString, "kind": $0.kind.rawValue]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: arr,
                                                     options: [.prettyPrinted]) else { return }
        try? FileManager.default.createDirectory(
            at: favoritesURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? data.write(to: favoritesURL, options: .atomic)
    }

    /// Fuzzy-match a saved favorite by name. Substring in either direction on
    /// the normalized form, so "jazz" finds "Jazz24", "Jazz24" finds "jazz",
    /// spoken "plaza one" finds a saved "plaza.one", and "sleep with me" finds
    /// the podcast of that name. Returns the whole entry, because the caller
    /// needs its kind to know whether the URL is audio or a feed.
    func favoriteNamed(_ name: String) -> Station? {
        let target = Self.normalize(name)
        guard !target.isEmpty else { return nil }
        let favs = favorites()
        // Exact first.
        if let exact = favs.first(where: { Self.normalize($0.name) == target }) {
            return exact
        }
        // Then either contains the other.
        return favs.first(where: {
            Self.normalize($0.name).contains(target) || target.contains(Self.normalize($0.name))
        })
    }
}