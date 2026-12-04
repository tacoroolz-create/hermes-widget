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

    /// Keychain kinds. The client ID is public and harmless, but storing it
    /// alongside the tokens keeps the setup to one menu item.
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
        let id = Keychain.key(for: keychainClientID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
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

    /// Tokens persisted in the Keychain as JSON. The access token expires in
    /// about an hour; the refresh token has no expiry. Both travel together
    /// because the refresh is useless without knowing which client ID to
    /// present it to.
    private struct Tokens: Codable {
        var accessToken: String
        var refreshToken: String
        var expiresAt: Date
    }

    private static var storedTokens: Tokens? {
        let raw = Keychain.key(for: keychainTokens)
        guard !raw.isEmpty else { return nil }
        guard let data = raw.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Tokens.self, from: data)
    }

    private static func saveTokens(_ tokens: Tokens) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(tokens) else { return }
        Keychain.setKey(String(decoding: data, as: UTF8.self), for: keychainTokens)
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

    /// Find the best match for a spoken query and start it on the user's
    /// active Spotify device. Completion runs on the main queue.
    func play(_ query: String, deviceID: String? = nil,
              completion: @escaping (Swift.Result<Result, Failure>) -> Void) {
        guard Self.isConfigured else { return completion(.failure(.notConfigured)) }
        guard Self.isAuthorized else { return completion(.failure(.notAuthorized)) }
        if Output.saved == .vera && deviceID == nil {
            return completion(.failure(.playerNotReady))
        }

        withToken { [weak self] token in
            guard let self, let token else { return completion(.failure(.network)) }
            self.search(query, token: token) { hit in
                guard let hit else { return completion(.failure(.noMatch)) }
                switch hit {
                case .track(let name, let uri):
                    self.startPlayback(uris: [uri], context: nil, deviceID: deviceID, token: token) { ok, err in
                        if !ok { return completion(.failure(err ?? .network)) }
                        self.startedPlayback = true
                        completion(.success(Result(name: name, isPlaylist: false)))
                    }
                case .playlist(let name, let uri):
                    self.startPlayback(uris: nil, context: uri, deviceID: deviceID, token: token) { ok, err in
                        if !ok { return completion(.failure(err ?? .network)) }
                        self.startedPlayback = true
                        completion(.success(Result(name: name, isPlaylist: true)))
                    }
                }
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

    private enum Hit {
        case track(name: String, uri: String)
        case playlist(name: String, uri: String)
    }

    /// One search for both types, then pick. A named song should be the track;
    /// anything vaguer is almost always better served by a playlist.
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