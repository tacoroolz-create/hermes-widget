import AppKit

/// Pauses and resumes whatever is playing — Music, Spotify, Podcasts — and
/// drives track controls for the app that owns the audio.
///
/// Two layers, least-coupled first:
///
/// 1. **Media key simulation** for pause/resume. The system media play/pause
///    key is what a headphone button sends; every player honors it, and no
///    app has to be named or running. `CGEvent` posts it; `NX_KEYTYPE_PLAY`
///    is the key code (16). Best-effort — it works on most macOS versions,
///    and when it doesn't, nothing breaks.
///
/// 2. **AppleScript** for track controls (`next`, `previous`, `name of
///    current track`). That needs a named app, so it picks whichever of
///    Music or Spotify is running. AppleScript triggers a one-time
///    Automation permission prompt per app, which is normal and fine.
final class MediaController {
    /// True between a `pause()` and its matching `resume()`. The media key is
    /// a toggle, so a blind `resume()` when nothing was paused would start
    /// playback instead of ending it.
    private var wasPaused = false

    // MARK: - Pause / Resume (media key)

    /// Simulate the system play/pause key. Every media app treats this as
    /// "pause if playing, play if paused" — the same button headphone remotes
    /// use. We call it `pause()` because that is the only direction we ever
    /// fire blind; `resume()` checks `wasPaused` first.
    func pause() {
        // Guard against double-pause: the media key is a toggle, so a
        // second pause() would resume playback while wasPaused stays true,
        // and the matching resume() would then pause it — the opposite
        // of what was intended.
        guard !wasPaused else { return }
        sendMediaKey()
        wasPaused = true
    }

    /// Resume only if `pause()` actually paused something. Sending the key
    /// when nothing was paused would start playback in a silent room.
    func resume() {
        guard wasPaused else { return }
        sendMediaKey()
        wasPaused = false
    }

    /// Post the NX_KEYTYPE_PLAY (16) key down + up. Media keys are not
    /// keyboard events — 16 as a virtualKey would be the letter 'y'. They
    /// travel as system-defined NSEvents (subtype 8) with the key type and
    /// press state packed into data1, the same event a headphone button sends.
    private func sendMediaKey() {
        let NX_KEYTYPE_PLAY: Int32 = 16
        func post(down: Bool) {
            let keyState: Int32 = down ? 0x0A : 0x0B  // key down / key up
            let data1 = Int((NX_KEYTYPE_PLAY << 16) | (keyState << 8))
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00),
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
        post(down: true)
        post(down: false)
    }

    /// A deliberate, spoken "pause the music". If the wake-word duck already
    /// paused playback, just cancel the pending auto-resume — sending the key
    /// again would resume it. Otherwise send the key.
    func userPause() {
        if wasPaused { wasPaused = false } else { sendMediaKey() }
    }

    /// A deliberate, spoken "resume the music". Always sends the key, and
    /// clears the duck bookkeeping so a later auto-resume stays a no-op.
    func userResume() {
        sendMediaKey()
        wasPaused = false
    }

    // MARK: - Track controls (AppleScript)

    /// Next track in whichever player is running.
    func nextTrack() {
        guard let app else { return }
        runAppleScript("tell application \"\(app)\" to next track")
    }

    /// Previous track in whichever player is running.
    func previousTrack() {
        guard let app else { return }
        runAppleScript("tell application \"\(app)\" to previous track")
    }

    /// What's playing right now, or nil if nothing is. Used to answer
    /// "what's playing" by speaking the track name.
    func currentTrack() -> String? {
        guard let app else { return nil }
        return runAppleScript("tell application \"\(app)\" to get name of current track")
    }

    // MARK: - Helpers

    /// Which media app to talk to. Prefers Spotify if it's running, then
    /// Music. Uses `NSWorkspace` rather than AppleScript so an absent app
    /// isn't launched by the query — `tell application "Music"` would open
    /// Music if it wasn't running, which is not what "next track" should do.
    /// Podcasts honors the media key but has no AppleScript dictionary worth
    /// speaking of, so it is not named here.
    private var app: String? {
        let running = NSWorkspace.shared.runningApplications
        if running.contains(where: { $0.bundleIdentifier == "com.spotify.client" }) {
            return "Spotify"
        }
        if running.contains(where: { $0.bundleIdentifier == "com.apple.Music" }) {
            return "Music"
        }
        return nil
    }

    /// Run an AppleScript snippet and return its string result, or nil on any
    /// failure. Every caller treats failure as "nothing happened" — the
    /// permission prompt is the only loud part, and it fires once per app.
    @discardableResult
    private func runAppleScript(_ source: String) -> String? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        let output = script.executeAndReturnError(&error)
        if error != nil { return nil }
        return output.stringValue
    }
}