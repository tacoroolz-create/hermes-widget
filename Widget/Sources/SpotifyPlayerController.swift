import AppKit
import WebKit

/// Owns Vera's dedicated Spotify Web Playback SDK page. This is deliberately
/// not the chat webview: chat reloads and WebKit suspension must not kill audio.
/// Tokens arrive from SpotifyController's Keychain-backed refresh flow and are
/// never written into the HTML, localStorage, or logs.
final class SpotifyPlayerController: NSObject, WKScriptMessageHandler,
                                     WKNavigationDelegate, NSWindowDelegate {
    typealias TokenProvider = (@escaping (String?) -> Void) -> Void

    var onChange: ((SpotifyPlayerState) -> Void)?
    var deviceID: String? { model.deviceID }
    var state: SpotifyPlayerState { model }
    var hasPlaybackControl: Bool { model.status == .ready && model.currentTrack != nil }
    var displayTrack: String? { model.displayTrack }
    var isPlaying: Bool { model.isPlaying }

    private let playerURL: URL
    private let tokenProvider: TokenProvider
    private var model = SpotifyPlayerState()
    private var duckState = SpotifyDuckState()
    private var web: WKWebView?
    private var window: NSWindow?

    init(playerURL: URL, tokenProvider: @escaping TokenProvider) {
        self.playerURL = playerURL
        self.tokenProvider = tokenProvider
    }

    /// Show the small native player window. Its Enable Audio button supplies a
    /// real user gesture; closing it moves the page offscreen rather than
    /// suspending a player that may currently be producing audio.
    func show() {
        if window == nil {
            buildWindow()
        } else if [SpotifyPlayerState.Status.idle, .failed, .offline].contains(model.status) {
            // A successful re-login or a reconnect after offline must create a
            // fresh SDK session; merely reopening the old page changes nothing.
            model.begin()
            onChange?(model)
            web?.reload()
        }
        guard let window else { return }
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Disconnect only when the user deliberately returns to remote output.
    func stop() {
        web?.evaluateJavaScript("window.veraStopPlayer && window.veraStopPlayer()")
        window?.orderOut(nil)
        model = SpotifyPlayerState()
        duckState.clearForExplicitPlaybackControl()
        onChange?(model)
    }

    // MARK: - Playback and wake-word ducking

    /// Web API success precedes the SDK state event; remember playback now so
    /// an immediate wake word can still pause the newly started track.
    func notePlaybackStarted(track: String) {
        model.notePlaybackStarted(track: track)
        duckState.clearForExplicitPlaybackControl()
        onChange?(model)
    }

    /// Called on every full wake match, independent of the user's ducking
    /// preference at the later resume point (matching MediaController).
    func duck() {
        if duckState.duck(isPlaying: model.isPlaying) { command("pause") }
    }

    /// Safe to call unconditionally after speech. It resumes only if duck()
    /// actually paused a playing SDK track and the user did not countermand it.
    func unduck() {
        if duckState.unduck() { command("resume") }
    }

    /// Deliberate pause wins over a pending wake resume and is not a toggle.
    func userPause() {
        if duckState.userPause(wasPlaying: model.isPlaying) { command("pause") }
    }

    func userResume() {
        duckState.clearForExplicitPlaybackControl()
        command("resume")
    }

    func next() { skip("next") }
    func previous() { skip("previous") }

    private func skip(_ commandName: String) {
        let resumeAfter = duckState.isDucked || model.isPlaying
        duckState.clearForExplicitPlaybackControl()
        command(commandName)
        // JavaScript serializes SDK calls, so resume cannot overtake the skip.
        if resumeAfter { command("resume") }
    }

    @discardableResult
    func setVolume(percent: Int) -> Int {
        let clamped = max(0, min(100, percent))
        command("volume", value: Double(clamped) / 100)
        return clamped
    }

    private func command(_ name: String, value: Double? = nil) {
        guard let data = try? JSONSerialization.data(withJSONObject: [name]),
              let literal = String(data: data, encoding: .utf8) else { return }
        let argument = value.map { String($0) } ?? "undefined"
        web?.evaluateJavaScript(
            "window.veraPlayerCommand && window.veraPlayerCommand(\(literal)[0], \(argument))")
    }

    private func buildWindow() {
        model.begin()
        onChange?(model)

        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()
        config.userContentController = controller
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 460, height: 250),
                            configuration: config)
        web.navigationDelegate = self
        controller.add(self, name: "spotifyPlayer")
        self.web = web

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 250),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Vera Spotify Player"
        window.contentView = web
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        web.load(URLRequest(url: playerURL))
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // An offscreen ordered-front window remains alive to WebKit. Closing a
        // visible player therefore means "hide the controls," not "stop audio."
        sender.setFrameOrigin(CGPoint(x: -100_000, y: -100_000))
        sender.orderFront(nil)
        return false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        tokenProvider { [weak self] token in
            if let token {
                self?.call("startVeraPlayer", value: token)
            } else {
                self?.call("veraPlayerError", value: "Log in through Agent > Spotify Login to enable Vera's player.")
            }
        }
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == "spotifyPlayer", let event = message.body as? [String: Any] else { return }
        if event["event"] as? String == "token" {
            tokenProvider { [weak self] token in
                self?.call("receiveSpotifyToken", value: token ?? "")
            }
            return
        }
        if event["event"] as? String == "ready", model.status != .ready {
            duckState.clearForExplicitPlaybackControl()
        }
        model.apply(event)
        onChange?(model)
    }

    /// Serialize values as JSON rather than interpolating raw token text into
    /// JavaScript. The same helper is safe for error strings and device events.
    private func call(_ function: String, value: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let literal = String(data: data, encoding: .utf8) else { return }
        web?.evaluateJavaScript("window.\(function) && window.\(function)(\(literal)[0])")
    }
}
