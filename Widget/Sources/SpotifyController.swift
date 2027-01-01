import AppKit
import CommonCrypto
import Foundation

/// Spotify search + playback through the Web API with user authentication.
///
/// Uses PKCE OAuth to log the user in, persists credentials in a `0600` file
/// (with one-time Keychain migration), and drives search + playback through
/// `/v1/search` and `/v1/me/player`.
final class SpotifyController: NSObject {

    // MARK: - Types

    struct Result {
        let name: String
        let isPlaylist: Bool
        let kind: Candidate.Kind

        init(name: String, isPlaylist: Bool, kind: Candidate.Kind? = nil) {
            self.name = name
            self.isPlaylist = isPlaylist
            self.kind = kind ?? (isPlaylist ? .playlist : .track)
        }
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

    enum Failure: Error, Equatable {
        case notConfigured       // no client ID set
        case notAuthorized       // user hasn't logged in yet or token revoked
        case noActiveDevice      // Spotify isn't running anywhere
        case playerNotReady      // Vera output selected, SDK not ready
        case noMatch
        case network
        case premiumRequired
    }

    struct ParsedQuery: Equatable {
        enum Kind: Equatable { case any, artist, album, track, playlist }
        var kind: Kind
        var term: String
        var artist: String?
        var raw: String
    }

    struct Candidate: Equatable {
        enum Kind: Equatable { case track, artist, album, playlist }
        var kind: Kind
        var name: String
        var artist: String
        var uri: String

        var usesContextURI: Bool { kind != .track }
        var displayName: String {
            switch kind {
            case .track, .album:
                return artist.isEmpty ? name : "\(name) by \(artist)"
            case .artist, .playlist:
                return name
            }
        }
    }

    // MARK: - Configuration

    /// Keychain account names used for one-time migration from older installs.
    static let keychainClientID = "spotify-client-id"
    static let keychainTokens = "spotify-tokens"

    /// The redirect URI's scheme. Registered in the Spotify developer dashboard
    /// and in the app's Info.plist (CFBundleURLTypes).
    static let redirectScheme = "hermes-widget"
    static let redirectURI = "hermes-widget://spotify-callback"

    /// Scopes: search, player control, playlists, and the Web Playback SDK's
    /// required `streaming` scope.
    static let scopes = "streaming user-read-playback-state user-modify-playback-state user-read-private playlist-read-private"

    private static func currentRecord() -> SpotifyTokenFile.Record? {
        SpotifyTokenFile.loadOrMigrate(
            clientIDFromKeychain: { Keychain.key(for: keychainClientID) },
            tokensJSONFromKeychain: { Keychain.key(for: keychainTokens) }
        )
    }

    /// The Spotify developer app's client ID, or nil when unset.
    static var clientID: String? {
        if let id = currentRecord()?.clientID
            .trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
            return id
        }
        // Fallback: home dotfile from older installs.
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

    /// Whether the user has entered a client ID.
    static var isConfigured: Bool { clientID != nil }

    /// Whether a refresh token is stored.
    static var isAuthorized: Bool {
        guard let tokens = storedTokens else { return false }
        return !tokens.refreshToken.isEmpty
    }

    // MARK: - Token storage

    private struct Tokens: Codable {
        var accessToken: String
        var refreshToken: String
        var expiresAt: Date
    }

    private static var storedTokens: Tokens? {
        guard let record = currentRecord(), record.hasRefreshToken else { return nil }
        return Tokens(
            accessToken: record.accessToken,
            refreshToken: record.refreshToken,
            expiresAt: record.expiresAt ?? .distantPast)
    }

    private static func saveTokens(_ tokens: Tokens) {
        var record = SpotifyTokenFile.loadRecord() ?? SpotifyTokenFile.Record(
            clientID: clientID ?? "", accessToken: "", refreshToken: "", expiresAt: nil)
        if !record.hasClientID, let id = clientID {
            record.clientID = id
        }
        record.accessToken = tokens.accessToken
        record.refreshToken = tokens.refreshToken
        record.expiresAt = tokens.expiresAt
        _ = SpotifyTokenFile.saveRecord(record)
    }

    private func invalidateTokens() {
        token = nil
        tokenExpires = .distantPast
        _ = SpotifyTokenFile.clearTokens()
    }

    // MARK: - Form URL encoding

    /// Encode `application/x-www-form-urlencoded` parameters safely (RFC 3986
    /// unreserved characters only; `+`, `&`, `=`, `%`, spaces are encoded).
    static func formEncode(_ params: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    // MARK: - In-flight token

    private var token: String?
    private var tokenExpires = Date.distantPast

    /// Fetch (or reuse) a valid user access token. Completion runs on the main queue.
    func withToken(_ done: @escaping (String?) -> Void) {
        withTokenResult { result in
            switch result {
            case .success(let access): done(access)
            case .failure: done(nil)
            }
        }
    }

    private func withTokenResult(_ done: @escaping (Swift.Result<String, Failure>) -> Void) {
        if let token, Date() < tokenExpires { return done(.success(token)) }
        guard let clientID = Self.clientID else { return done(.failure(.notConfigured)) }
        guard let tokens = Self.storedTokens, !tokens.refreshToken.isEmpty else {
            return done(.failure(.notAuthorized))
        }
        // Reuse a still-valid persisted access token on cold start.
        if !tokens.accessToken.isEmpty, Date() < tokens.expiresAt {
            self.token = tokens.accessToken
            self.tokenExpires = tokens.expiresAt
            return done(.success(tokens.accessToken))
        }

        guard let url = URL(string: "https://accounts.spotify.com/api/token") else {
            return done(.failure(.network))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.formEncode([
            ("grant_type", "refresh_token"),
            ("refresh_token", tokens.refreshToken),
            ("client_id", clientID),
        ])

        URLSession.shared.dataTask(with: req) { [weak self] data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            if code == 200, let access = json?["access_token"] as? String, !access.isEmpty {
                let ttl = json?["expires_in"] as? Double ?? 3600
                let refreshed = Tokens(
                    accessToken: access,
                    refreshToken: (json?["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tokens.refreshToken,
                    expiresAt: Date().addingTimeInterval(max(60, ttl - 60))
                )
                DispatchQueue.main.async {
                    self?.token = access
                    self?.tokenExpires = refreshed.expiresAt
                    Self.saveTokens(refreshed)
                    done(.success(access))
                }
                return
            }

            let oauthError = (json?["error"] as? String)?.lowercased() ?? ""
            let isAuthFailure = code == 400 || code == 401
                || oauthError == "invalid_grant" || oauthError == "invalid_client"
            DispatchQueue.main.async {
                if isAuthFailure {
                    self?.invalidateTokens()
                    done(.failure(.notAuthorized))
                } else {
                    done(.failure(.network))
                }
            }
        }.resume()
    }

    // MARK: - OAuth login (PKCE)

    private var pkceVerifier: String?
    private var pkceState: String?

    /// Human-readable reason when the last login attempt failed.
    private(set) var lastLoginError: String?

    /// Optional callback after a login attempt completes.
    var onLogin: ((Bool) -> Void)?

    func startLogin() {
        lastLoginError = nil
        guard let clientID = Self.clientID else {
            lastLoginError = "No Spotify Client ID is saved."
            onLogin?(false)
            return
        }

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

    func handleCallback(code: String, state: String) {
        guard let verifier = pkceVerifier, pkceState == state else {
            pkceVerifier = nil
            pkceState = nil
            lastLoginError = "Spotify login session expired or did not match. Try Spotify Login again."
            onLogin?(false)
            return
        }
        guard let clientID = Self.clientID else {
            pkceVerifier = nil
            pkceState = nil
            lastLoginError = "Spotify Client ID is missing."
            onLogin?(false)
            return
        }
        pkceVerifier = nil
        pkceState = nil

        guard let url = URL(string: "https://accounts.spotify.com/api/token") else {
            lastLoginError = "Invalid Spotify token URL."
            onLogin?(false)
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.formEncode([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", Self.redirectURI),
            ("client_id", clientID),
            ("code_verifier", verifier),
        ])

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            guard status == 200,
                  let access = json?["access_token"] as? String, !access.isEmpty,
                  let refresh = json?["refresh_token"] as? String, !refresh.isEmpty
            else {
                let reason = (json?["error_description"] as? String)
                    ?? (json?["error"] as? String)
                    ?? error?.localizedDescription
                    ?? "Spotify returned HTTP \(status)."
                DispatchQueue.main.async {
                    self?.lastLoginError = reason
                    self?.onLogin?(false)
                }
                return
            }
            let ttl = json?["expires_in"] as? Double ?? 3600
            let tokens = Tokens(
                accessToken: access,
                refreshToken: refresh,
                expiresAt: Date().addingTimeInterval(max(60, ttl - 60))
            )
            DispatchQueue.main.async {
                self?.token = access
                self?.tokenExpires = tokens.expiresAt
                self?.lastLoginError = nil
                Self.saveTokens(tokens)
                self?.onLogin?(true)
            }
        }.resume()
    }

    func handleURL(_ url: URL) {
        guard url.scheme == Self.redirectScheme else { return }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let items = comps?.queryItems ?? []
        if let oauthError = items.first(where: { $0.name == "error" })?.value {
            pkceVerifier = nil
            pkceState = nil
            let desc = items.first(where: { $0.name == "error_description" })?.value
            lastLoginError = desc ?? (oauthError == "access_denied"
                ? "Spotify authorization was cancelled."
                : "Spotify login failed (\(oauthError)).")
            onLogin?(false)
            return
        }
        guard let code = items.first(where: { $0.name == "code" })?.value,
              let state = items.first(where: { $0.name == "state" })?.value,
              !code.isEmpty, !state.isEmpty
        else {
            pkceVerifier = nil
            pkceState = nil
            lastLoginError = "Spotify callback was missing authorization parameters."
            onLogin?(false)
            return
        }
        handleCallback(code: code, state: state)
    }

    // MARK: - Query parsing & candidate ranking

    /// Parse a spoken/typed music query into an intent kind (artist, album,
    /// track, playlist, or any), primary term, and optional artist qualifier.
    static func parseQuery(_ raw: String) -> ParsedQuery {
        var s = raw.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))

        if s.hasSuffix(" please") {
            s = String(s.dropLast(" please".count)).trimmingCharacters(in: .whitespaces)
        }
        if let r = s.range(of: " on spotify", options: .backwards) {
            s = String(s[s.startIndex..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
        }

        let leadingVerbs = [
            "play some ", "play me ", "play ", "put on ", "start ", "listen to ",
            "search spotify for ", "search for ", "find me ", "find "
        ]
        for verb in leadingVerbs where s.hasPrefix(verb) {
            s = String(s.dropFirst(verb.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))

        func clean(_ text: String) -> String {
            text.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))
        }

        func stripLeadingThe(_ text: String) -> String {
            text.hasPrefix("the ") ? String(text.dropFirst(4)) : text
        }

        // 1. Playlist intent: "the X playlist", "my X playlist", "X playlist", "playlist X"
        if s.hasSuffix(" playlist") {
            var name = clean(String(s.dropLast(" playlist".count)))
            for p in ["my ", "the ", "a "] where name.hasPrefix(p) {
                name = clean(String(name.dropFirst(p.count)))
                break
            }
            if !name.isEmpty {
                return ParsedQuery(kind: .playlist, term: name, artist: nil, raw: s)
            }
        }
        for p in ["the playlist ", "my playlist ", "playlist "] where s.hasPrefix(p) {
            let name = clean(String(s.dropFirst(p.count)))
            if !name.isEmpty {
                return ParsedQuery(kind: .playlist, term: name, artist: nil, raw: s)
            }
        }

        // 2. Artist intent: "music by X", "songs by X", "artist X", "by X"
        let artistPrefixes = [
            "some music by ", "music by ", "songs by ", "tracks by ",
            "something by ", "anything by ", "the artist ", "artist ", "by "
        ]
        for p in artistPrefixes where s.hasPrefix(p) {
            let name = clean(String(s.dropFirst(p.count)))
            if !name.isEmpty {
                return ParsedQuery(kind: .artist, term: name, artist: nil, raw: s)
            }
        }

        // 3. Album intent: "the album X by Y", "album X", "X album"
        for p in ["the album ", "album "] where s.hasPrefix(p) {
            let rest = clean(String(s.dropFirst(p.count)))
            if let r = rest.range(of: " by ", options: .backwards) {
                let title = clean(String(rest[..<r.lowerBound]))
                let artist = clean(String(rest[r.upperBound...]))
                if !title.isEmpty && !artist.isEmpty {
                    return ParsedQuery(kind: .album, term: title, artist: artist, raw: s)
                }
            }
            if !rest.isEmpty {
                return ParsedQuery(kind: .album, term: rest, artist: nil, raw: s)
            }
        }
        if s.hasSuffix(" album") {
            let rest = clean(stripLeadingThe(String(s.dropLast(" album".count))))
            if !rest.isEmpty {
                return ParsedQuery(kind: .album, term: rest, artist: nil, raw: s)
            }
        }

        // 4. Track/Song intent: "the song X by Y", "song X", "track X"
        for p in ["the song ", "song ", "the track ", "track "] where s.hasPrefix(p) {
            let rest = clean(String(s.dropFirst(p.count)))
            if let r = rest.range(of: " by ", options: .backwards) {
                let title = clean(String(rest[..<r.lowerBound]))
                let artist = clean(String(rest[r.upperBound...]))
                if !title.isEmpty && !artist.isEmpty {
                    return ParsedQuery(kind: .track, term: title, artist: artist, raw: s)
                }
            }
            if !rest.isEmpty {
                return ParsedQuery(kind: .track, term: rest, artist: nil, raw: s)
            }
        }

        // 5. General "X by Y" -> track (or album) X by artist Y
        if let r = s.range(of: " by ", options: .backwards) {
            let title = clean(String(s[..<r.lowerBound]))
            let artist = clean(String(s[r.upperBound...]))
            if !title.isEmpty && !artist.isEmpty {
                return ParsedQuery(kind: .track, term: title, artist: artist, raw: s)
            }
        }

        // 6. Bare query
        return ParsedQuery(kind: .any, term: s, artist: nil, raw: s)
    }

    // MARK: - Search and play

    enum PlayOutcome {
        case started(Result)
        case suggest(name: String, uri: String, context: String?, playlist: Bool, kind: Candidate.Kind)
        case failed(Failure)
    }

    struct CatalogPick: Equatable {
        enum Action: Equatable { case play, suggest }
        var action: Action
        var name: String
        var playlist: Bool
        var kind: Candidate.Kind
        var uri: String

        var usesContextURI: Bool { kind != .track }
    }

    /// Backwards-compatible convenience overload for track+playlist ranking.
    static func choose(query: String,
                       tracks: [(name: String, uri: String)],
                       playlists: [(name: String, uri: String)]) -> CatalogPick? {
        choose(
            query: query,
            tracks: tracks.map { Candidate(kind: .track, name: $0.name, artist: "", uri: $0.uri) },
            artists: [],
            albums: [],
            playlists: playlists.map { Candidate(kind: .playlist, name: $0.name, artist: "", uri: $0.uri) }
        )
    }

    /// Intent-aware candidate ranker across artists, albums, tracks, and playlists.
    /// Confident matches (>= 0.78) play immediately without a yes/no prompt;
    /// weaker matches (0.70..<0.78) return `.suggest`.
    static func choose(query: String,
                       tracks: [Candidate],
                       artists: [Candidate],
                       albums: [Candidate],
                       playlists: [Candidate]) -> CatalogPick? {
        let parsed = parseQuery(query)
        guard !parsed.term.isEmpty else { return nil }

        var bestScore = 0.0
        var bestPick: CatalogPick?

        func consider(_ candidate: Candidate, rawScore: Double, boost: Double = 0) {
            guard rawScore >= 0.70 else { return }
            let total = rawScore + boost
            guard total > bestScore else { return }
            bestScore = total
            let action: CatalogPick.Action = rawScore >= 0.78 || total >= 0.85 ? .play : .suggest
            bestPick = CatalogPick(
                action: action,
                name: candidate.displayName,
                playlist: candidate.kind == .playlist,
                kind: candidate.kind,
                uri: candidate.uri
            )
        }

        // Artists
        if parsed.artist == nil {
            for artist in artists {
                let s = SpeechMatch.nameScore(parsed.term, artist.name)
                let boost: Double
                switch parsed.kind {
                case .artist: boost = 0.18
                case .any: boost = s >= 0.90 ? 0.08 : 0.0
                default: boost = -0.05
                }
                consider(artist, rawScore: s, boost: boost)
            }
        }

        // Albums
        for album in albums {
            let titleScore = SpeechMatch.nameScore(parsed.term, album.name)
            if let wantedArtist = parsed.artist {
                let artistScore = SpeechMatch.nameScore(wantedArtist, album.artist)
                if titleScore >= 0.70 && artistScore >= 0.70 {
                    let combined = titleScore * 0.65 + artistScore * 0.35
                    let boost = parsed.kind == .album ? 0.18 : 0.05
                    consider(album, rawScore: combined, boost: boost)
                }
            } else {
                let boost: Double
                switch parsed.kind {
                case .album: boost = 0.18
                case .any: boost = titleScore >= 0.90 ? 0.04 : 0.0
                default: boost = 0.0
                }
                consider(album, rawScore: titleScore, boost: boost)
            }
        }

        // Tracks
        for track in tracks {
            let titleScore = SpeechMatch.nameScore(parsed.term, track.name)
            if let wantedArtist = parsed.artist {
                let artistScore = SpeechMatch.nameScore(wantedArtist, track.artist)
                if titleScore >= 0.70 && artistScore >= 0.70 {
                    let combined = titleScore * 0.65 + artistScore * 0.35
                    let boost = parsed.kind == .track ? 0.16 : 0.10
                    consider(track, rawScore: combined, boost: boost)
                } else if titleScore >= 0.88 && track.artist.isEmpty {
                    consider(track, rawScore: titleScore, boost: 0.0)
                }
            } else {
                if titleScore >= 0.70 {
                    let boost = parsed.kind == .track ? 0.14 : 0.0
                    consider(track, rawScore: titleScore, boost: boost)
                } else if !track.artist.isEmpty, parsed.kind == .artist || parsed.kind == .any {
                    // Fallback: user named an artist and Spotify returned their tracks.
                    let artistScore = SpeechMatch.nameScore(parsed.term, track.artist)
                    if artistScore >= 0.86 {
                        consider(track, rawScore: artistScore * 0.85, boost: parsed.kind == .artist ? 0.02 : -0.02)
                    }
                }
            }
        }

        // Playlists
        if parsed.artist == nil {
            for list in playlists {
                let s = SpeechMatch.nameScore(parsed.term, list.name)
                let boost = parsed.kind == .playlist ? 0.20 : 0.0
                consider(list, rawScore: s, boost: boost)
            }
        }

        return bestPick
    }

    /// Find the best match for a spoken query and start playback.
    func play(_ query: String, deviceID: String? = nil,
              completion: @escaping (PlayOutcome) -> Void) {
        guard Self.isConfigured else { return completion(.failed(.notConfigured)) }
        guard Self.isAuthorized else { return completion(.failed(.notAuthorized)) }
        if Output.saved == .vera && deviceID == nil {
            return completion(.failed(.playerNotReady))
        }

        withTokenResult { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let err):
                return completion(.failed(err))
            case .success(let token):
                self.searchWithFallback(query, token: token) { pick in
                    guard let pick else { return completion(.failed(.noMatch)) }
                    if pick.action == .suggest {
                        return completion(.suggest(
                            name: pick.name,
                            uri: pick.uri,
                            context: pick.usesContextURI ? pick.uri : nil,
                            playlist: pick.playlist,
                            kind: pick.kind
                        ))
                    }
                    let uris = pick.usesContextURI ? nil : [pick.uri]
                    let context = pick.usesContextURI ? pick.uri : nil
                    self.startPlayback(uris: uris, context: context, deviceID: deviceID, token: token) { ok, err in
                        if !ok { return completion(.failed(err ?? .network)) }
                        self.startedPlayback = true
                        completion(.started(Result(name: pick.name, isPlaylist: pick.playlist, kind: pick.kind)))
                    }
                }
            }
        }
    }

    /// Confirm a weak suggestion.
    func playConfirmed(name: String, trackURI: String, context: String?, playlist: Bool,
                       deviceID: String?,
                       completion: @escaping (PlayOutcome) -> Void) {
        guard Self.isConfigured else { return completion(.failed(.notConfigured)) }
        guard Self.isAuthorized else { return completion(.failed(.notAuthorized)) }
        if Output.saved == .vera && deviceID == nil {
            return completion(.failed(.playerNotReady))
        }
        withTokenResult { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let err):
                return completion(.failed(err))
            case .success(let token):
                let isContext = context != nil || playlist
                    || trackURI.hasPrefix("spotify:artist:")
                    || trackURI.hasPrefix("spotify:album:")
                    || trackURI.hasPrefix("spotify:playlist:")
                let uris: [String]? = isContext ? nil : [trackURI]
                let contextURI = isContext ? (context ?? trackURI) : nil
                self.startPlayback(uris: uris, context: contextURI, deviceID: deviceID, token: token) { ok, err in
                    if !ok { return completion(.failed(err ?? .network)) }
                    self.startedPlayback = true
                    completion(.started(Result(name: name, isPlaylist: playlist)))
                }
            }
        }
    }

    /// True once Vera has started something through the Web API this session.
    private(set) var startedPlayback = false

    /// Stop what Vera started via the Web API.
    func pause(_ done: @escaping (Bool) -> Void) {
        guard startedPlayback, Self.isAuthorized else { return done(false) }
        withTokenResult { [weak self] result in
            guard case .success(let token) = result,
                  let url = URL(string: "https://api.spotify.com/v1/me/player/pause")
            else { return done(false) }
            var req = URLRequest(url: url)
            req.httpMethod = "PUT"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            URLSession.shared.dataTask(with: req) { [weak self] _, response, _ in
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                DispatchQueue.main.async {
                    let ok = code == 204 || code == 202 || code == 404
                    if ok { self?.startedPlayback = false }
                    done(ok)
                }
            }.resume()
        }
    }

    /// Skip to next track via Web API (no AppleScript / Automation prompt).
    func nextTrack(_ done: @escaping (Bool) -> Void) {
        playerAction(method: "POST", path: "/v1/me/player/next", done: done)
    }

    /// Skip to previous track via Web API (no AppleScript / Automation prompt).
    func previousTrack(_ done: @escaping (Bool) -> Void) {
        playerAction(method: "POST", path: "/v1/me/player/previous", done: done)
    }

    private func playerAction(method: String, path: String, done: @escaping (Bool) -> Void) {
        guard Self.isAuthorized else { return done(false) }
        withTokenResult { result in
            guard case .success(let token) = result,
                  let url = URL(string: "https://api.spotify.com\(path)")
            else { return done(false) }
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            URLSession.shared.dataTask(with: req) { _, response, _ in
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                DispatchQueue.main.async {
                    done(code == 204 || code == 202 || code == 200)
                }
            }.resume()
        }
    }

    /// Currently playing track via Web API (no AppleScript / Automation prompt).
    func currentlyPlaying(_ done: @escaping (String?) -> Void) {
        guard Self.isAuthorized else { return done(nil) }
        withTokenResult { result in
            guard case .success(let token) = result,
                  let url = URL(string: "https://api.spotify.com/v1/me/player/currently-playing")
            else { return done(nil) }
            var req = URLRequest(url: url)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            URLSession.shared.dataTask(with: req) { data, response, _ in
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                var label: String?
                if code == 200, let data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let item = json["item"] as? [String: Any],
                   let name = item["name"] as? String, !name.isEmpty {
                    let artists = (item["artists"] as? [[String: Any]])?
                        .compactMap { $0["name"] as? String }
                        .filter { !$0.isEmpty } ?? []
                    label = artists.isEmpty ? name : "\(name) by \(artists.joined(separator: ", "))"
                }
                DispatchQueue.main.async { done(label) }
            }.resume()
        }
    }

    // MARK: - Search

    private func searchWithFallback(_ query: String, token: String, done: @escaping (CatalogPick?) -> Void) {
        let parsed = Self.parseQuery(query)
        let primarySearchText: String
        if let artist = parsed.artist {
            primarySearchText = "\(parsed.term) \(artist)"
        } else {
            primarySearchText = parsed.term
        }

        searchOnce(searchText: primarySearchText, originalQuery: query, token: token) { [weak self] pick in
            if let pick { return done(pick) }
            let rawFallback = parsed.raw
            guard let self, !rawFallback.isEmpty, rawFallback != primarySearchText else {
                return done(nil)
            }
            // Unfiltered fallback with the raw normalized query before failing.
            self.searchOnce(searchText: rawFallback, originalQuery: rawFallback, token: token, done: done)
        }
    }

    private func searchOnce(searchText: String, originalQuery: String, token: String,
                            done: @escaping (CatalogPick?) -> Void) {
        var comps = URLComponents(string: "https://api.spotify.com/v1/search")
        comps?.queryItems = [
            .init(name: "q", value: searchText),
            .init(name: "type", value: "artist,album,track,playlist"),
            .init(name: "limit", value: "10"),
        ]
        guard let url = comps?.url else { return done(nil) }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: req) { data, _, _ in
            var pick: CatalogPick?
            defer { DispatchQueue.main.async { done(pick) } }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return }

            func items(_ key: String) -> [[String: Any]] {
                let section = json[key] as? [String: Any]
                return (section?["items"] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
            }

            func artistString(_ item: [String: Any]) -> String {
                let list = (item["artists"] as? [[String: Any]])?
                    .compactMap { $0["name"] as? String }
                    .filter { !$0.isEmpty } ?? []
                return list.joined(separator: ", ")
            }

            let tracks = items("tracks").compactMap { item -> Candidate? in
                guard let name = item["name"] as? String, let uri = item["uri"] as? String,
                      !name.isEmpty else { return nil }
                return Candidate(kind: .track, name: name, artist: artistString(item), uri: uri)
            }
            let artists = items("artists").compactMap { item -> Candidate? in
                guard let name = item["name"] as? String, let uri = item["uri"] as? String,
                      !name.isEmpty else { return nil }
                return Candidate(kind: .artist, name: name, artist: "", uri: uri)
            }
            let albums = items("albums").compactMap { item -> Candidate? in
                guard let name = item["name"] as? String, let uri = item["uri"] as? String,
                      !name.isEmpty else { return nil }
                return Candidate(kind: .album, name: name, artist: artistString(item), uri: uri)
            }
            let playlists = items("playlists").compactMap { item -> Candidate? in
                guard let name = item["name"] as? String, let uri = item["uri"] as? String,
                      !name.isEmpty else { return nil }
                return Candidate(kind: .playlist, name: name, artist: "", uri: uri)
            }

            pick = Self.choose(
                query: originalQuery,
                tracks: tracks,
                artists: artists,
                albums: albums,
                playlists: playlists
            )
        }.resume()
    }

    // MARK: - Web API playback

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

        URLSession.shared.dataTask(with: req) { [weak self] data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let bodyText = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            DispatchQueue.main.async {
                switch code {
                case 200, 202, 204:
                    done(true, nil)
                case 401:
                    self?.token = nil
                    self?.tokenExpires = .distantPast
                    done(false, .notAuthorized)
                case 402:
                    done(false, .premiumRequired)
                case 404:
                    done(false, .noActiveDevice)
                case 403:
                    if bodyText.localizedCaseInsensitiveContains("NO_ACTIVE_DEVICE") {
                        done(false, .noActiveDevice)
                    } else {
                        done(false, .premiumRequired)
                    }
                default:
                    done(false, .network)
                }
            }
        }.resume()
    }

    static func playbackURL(deviceID: String?) -> URL? {
        var components = URLComponents(string: "https://api.spotify.com/v1/me/player/play")
        if let deviceID, !deviceID.isEmpty {
            components?.queryItems = [.init(name: "device_id", value: deviceID)]
        }
        return components?.url
    }

    // MARK: - Crypto helpers for PKCE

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
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
