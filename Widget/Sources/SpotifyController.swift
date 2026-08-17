import Foundation
import AppKit

/// Spotify search, then playback through the desktop app.
///
/// Two halves, because Spotify splits them:
///
/// 1. **Search** is the Web API, which has no keyless endpoint — every query
///    needs a token. This uses the client-credentials flow: a client ID and
///    secret from a Spotify developer app, exchanged for an app-only token
///    that searches the public catalog. No login, no redirect, no refresh
///    token to lose. The cost is that it sees the public catalog only —
///    "Discover Weekly" and the user's own saved playlists are invisible to
///    it, since nothing here is tied to their account.
///
/// 2. **Playback** is AppleScript to the running Spotify app, the same channel
///    `MediaController` already uses for next/previous. `play track X in
///    context Y` is Spotify's documented form for "play this track as part of
///    that playlist", which is what makes a playlist keep going after its
///    first song instead of stopping dead.
final class SpotifyController {

    /// What a resolved query turned into. `name` is spoken back so the user
    /// hears which playlist she actually found — search is a guess, and a
    /// silent wrong guess is the thing that makes this feel broken.
    struct Result {
        let name: String
        let isPlaylist: Bool
    }

    enum Failure: Error {
        case noCredentials
        case noMatch
        case network
    }

    // MARK: - Credentials

    /// Keychain kind for the "clientID:clientSecret" pair. Reuses the same
    /// store as the model API keys — a secret that bills nothing still opens
    /// an account, and UserDefaults is world-readable to the user's processes.
    static let keychainKind = "spotify"

    /// Client ID and secret, or nil when unset/malformed. Stored as one
    /// colon-joined string so the existing single-value Keychain API fits.
    static var credentials: (id: String, secret: String)? {
        let parts = Keychain.key(for: keychainKind).split(separator: ":", maxSplits: 1)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    static var isConfigured: Bool { credentials != nil }

    // MARK: - Token

    private var token: String?
    private var tokenExpires = Date.distantPast

    /// Fetch (or reuse) an app-only access token. Tokens last an hour; the
    /// 60s margin keeps a request from racing its own expiry.
    private func withToken(_ done: @escaping (String?) -> Void) {
        if let token, Date() < tokenExpires { return done(token) }
        guard let creds = Self.credentials else { return done(nil) }

        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        let basic = Data("\(creds.id):\(creds.secret)".utf8).base64EncodedString()
        req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("grant_type=client_credentials".utf8)

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let access = json["access_token"] as? String
            else { return DispatchQueue.main.async { done(nil) } }
            let ttl = json["expires_in"] as? Double ?? 3600
            DispatchQueue.main.async {
                self?.token = access
                self?.tokenExpires = Date().addingTimeInterval(ttl - 60)
                done(access)
            }
        }.resume()
    }

    // MARK: - Search and play

    /// Find the best match for a spoken query and start it in Spotify.
    /// Completion runs on the main queue.
    func play(_ query: String, completion: @escaping (Swift.Result<Result, Failure>) -> Void) {
        guard Self.isConfigured else { return completion(.failure(.noCredentials)) }
        withToken { [weak self] token in
            guard let self, let token else { return completion(.failure(.network)) }
            self.search(query, token: token) { hit in
                guard let hit else { return completion(.failure(.noMatch)) }
                switch hit {
                case .track(let name, let uri):
                    self.start(track: uri, context: nil)
                    completion(.success(Result(name: name, isPlaylist: false)))
                case .playlist(let name, let uri):
                    // A playlist URI is not something `play track` accepts, so
                    // fetch its first track and play that *in context* — the
                    // rest of the playlist then queues behind it.
                    self.firstTrack(ofPlaylist: uri, token: token) { trackURI in
                        guard let trackURI else { return completion(.failure(.noMatch)) }
                        self.start(track: trackURI, context: uri)
                        completion(.success(Result(name: name, isPlaylist: true)))
                    }
                }
            }
        }
    }

    private enum Hit {
        case track(name: String, uri: String)
        case playlist(name: String, uri: String)
    }

    /// One search for both types, then pick. A named song ("play bohemian
    /// rhapsody on spotify") should be the track; anything vaguer ("play some
    /// rainy day jazz") is almost always better served by a playlist. The test
    /// is whether the top track's title is essentially the query itself.
    private func search(_ query: String, token: String, done: @escaping (Hit?) -> Void) {
        let enc = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? query
        guard let url = URL(string:
            "https://api.spotify.com/v1/search?q=\(enc)&type=track,playlist&limit=3")
        else { return done(nil) }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            var hit: Hit?
            defer { DispatchQueue.main.async { done(hit) } }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return }

            // Spotify returns nulls inside these arrays for unavailable items,
            // so compactMap rather than index into [0].
            func items(_ key: String) -> [[String: Any]] {
                let section = json[key] as? [String: Any]
                return (section?["items"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
            }
            func first(_ key: String) -> (String, String)? {
                for item in items(key) {
                    if let name = item["name"] as? String, let uri = item["uri"] as? String,
                       !name.isEmpty { return (name, uri) }
                }
                return nil
            }

            let track = first("tracks")
            let playlist = first("playlists")
            let asked = query.lowercased()
            if let track, track.0.lowercased() == asked || asked.contains(track.0.lowercased()) {
                hit = .track(name: track.0, uri: track.1)
            } else if let playlist {
                hit = .playlist(name: playlist.0, uri: playlist.1)
            } else if let track {
                hit = .track(name: track.0, uri: track.1)
            }
        }.resume()
    }

    /// The first playable track URI in a playlist. Local files and removed
    /// tracks come back with a null `track`, which is why this asks for a few
    /// and takes the first that survives.
    private func firstTrack(ofPlaylist uri: String, token: String,
                            done: @escaping (String?) -> Void) {
        let id = uri.split(separator: ":").last.map(String.init) ?? uri
        guard let url = URL(string:
            "https://api.spotify.com/v1/playlists/\(id)/tracks?limit=5&fields=items(track(uri))")
        else { return done(nil) }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            var found: String?
            defer { DispatchQueue.main.async { done(found) } }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = json["items"] as? [Any]
            else { return }
            for case let item as [String: Any] in items {
                if let track = item["track"] as? [String: Any],
                   let uri = track["uri"] as? String, !uri.isEmpty { found = uri; break }
            }
        }.resume()
    }

    // MARK: - The desktop app

    /// Tell Spotify to play a track, optionally as part of a playlist. If the
    /// app isn't running, `activate` launches it — but a launch that is still
    /// drawing its window drops the play command, so that path waits before
    /// sending it.
    // ponytail: fixed 3s wait rather than polling for readiness; make it a
    // retry loop if a cold launch on a slow machine still misses.
    private func start(track: String, context: String?) {
        let play = context.map { "play track \"\(track)\" in context \"\($0)\"" }
            ?? "play track \"\(track)\""
        let running = NSWorkspace.shared.runningApplications
            .contains { $0.bundleIdentifier == "com.spotify.client" }
        guard running else {
            runAppleScript("tell application \"Spotify\" to activate")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.runAppleScript("tell application \"Spotify\" to \(play)")
            }
            return
        }
        runAppleScript("tell application \"Spotify\" to \(play)")
    }

    @discardableResult
    private func runAppleScript(_ source: String) -> String? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        let output = script.executeAndReturnError(&error)
        if error != nil { return nil }
        return output.stringValue
    }
}
