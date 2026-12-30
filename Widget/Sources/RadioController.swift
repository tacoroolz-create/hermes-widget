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
    /// User radio volume, 0...1. Ducking temporarily lowers this and restores it.
    private(set) var volume: Float = 0.8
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
    /// A podcast detours through its feed first. A single station or an
    /// episode jump comes here. A search list goes through `playAttempt`,
    /// which uses the same feed path for a podcast and probes the rest.
    func play(station: Station, episode index: Int = 0) {
        // A direct play wins over a search that is still probing.
        cancelAttempt()
        open(station, episode: index, failover: nil)
    }

    /// Try `stations[index]` and, if it is a playlist or it never makes
    /// audio, the following ones. Stops after five stations, or when the
    /// list runs out. A podcast in the list resolves through its feed
    /// instead of the stream probe — the feed is not audio.
    func playAttempt(_ stations: [Station], from index: Int) {
        savePosition()
        cancelAttempt()
        queue = stations
        queueCursor = index
        tries = 0
        confirmed = false
        anyConfirmed = false
        ducked = false
        step(token)
    }

    /// Drop a probe and the failure watch from the attempt they belong to.
    private func cancelAttempt() {
        token += 1
        queue = []
        activeProbe?.cancel()
        activeProbe = nil
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        failObserver = nil
    }

    /// `failover` set means an empty podcast feed, or a station that never
    /// starts, moves on to the next candidate instead of stopping.
    private func open(_ station: Station, episode index: Int, failover mine: Int?) {
        savePosition()
        current = station
        episodes = []
        episodeIndex = 0
        guard station.kind == .podcast else { return play(url: station.url) }
        Podcast.episodes(feed: station.url.absoluteString) { [weak self] list in
            guard let self else { return }
            if let mine, self.token != mine { return }
            guard self.current == station else { return }
            guard !list.isEmpty else {
                self.current = nil
                self.episodes = []
                if let mine {
                    self.step(mine)
                } else {
                    self.onDeadStream?()
                }
                return
            }
            self.episodes = list
            if mine != nil { self.anyConfirmed = true }
            self.playEpisode(at: min(index, list.count - 1))
        }
        // ponytail: isPlaying stays false across the fetch, so a wake word in
        // that ~1s window doesn't duck the episode that is about to start.
        // Worth a real ducking queue only if the overlap turns out to be audible.
    }

    private func step(_ mine: Int) {
        guard mine == token else { return }
        guard tries < Self.maxTries, queue.indices.contains(queueCursor) else {
            giveUp(mine)
            return
        }
        let index = queueCursor
        let station = queue[index]
        queueCursor += 1
        tries += 1
        if station.kind == .podcast {
            open(station, episode: 0, failover: mine)
            return
        }
        resolve(station.url, depth: 0, token: mine) { [weak self] url in
            guard let self, self.token == mine else { return }
            guard let url else {
                self.step(mine)
                return
            }
            self.listen(url, station: station, index: index, token: mine)
        }
    }

    /// Follow a PLS/M3U before handing anything to the player. A hard HTTP
    /// failure skips the station. A timeout still tries the URL, because a
    /// few Shoutcast servers never answer a short probe and play anyway.
    private func resolve(_ url: URL, depth: Int, token mine: Int,
                         completion: @escaping (URL?) -> Void) {
        let probe = StreamProbe(url: url) { [weak self] finding in
            guard let self, self.token == mine else { return }
            switch finding {
            case .audio(let playURL):
                completion(playURL)
            case .playlist(let data, let base):
                guard depth < 2 else { completion(nil); return }
                let nested = Array(StreamList.streams(in: data, base: base).prefix(4))
                self.resolveFirst(nested, depth: depth + 1, token: mine, completion: completion)
            case .reject:
                completion(nil)
            case .inconclusive:
                completion(url)
            }
        }
        activeProbe = probe
        probe.start()
    }

    private func resolveFirst(_ urls: [URL], depth: Int, token mine: Int,
                              completion: @escaping (URL?) -> Void) {
        var rest = urls
        func next() {
            guard self.token == mine else { return }
            guard !rest.isEmpty else { completion(nil); return }
            let url = rest.removeFirst()
            self.resolve(url, depth: depth, token: mine) { found in
                if let found { completion(found) } else { next() }
            }
        }
        next()
    }

    private func listen(_ url: URL, station: Station, index: Int, token mine: Int) {
        guard mine == token else { return }
        activeProbe?.cancel()
        activeProbe = nil
        current = station
        episodes = []
        episodeIndex = 0
        teardownObservers()
        player?.pause()
        let headers = [
            "User-Agent": "Hermes/1.0 (Macintosh; radio)",
            "Icy-MetaData": "1",
        ]
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        let item = AVPlayerItem(asset: asset)
        let p = AVPlayer(playerItem: item)
        player = p
        isPlaying = true
        userPaused = false
        confirmed = false
        p.play()
        watch(p, station: station, index: index, token: mine, ticks: 0)
    }

    /// Poll rather than KVO. Buffering is not failure — a slow station used
    /// to be declared dead at 5s because `rate` was still 0. Ducking pauses
    /// the clock instead of burning a try.
    private func watch(_ p: AVPlayer, station: Station, index: Int, token mine: Int,
                       ticks: Int, duckTicks: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.token == mine, self.player === p else { return }
            if self.ducked || self.userPaused {
                guard duckTicks < 40 else { return }
                self.watch(p, station: station, index: index, token: mine,
                           ticks: ticks, duckTicks: duckTicks + 1)
                return
            }
            if p.timeControlStatus == .playing || p.rate > 0.05 {
                self.confirmed = true
                self.anyConfirmed = true
                self.observeFailure(p, token: mine)
                self.onStationStarted?(station, index)
                return
            }
            if p.currentItem?.status == .failed || ticks >= Self.startTicks {
                self.step(mine)
                return
            }
            self.watch(p, station: station, index: index, token: mine, ticks: ticks + 1)
        }
    }

    private func observeFailure(_ p: AVPlayer, token mine: Int) {
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: p.currentItem, queue: .main
        ) { [weak self] _ in
            guard let self, self.token == mine, !self.ducked, !self.userPaused else { return }
            if let failObserver = self.failObserver {
                NotificationCenter.default.removeObserver(failObserver)
                self.failObserver = nil
            }
            self.step(mine)
        }
    }

    private func giveUp(_ mine: Int) {
        guard mine == token else { return }
        let n = tries
        let started = anyConfirmed
        stop()
        onGaveUp?(max(n, 1), started)
    }

    /// What she says when the list is exhausted. Kept here so the harness
    /// locks the three lines the app speaks.
    static func gaveUpLine(tries: Int, hadStarted: Bool) -> String {
        if hadStarted {
            return "That station dropped, and I don't have another one to try."
        }
        if tries <= 1 {
            return "That station isn't responding."
        }
        return "I tried \(tries) stations and none of them are responding."
    }

    /// The stations one attempt will open, starting at `index`, capped at
    /// `maxTries`. Podcasts stay in the slice: they play through the feed.
    static func stationsToTry(_ stations: [Station], from index: Int) -> [Station] {
        guard stations.indices.contains(index) else { return [] }
        return Array(stations[index...].prefix(maxTries))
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

    /// Audio actually started for this station. Spoken from here, not when the
    /// URL is handed over: a playlist or a dead host used to get a "playing"
    /// line and then an apology, and the apology's end restarted the player.
    var onStationStarted: ((Station, Int) -> Void)?
    /// Every candidate we were willing to try has failed. `tries` is how many
    /// stations were handed over (at most `maxTries`). `hadStarted` means one
    /// of them did play and then died with nothing left to try.
    var onGaveUp: ((_ tries: Int, _ hadStarted: Bool) -> Void)?

    /// A saved favorite scored against what was said. His substring ranking is
    /// a high score; a sound-alike under `sureScore` is the "did you mean" case.
    struct FavoriteHit {
        let station: Station
        let score: Double
    }

    private var queue: [Station] = []
    private var queueCursor = 0
    private var tries = 0
    /// Bumped when a new attempt, a direct play, or a stop replaces the one
    /// in flight, so a probe from the previous station cannot fail the next.
    private var token = 0
    private var confirmed = false
    private var anyConfirmed = false
    /// Wake-word pause. Distinct from `userPaused`: the start-watch holds its
    /// budget while she is talking, and a user pause is not undone by that.
    private var ducked = false
    private var activeProbe: StreamProbe?
    private var failObserver: NSObjectProtocol?

    /// How many stations one request will open. The tag search is one genre,
    /// so this is the same-genre failover cap.
    static let maxTries = 5
    /// Half-second ticks to wait for `AVPlayer` to leave buffering.
    private static let startTicks = 12
    /// His exact and substring hits, and a sound-alike this close, play.
    /// Between `suggestFloor` and this, she asks.
    private static let sureScore = 0.86
    private static let suggestFloor = 0.72

    /// Play an internet radio stream URL. Replaces the previous player
    /// (the old AVPlayer deallocs when the strong ref drops) so we never
    /// hold two at once. A short delay checks the stream actually started —
    /// if the URL is dead, AVPlayer sits silent and we'd never know.
    func play(url: URL, resumeAt: Double? = nil) {
        teardownObservers()
        player?.pause()
        let p = AVPlayer(url: url)
        self.player = p
        p.volume = volume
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
                // A search that is still walking its list tries the next
                // station. A single play just drops the silent one.
                if !self.queue.isEmpty, self.tries > 0, self.tries < Self.maxTries,
                   self.queue.indices.contains(self.queueCursor) {
                    self.step(self.token)
                } else if !self.queue.isEmpty, self.tries > 0 {
                    self.giveUp(self.token)
                } else {
                    // Drop the player. Leaving it in place made the apology's
                    // end call resume() and start the dead stream again.
                    self.teardownObservers()
                    self.player?.pause()
                    self.player = nil
                    self.current = nil
                    self.onDeadStream?()
                }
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
        cancelAttempt()
        savePosition()
        ducked = false
        confirmed = false
        anyConfirmed = false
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
        player?.volume = volume
    }

    func setVolume(_ value: Float) {
        volume = max(0, min(1, value))
        if !ducked { player?.volume = volume }
    }

    private var duckToken = 0

    /// Pause the stream while she listens/speaks. No-op if not playing so the
    /// wake word doesn't start a stream that was never on.
    func pause() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
        ducked = true
    }

    /// Resume after ducking. Only resumes if we were playing before `pause()`,
    /// and never against a pause the user asked for — she finishes her reply
    /// and leaves the episode where they stopped it.
    func resume() {
        guard player != nil, !isPlaying, !userPaused else { return }
        ducked = false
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
        ducked = false
        return true
    }

    /// Carry on from a `userPause`. False when nothing was paused.
    @discardableResult
    func userResume() -> Bool {
        guard player != nil, userPaused else { return false }
        userPaused = false
        ducked = false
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
        let used = Set((exact + partial).map(\.name))
        // Sound-alike names that share no substring. His two tiers stay
        // first and in the order the directory sent them.
        let phonetic = stations.filter {
            !used.contains($0.name) && SpeechMatch.nameScore(target, $0.name) >= 0.8
        }.sorted {
            SpeechMatch.nameScore(target, $0.name) > SpeechMatch.nameScore(target, $1.name)
        }
        return exact + partial + phonetic
    }

    /// A sound-alike to confirm before playing. Nil when his ranking already
    /// has a hit (play those) or the best score is sure enough to play, or
    /// nothing is close.
    static func confirmable(_ stations: [Station], matching target: String) -> Station? {
        let t = normalize(target)
        guard !t.isEmpty else { return nil }
        if stations.contains(where: {
            let n = normalize($0.name)
            return n == t || n.contains(t)
        }) {
            return nil
        }
        let scored = stations.map { ($0, SpeechMatch.nameScore(target, $0.name)) }
            .filter { $0.1 >= suggestFloor }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 < sureScore else { return nil }
        return best.0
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

    /// His substring match first, scored high enough to play. A sound-alike
    /// he would have missed comes back under `sureScore` so the caller can ask.
    func bestFavorite(_ name: String) -> FavoriteHit? {
        let target = Self.normalize(name)
        guard !target.isEmpty else { return nil }
        let favs = favorites()
        if let exact = favs.first(where: { Self.normalize($0.name) == target }) {
            return FavoriteHit(station: exact, score: 1)
        }
        if let partial = favs.first(where: {
            let n = Self.normalize($0.name)
            return n.contains(target) || target.contains(n)
        }) {
            return FavoriteHit(station: partial, score: 0.93)
        }
        let scored = favs.map {
            FavoriteHit(station: $0, score: SpeechMatch.nameScore(name, $0.name))
        }.sorted { $0.score > $1.score }
        guard let top = scored.first, top.score >= Self.suggestFloor else { return nil }
        return top
    }
}

/// One HTTP look at a station URL. The body of a live stream never ends, so
/// this cancels as soon as the headers (and a short prefix, for playlists)
/// say what it is. Retained by `RadioController` until `cancel` or finish.
private final class StreamProbe: NSObject, URLSessionDataDelegate {
    enum Finding {
        case audio(URL)
        case playlist(Data, URL)
        case reject
        case inconclusive
    }

    private let url: URL
    private let completion: (Finding) -> Void
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var contentType: String?
    private var status = 0
    private var icy = false
    private var finalURL: URL
    private var done = false
    private var collectingPlaylist = false

    init(url: URL, completion: @escaping (Finding) -> Void) {
        self.url = url
        self.finalURL = url
        self.completion = completion
    }

    func start() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session
        var request = URLRequest(url: url)
        request.setValue("Hermes/1.0 (Macintosh; radio)", forHTTPHeaderField: "User-Agent")
        request.setValue("1", forHTTPHeaderField: "Icy-MetaData")
        let task = session.dataTask(with: request)
        self.task = task
        task.resume()
    }

    func cancel() {
        done = true
        task?.cancel()
        session?.invalidateAndCancel()
        session = nil
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        status = http?.statusCode ?? 0
        contentType = http?.value(forHTTPHeaderField: "Content-Type")
        icy = http?.value(forHTTPHeaderField: "icy-name") != nil
            || http?.value(forHTTPHeaderField: "icy-metaint") != nil
        if let got = http?.url { finalURL = got }
        let finding = StreamList.classify(status: status, contentType: contentType, icy: icy,
                                           url: finalURL, body: Data())
        switch finding {
        case .audio:
            completionHandler(.cancel)
            finish(.audio(finalURL))
        case .playlist:
            collectingPlaylist = true
            completionHandler(.allow)
        case .reject:
            completionHandler(.cancel)
            finish(.reject)
        case .inconclusive:
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !done else { return }
        if buffer.count < 256_000 { buffer.append(data) }
        if collectingPlaylist {
            if buffer.count >= 256_000 { finish(.playlist(buffer, finalURL)) }
            return
        }
        let finding = StreamList.classify(status: status == 0 ? 200 : status,
                                           contentType: contentType, icy: icy,
                                           url: finalURL, body: buffer)
        switch finding {
        case .audio:
            finish(.audio(finalURL))
        case .playlist:
            collectingPlaylist = true
        case .reject:
            finish(.reject)
        case .inconclusive:
            break
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !done else { return }
        if collectingPlaylist, !buffer.isEmpty {
            finish(.playlist(buffer, finalURL))
            return
        }
        let code = (error as NSError?)?.code ?? 0
        if code == NSURLErrorCancelled { return }
        if code == NSURLErrorCannotConnectToHost || code == NSURLErrorCannotFindHost
            || code == NSURLErrorDNSLookupFailed || status >= 400 {
            finish(.reject)
            return
        }
        finish(.inconclusive)
    }

    private func finish(_ finding: Finding) {
        guard !done else { return }
        done = true
        task?.cancel()
        session?.invalidateAndCancel()
        session = nil
        DispatchQueue.main.async { self.completion(finding) }
    }
}