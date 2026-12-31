import AppKit
import CommonCrypto
import Foundation

/// Spotify search + playback through the Web API with user authentication.
///
/// The old version used client-credentials (app-only token) for search and
/// AppleScript for playback. That broke when Spotify 1.2.x silently stopped
/// honouring `play track "spotify:track:..."` — the command returns success
/// but nothing plays. This version uses PKCE OAuth to log the user in, then
/// drives playback through the Web API's `/v1/me/player` endpoints, which is
/// the same channel Spotify Connect uses. It needs the user's own Spotify
/// account (so saved playlists are visible too), and a Premium account for
/// playback-mutating actions.
///
/// PKCE (Proof Key for Code Exchange) is the public-client OAuth flow: no
/// client secret, a one-time code verifier that the token exchange must
/// present back. It avoids embedding a secret in a desktop app binary.
final class SpotifyController: NSObject {

    // MARK: - Types

    struct Result {
        let name: String
        let isPlaylist: Bool
    }

    enum Output: String {
        case activeDevice, vera

        /// Remote remains the upgrade-safe default. In-app audio happens only
        /// after an explicit choice and a real SDK `ready` device id.
        static var saved: Output {
            get { Output(rawValue: UserDefaults.standard.string(forKey: "spotify.output") ?? "") ?? .activeDevice }
            set { UserDefaults.standard.set(newValue.rawValue, forKey: "spotify.output") }
        }
    }

    enum Failure: Error {
        case notConfigured       // no client ID set
        case notAuthorized       // user hasn't logged in yet
        case noActiveDevice       // Spotify isn't running anywhere
        case playerNotReady       // Vera output selected, SDK not ready
        case noMatch
        case network
        case premiumRequired
    }

    // MARK: - Configuration

    /// File-backed credential names kept for older call sites. Spotify never
    /// reads or writes the macOS Keychain.
    static let keychainClientID = "spotify-client-id"
    static let keychainTokens = "spotify-tokens"

    /// The redirect URI's scheme. Registered in the Spotify developer dashboard
    /// and in the app's Info.plist (CFBundleURLTypes). The OS routes any URL
    /// with this scheme back to the app.
    static let redirectScheme = "hermes-widget"
    static let redirectURI = "hermes-widget://spotify-callback"

    /// Scopes: search, player control, playlists, and the Web Playback SDK's
    /// required `streaming` scope. Existing tokens need one re-authorization.
    static let scopes = "streaming user-read-playback-state user-modify-playback-state user-read-private playlist-read-private"

    /// The Spotify developer app's client ID, or nil when unset.
    static var clientID: String? {
        if let id = SpotifyTokenFile.loadRecord()?.clientID
            .trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            return id
        }
        // Older installs kept the public client ID outside the token file.
        // Reading this home file never opens the macOS Keychain.
        let homeFile = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".spotify_client_id")
        if let raw = try? String(contentsOf: homeFile, encoding: .utf8) {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty {
                saveClientID(id)
                return id
            }
        }
        return nil
    }

    static func saveClientID(_ id: String) {
        var record = SpotifyTokenFile.loadRecord() ?? SpotifyTokenFile.Record(
            clientID: "", accessToken: "", refreshToken: "", expiresAt: nil)
        record.clientID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = SpotifyTokenFile.saveRecord(record)
    }

    /// Honest connection line for the Vera City chrome.
    static var connectionStatus: String {
        if clientID == nil {
            return "Spotify needs a Client ID. Open Spotify Login and paste it."
        }
        if !isAuthorized {
            return "Spotify needs you to log in. Open Spotify Login."
        }
        return "Spotify connected"
    }

    /// Whether the user has entered a client ID. Tokens may or may not be
    /// present — `isAuthorized` checks that separately.
    static var isConfigured: Bool { clientID != nil }

    /// Whether a valid refresh token is stored. The refresh token has no
    /// expiry, so its presence alone means "logged in" for UX purposes.
    static var isAuthorized: Bool {
        guard let tokens = storedTokens else { return false }
        return !tokens.refreshToken.isEmpty
    }

    // MARK: - Token storage

    /// Tokens persisted in the private Application Support file. The access
    /// token expires in about an hour; the refresh token has no expiry.
    private struct Tokens: Codable {
        var accessToken: String
        var refreshToken: String
        var expiresAt: Date
    }

    private static var storedTokens: Tokens? {
        guard let record = SpotifyTokenFile.loadRecord(), record.hasRefreshToken else { return nil }
        return Tokens(
            accessToken: record.accessToken,
            refreshToken: record.refreshToken,
            expiresAt: record.expiresAt ?? .distantPast)
    }

    private static func saveTokens(_ tokens: Tokens) {
        var record = SpotifyTokenFile.loadRecord() ?? SpotifyTokenFile.Record(
            clientID: "", accessToken: "", refreshToken: "", expiresAt: nil)
        record.accessToken = tokens.accessToken
        record.refreshToken = tokens.refreshToken
        record.expiresAt = tokens.expiresAt
        _ = SpotifyTokenFile.saveRecord(record)
    }

    // MARK: - In-flight token

    private var token: String?
    private var tokenExpires = Date.distantPast

    /// Fetch (or reuse) a valid user access token. Uses the stored refresh
    /// token if the access token is expired. Completion runs on the main queue.
    func withToken(_ done: @escaping (String?) -> Void) {
        if let token, Date() < tokenExpires { return done(token) }
        guard let tokens = Self.storedTokens, !tokens.refreshToken.isEmpty,
              let clientID = Self.clientID
        else { return done(nil) }

        guard let url = URL(string: "https://accounts.spotify.com/api/token") else {
            return done(nil)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = "grant_type=refresh_token&refresh_token=\(tokens.refreshToken)"
        body += "&client_id=\(clientID)"
        req.httpBody = Data(body.utf8)

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let access = json["access_token"] as? String
            else { return DispatchQueue.main.async { done(nil) } }
            let ttl = json["expires_in"] as? Double ?? 3600
            let refreshed = Tokens(
                accessToken: access,
                refreshToken: json["refresh_token"] as? String ?? tokens.refreshToken,
                expiresAt: Date().addingTimeInterval(ttl - 60)
            )
            DispatchQueue.main.async {
                self?.token = access
                self?.tokenExpires = refreshed.expiresAt
                Self.saveTokens(refreshed)
                done(access)
            }
        }.resume()
    }

    // MARK: - OAuth login (PKCE)

    /// A pending PKCE challenge. Set when `startLogin()` is called, consumed
    /// when the redirect arrives.
    private var pkceVerifier: String?
    private var pkceState: String?

    /// Begin the OAuth login flow. Opens the user's browser to Spotify's auth
    /// page. The redirect comes back via the custom URL scheme, handled by
    /// `handleURL(_:)` on the AppDelegate.
    func startLogin() {
        guard let clientID = Self.clientID else { return }

        // PKCE: random verifier + S256 challenge.
        var verifierBytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, 32, &verifierBytes)
        let verifier = Data(verifierBytes).base64URLEncodedString()
        pkceVerifier = verifier

        var stateBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &stateBytes)
        let state = Data(stateBytes).base64URLEncodedString()
        pkceState = state

        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.redirectURI),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: sha256Base64URL(verifier)),
            .init(name: "state", value: state),
            .init(name: "scope", value: Self.scopes),
        ]
        if let url = components.url {
            NSWorkspace.shared.open(url)
        }
    }

    /// Handle the OAuth redirect from the custom URL scheme. Exchanges the
    /// auth code for tokens.
    func handleCallback(code: String, state: String) {
        guard let verifier = pkceVerifier, pkceState == state,
              let clientID = Self.clientID
        else { return }
        pkceVerifier = nil
        pkceState = nil

        guard let url = URL(string: "https://accounts.spotify.com/api/token") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = "grant_type=authorization_code"
        body += "&code=\(code)"
        body += "&redirect_uri=\(Self.redirectURI)"
        body += "&client_id=\(clientID)"
        body += "&code_verifier=\(verifier)"
        req.httpBody = Data(body.utf8)

        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let access = json["access_token"] as? String,
                  let refresh = json["refresh_token"] as? String
            else {
                DispatchQueue.main.async { self.onLogin?(false) }
                return
            }
            let ttl = json["expires_in"] as? Double ?? 3600
            let tokens = Tokens(
                accessToken: access,
                refreshToken: refresh,
                expiresAt: Date().addingTimeInterval(ttl - 60)
            )
            DispatchQueue.main.async {
                Self.saveTokens(tokens)
                self.onLogin?(true)
            }
        }.resume()
    }

    /// Called when a custom-URL-scheme redirect arrives (Info.plist
    /// CFBundleURLTypes). Bridges to `handleCallback`.
    func handleURL(_ url: URL) {
        guard url.scheme == Self.redirectScheme else { return }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let code = comps?.queryItems?.first { $0.name == "code" }?.value
        let state = comps?.queryItems?.first { $0.name == "state" }?.value
        if let code, let state { handleCallback(code: code, state: state) }
    }

    /// Optional callback after a login attempt completes.
    var onLogin: ((Bool) -> Void)?

    // MARK: - Search and play

    /// A search finished. `started` is already playing. `suggest` is a weak
    /// match — the app asks before `playConfirmed` runs it.
    enum PlayOutcome {
        case started(Result)
        case suggest(name: String, trackURI: String, context: String?, playlist: Bool)
        case failed(Failure)
    }

    /// What `choose` picked out of one search response. Exact names play.
    /// A sound-alike under 0.86 is a question, not a guess.
    struct CatalogPick: Equatable {
        enum Action: Equatable { case play, suggest }
        var action: Action
        var name: String
        var playlist: Bool
        var uri: String
    }

    /// His exact-name pass first, then `SpeechMatch` over the rows.
    ///
    /// A title that merely occurs inside the sentence ("blue" inside
    /// "kind of blue") scores 0 and is not played. Saying "playlist" scores
    /// the list against the query with that word removed, and a real match
    /// there wins over a track.
    static func choose(query: String,
                       tracks: [(name: String, uri: String)],
                       playlists: [(name: String, uri: String)]) -> CatalogPick? {
        let asked = query.lowercased()
        if let track = tracks.first(where: { $0.name.lowercased() == asked }) {
            return CatalogPick(action: .play, name: track.name, playlist: false, uri: track.uri)
        }
        if let list = playlists.first(where: { $0.name.lowercased() == asked }) {
            return CatalogPick(action: .play, name: list.name, playlist: true, uri: list.uri)
        }

        let wantsPlaylist = asked.contains("playlist")
        let stripped = query.split(whereSeparator: { $0 == " " })
            .filter { $0.lowercased() != "playlist" }
            .joined(separator: " ")
        let playlistQuery = wantsPlaylist && !stripped.isEmpty ? stripped : query

        var bestScore = 0.0
        var bestPick: CatalogPick?
        func consider(name: String, uri: String, playlist: Bool, score: Double) {
            guard score >= 0.72, score > bestScore else { return }
            bestScore = score
            let action: CatalogPick.Action = score >= 0.86 ? .play : .suggest
            bestPick = CatalogPick(action: action, name: name, playlist: playlist, uri: uri)
        }
        for track in tracks {
            consider(name: track.name, uri: track.uri, playlist: false,
                     score: SpeechMatch.nameScore(query, track.name))
        }
        for list in playlists {
            var score = SpeechMatch.nameScore(playlistQuery, list.name)
            if wantsPlaylist, score >= 0.8 { score = max(score, 0.9) }
            consider(name: list.name, uri: list.uri, playlist: true, score: score)
        }
        return bestPick
    }

    /// Find the best match for a spoken query and start it when the name
    /// actually resembles the query. A weak resemblance is `suggest` —
    /// "kind of blue" used to match any title that was a substring of it.
    /// Completion runs on the main queue.
    func play(_ query: String, deviceID: String? = nil,
              completion: @escaping (PlayOutcome) -> Void) {
        guard Self.isConfigured else { return completion(.failed(.notConfigured)) }
        guard Self.isAuthorized else { return completion(.failed(.notAuthorized)) }
        if Output.saved == .vera && deviceID == nil {
            return completion(.failed(.playerNotReady))
        }

        withToken { [weak self] token in
            guard let self, let token else { return completion(.failed(.network)) }
            self.search(query, token: token) { pick in
                guard let pick else { return completion(.failed(.noMatch)) }
                if pick.action == .suggest {
                    return completion(.suggest(name: pick.name, trackURI: pick.uri,
                                               context: pick.playlist ? pick.uri : nil,
                                               playlist: pick.playlist))
                }
                let uris = pick.playlist ? nil : [pick.uri]
                let context = pick.playlist ? pick.uri : nil
                self.startPlayback(uris: uris, context: context, deviceID: deviceID, token: token) { ok, err in
                    if !ok { return completion(.failed(err ?? .network)) }
                    self.startedPlayback = true
                    completion(.started(Result(name: pick.name, isPlaylist: pick.playlist)))
                }
            }
        }
    }

    /// The "yes" after a suggestion. The URIs were already resolved; playback
    /// still goes through the Web API, on Vera's device when that output is on.
    func playConfirmed(name: String, trackURI: String, context: String?, playlist: Bool,
                       deviceID: String?,
                       completion: @escaping (PlayOutcome) -> Void) {
        guard Self.isConfigured else { return completion(.failed(.notConfigured)) }
        guard Self.isAuthorized else { return completion(.failed(.notAuthorized)) }
        if Output.saved == .vera && deviceID == nil {
            return completion(.failed(.playerNotReady))
        }
        withToken { [weak self] token in
            guard let self, let token else { return completion(.failed(.network)) }
            let uris: [String]? = playlist ? nil : [trackURI]
            let contextURI = playlist ? (context ?? trackURI) : nil
            self.startPlayback(uris: uris, context: contextURI, deviceID: deviceID, token: token) { ok, err in
                if !ok { return completion(.failed(err ?? .network)) }
                self.startedPlayback = true
                completion(.started(Result(name: name, isPlaylist: playlist)))
            }
        }
    }

    /// True once she has started something through the Web API this session.
    /// The media key only reaches players on *this* machine, and the Web API
    /// starts playback on whichever device the account is active on — often a
    /// phone. Without this, "stop the music" after "play X on Spotify" pressed
    /// a key nothing was listening for.
    private(set) var startedPlayback = false

    /// Stop what she started. No-op unless she started it, so the local media
    /// key stays the answer for a Spotify the user is driving themselves.
    /// `done` reports whether the pause actually landed.
    func pause(_ done: @escaping (Bool) -> Void) {
        guard startedPlayback, Self.isAuthorized else { return done(false) }
        withToken { token in
            guard let token,
                  let url = URL(string: "https://api.spotify.com/v1/me/player/pause")
            else { return done(false) }
            var req = URLRequest(url: url)
            req.httpMethod = "PUT"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            URLSession.shared.dataTask(with: req) { [weak self] _, response, _ in
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                DispatchQueue.main.async {
                    // 404 is "nothing is playing", which is the state asked
                    // for; either way she is no longer the one playing it.
                    let ok = code == 204 || code == 202 || code == 404
                    if ok { self?.startedPlayback = false }
                    done(ok)
                }
            }.resume()
        }
    }

    /// One search for both types, then `choose`. Rows Spotify nulls out are
    /// dropped; a random first hit is not a match.
    private func search(_ query: String, token: String, done: @escaping (CatalogPick?) -> Void) {
        let enc = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? query
        guard let url = URL(string:
            "https://api.spotify.com/v1/search?q=\(enc)&type=track,playlist&limit=3")
        else { return done(nil) }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            var pick: CatalogPick?
            defer { DispatchQueue.main.async { done(pick) } }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return }

            func rows(_ key: String) -> [(name: String, uri: String)] {
                let section = json[key] as? [String: Any]
                let items = (section?["items"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
                return items.compactMap { item in
                    guard let name = item["name"] as? String, let uri = item["uri"] as? String,
                          !name.isEmpty else { return nil }
                    return (name: name, uri: uri)
                }
            }
            pick = Self.choose(query: query, tracks: rows("tracks"), playlists: rows("playlists"))
        }.resume()
    }

    // MARK: - Web API playback

    /// Start playback on the selected output. A nil device id means the current
    /// Spotify Connect device; Vera's in-app player always supplies its SDK id.
    private func startPlayback(uris: [String]?, context: String?, deviceID: String?, token: String,
                               done: @escaping (Bool, Failure?) -> Void) {
        guard let url = Self.playbackURL(deviceID: deviceID) else {
            return done(false, .network)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var body: [String: Any] = [:]
        if let context { body["context_uri"] = context }
        if let uris { body["uris"] = uris }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: req) { _, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async {
                switch code {
                case 204, 202:
                    done(true, nil)
                case 402:
                    done(false, .premiumRequired)
                case 403:
                    // "No active device found" — Spotify isn't running.
                    done(false, .noActiveDevice)
                case 401:
                    done(false, .notAuthorized)
                default:
                    done(false, .network)
                }
            }
        }.resume()
    }

    /// URL-building is separated for tests: losing Vera's device id in this
    /// string is the difference between in-app audio and surprising phone audio.
    static func playbackURL(deviceID: String?) -> URL? {
        var components = URLComponents(string: "https://api.spotify.com/v1/me/player/play")
        if let deviceID, !deviceID.isEmpty {
            components?.queryItems = [.init(name: "device_id", value: deviceID)]
        }
        return components?.url
    }

    // MARK: - Crypto helpers for PKCE

    /// SHA-256 then base64url-encode, per the PKCE spec.
    private func sha256Base64URL(_ input: String) -> String {
        let data = Data(input.utf8)
        var hash = [UInt8](repeating: 0, count: 32)
        data.withUnsafeBytes { buf in
            _ = CC_SHA256(buf.baseAddress, CC_LONG(data.count), &hash)
        }
        return Data(hash).base64URLEncodedString()
    }
}

// MARK: - Base64URL

private extension Data {
    /// Base64 URL-safe encoding (no padding, + → -, / → _) per RFC 7636.
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}