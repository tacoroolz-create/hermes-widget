import Foundation

/// Pure state for the native Spotify Web Playback SDK bridge. Kept free of
/// WebKit so connection, playback, and recovery transitions can be tested.
struct SpotifyPlayerState {
    enum Status: String {
        case idle, connecting, ready, offline, failed
    }

    private(set) var status: Status = .idle
    private(set) var deviceID: String?
    private(set) var detail = "Not connected"
    private(set) var activated = false
    private(set) var isPlaying = false
    private(set) var currentTrack: String?
    private(set) var currentArtist: String?

    var displayTrack: String? {
        guard let currentTrack else { return nil }
        guard let currentArtist, !currentArtist.isEmpty else { return currentTrack }
        return "\(currentTrack) by \(currentArtist)"
    }

    mutating func begin() {
        status = .connecting
        detail = "Connecting Vera's player"
        deviceID = nil
        activated = false
        isPlaying = false
        currentTrack = nil
        currentArtist = nil
    }

    /// The Web API confirms playback before the SDK's first state event arrives.
    /// Recording it here closes the short gap where a wake word would not duck.
    mutating func notePlaybackStarted(track: String) {
        currentTrack = track
        currentArtist = nil
        isPlaying = true
        detail = "Playing in Vera"
    }

    mutating func apply(_ event: [String: Any]) {
        switch event["event"] as? String {
        case "connecting":
            status = .connecting
            detail = "Connecting to Spotify"
        case "ready":
            let id = (event["device_id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return }
            deviceID = id
            status = .ready
            detail = activated ? "Vera is ready to play" : "Connected — enable audio once"
        case "activated":
            activated = true
            if status == .ready { detail = "Vera is ready to play" }
        case "not_ready", "error":
            deviceID = nil
            status = event["event"] as? String == "not_ready" ? .offline : .failed
            isPlaying = false
            currentTrack = nil
            currentArtist = nil
            if status == .offline {
                detail = "Vera's player went offline"
            } else {
                let message = (event["message"] as? String ?? "Spotify player error")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                detail = message.isEmpty ? "Spotify player error" : message
            }
        case "command_error":
            // A skipped empty queue or rejected resume does not mean the SDK is
            // offline. Preserve its ready device id and let playback continue.
            detail = (event["message"] as? String ?? "Spotify command failed")
        case "state":
            if let paused = event["paused"] as? Bool {
                isPlaying = !paused
                detail = paused ? "Paused in Vera" : "Playing in Vera"
            }
            if let track = event["track"] as? String {
                currentTrack = track.isEmpty ? nil : track
            }
            if let artist = event["artist"] as? String {
                currentArtist = artist.isEmpty ? nil : artist
            }
        default:
            break
        }
    }
}

/// Ducking is independent from the SDK's `paused` flag. Pausing changes that
/// flag immediately, but we still need to remember WHY it changed until Vera
/// finishes speaking. A deliberate pause clears the pending resume forever.
struct SpotifyDuckState {
    private(set) var isDucked = false
    private(set) var userPaused = false

    /// Returns true only when the caller should send an SDK pause command.
    mutating func duck(isPlaying: Bool) -> Bool {
        guard isPlaying, !isDucked, !userPaused else { return false }
        isDucked = true
        return true
    }

    /// Returns true only when this duck should cause an SDK resume command.
    mutating func unduck() -> Bool {
        guard isDucked else { return false }
        isDucked = false
        return !userPaused
    }

    /// A user pause during a wake duck must not send another toggle and must
    /// cancel the pending resume. Otherwise the music restarts after "Paused."
    mutating func userPause(wasPlaying: Bool) -> Bool {
        if isDucked {
            isDucked = false
            userPaused = true
            return false
        }
        userPaused = true
        return wasPlaying
    }

    mutating func clearForExplicitPlaybackControl() {
        isDucked = false
        userPaused = false
    }
}
