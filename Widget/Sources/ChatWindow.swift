import AppKit
import WebKit

/// The chat half: a small fixed-size window hosting the existing web UI.
///
/// The page is the repo's own `index.html`, loaded with `?widget=1` — not a
/// fork. app.js hides the portrait and body sprite in that mode and routes
/// expressions here over `window.webkit.messageHandlers.sprite` instead of
/// swapping a CSS class. 1215 lines of hand-tuned PS1 chrome stay where they are.
final class ChatWindowController: NSWindowController, WKScriptMessageHandler,
                                  WKNavigationDelegate, NSWindowDelegate {
    /// An expression arrived from the page's `detectExpression()` scan.
    var onExpression: ((String) -> Void)?
    /// The agent finished saying something. The host decides whether that is
    /// worth a speech bubble — the page cannot see whether it is on screen — and
    /// whether to read it out loud.
    var onReply: ((String) -> Void)?

    private let web: WKWebView
    private var retries = 0
    /// Fixed size. The PS1 chrome is fixed-metric in places (WIDGET_HANDOFF §7
    /// Q3), and a resizable window would need CSS work to earn nothing.
    private static let size = NSSize(width: 460, height: 620)

    init(url: URL) {
        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()
        config.userContentController = controller
        // A JS error in a window the user never opens is otherwise completely
        // silent — no console, no crash, just a sprite that stops reacting.
        controller.addUserScript(WKUserScript(source: """
          window.addEventListener('error', e => window.webkit.messageHandlers.sprite
            .postMessage({event: 'error', text: e.message + ' @ ' + e.filename + ':' + e.lineno}));
          window.addEventListener('unhandledrejection', e => window.webkit.messageHandlers
            .sprite.postMessage({event: 'error', text: 'unhandled rejection: ' + e.reason}));
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))

        // Default (persistent) data store, so localStorage keeps `hermes-cfg`,
        // the session id and the first-run flag across launches.
        web = WKWebView(frame: NSRect(origin: .zero, size: Self.size), configuration: config)
        // Matches --panel-deep, so a cold load shows the skin's own colour
        // rather than a white flash before style.css paints.
        web.underPageBackgroundColor = NSColor(red: 0.04, green: 0.09, blue: 0.28, alpha: 1)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        // Deliberately NOT .fullSizeContentView: the skin draws its own frame
        // right up to the top edge, and the traffic lights would sit on top of
        // the HERMES header. A transparent titlebar over the panel colour reads
        // as part of the chrome and costs 28pt.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Hermes"
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(red: 0.04, green: 0.09, blue: 0.28, alpha: 1)  // --panel-deep
        window.level = .floating          // stays with the sprite, above ordinary windows
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = web
        window.isReleasedWhenClosed = false

        super.init(window: window)

        window.delegate = self
        controller.add(self, name: "sprite")
        web.navigationDelegate = self
        load(url)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Loaded at launch and kept loaded while hidden, so opening the chat is
    /// instant and a reply that lands while it is closed still reaches the
    /// sprite. (A page mid-stream stays awake; an idle one gets suspended —
    /// which is why proactive push lives in PushClient rather than here.)
    private func load(_ url: URL) {
        web.load(URLRequest(url: url))
    }

    func reload() { web.reload() }

    /// Show a message the host received on the agent's behalf. Runs when the
    /// page next gets the chance — a suspended page executes this on resume,
    /// which is fine: the bubble has already told the user, and the message is
    /// in the log by the time they open the window to read it.
    func deliverPush(_ text: String) {
        guard let json = try? JSONSerialization.data(withJSONObject: [text]),
              let literal = String(data: json, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.hermesPush && window.hermesPush(\(literal)[0])")
    }

    /// Point the page at another character, keeping its portrait in step with
    /// the desktop sprite.
    ///
    /// Goes through app.js's own `applyCharacter` rather than poking the CSS
    /// variables from here: that one function already knows the annoyed/angry
    /// filename mismatch and the idle-strip special case, and duplicating that
    /// knowledge in Swift is how the two drift apart. The localStorage write is
    /// what `/character` does too, so a page reload keeps the menu's choice.
    func setCharacter(_ name: String) {
        guard let json = try? JSONSerialization.data(withJSONObject: [name]),
              let literal = String(data: json, encoding: .utf8) else { return }
        web.evaluateJavaScript("""
          (function (n) {
            localStorage.setItem('hermes-character', n);
            if (typeof applyCharacter === 'function') applyCharacter(n);
          })(\(literal)[0])
        """)
    }

    /// Put text in the message box without sending it — a dropped file's path,
    /// which is the start of a sentence, not the whole of one.
    func insert(_ text: String) {
        guard let json = try? JSONSerialization.data(withJSONObject: [text]),
              let literal = String(data: json, encoding: .utf8) else { return }
        web.evaluateJavaScript("""
          (function (t) {
            const input = document.getElementById('input');
            if (!input) return;
            input.value = input.value ? input.value.replace(/\\s*$/, ' ') + t : t + ' ';
            input.dispatchEvent(new Event('input'));   // the auto-resize listens for it
            input.focus();
            input.setSelectionRange(input.value.length, input.value.length);
          })(\(literal)[0])
        """)
    }

    /// Say something in the log as the app rather than as either party — the
    /// same channel `/backend` and `/character` report through, reused so a
    /// change made from the menu reads identically to one made by command.
    func system(_ text: String) {
        guard let json = try? JSONSerialization.data(withJSONObject: [text]),
              let literal = String(data: json, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.appendSystemMsg && appendSystemMsg(\(literal)[0])")
    }

    /// Say something as the user. Typed into the real input and submitted, so
    /// slash commands, history, streaming and the expression scan all behave
    /// exactly as they do from the keyboard.
    func send(_ text: String) {
        guard let json = try? JSONSerialization.data(withJSONObject: [text]),
              let literal = String(data: json, encoding: .utf8) else { return }
        web.evaluateJavaScript("""
          (function (t) {
            const input = document.getElementById('input');
            const form = document.getElementById('input-form');
            if (!input || !form) return;
            input.value = t;
            form.requestSubmit();
          })(\(literal)[0])
        """)
    }

    // MARK: - Visibility

    var isShown: Bool { window?.isVisible ?? false }

    func show(besideSprite spriteFrame: NSRect) {
        guard let window else { return }
        position(beside: spriteFrame)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        web.evaluateJavaScript("document.getElementById('input')?.focus()")
    }

    func hide() { window?.orderOut(nil) }

    func toggle(besideSprite spriteFrame: NSRect) {
        isShown ? hide() : show(besideSprite: spriteFrame)
    }

    /// Beside the sprite, bottoms aligned, flipping to her other side rather
    /// than running off the screen edge she is parked against.
    private func position(beside sprite: NSRect) {
        guard let window else { return }
        let visible = (NSScreen.screens.first { $0.frame.intersects(sprite) } ?? NSScreen.main)?
            .visibleFrame ?? .zero
        let gap: CGFloat = 12
        let size = window.frame.size

        var x = sprite.maxX + gap
        if x + size.width > visible.maxX { x = sprite.minX - gap - size.width }
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)

        let y = min(max(sprite.minY, visible.minY + 8), visible.maxY - size.height - 8)
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // MARK: - Bridge

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let payload = message.body as? [String: Any] else { return }
        if let expr = payload["expr"] as? String {
            onExpression?(expr)
        }
        switch payload["event"] as? String {
        case "reply": onReply?(payload["text"] as? String ?? "")
        case "error": NSLog("chat page error: %@", payload["text"] as? String ?? "")
        default: break
        }
    }

    // MARK: - Delegates

    /// The red button hides rather than closes: tearing down the web view would
    /// drop the conversation, the push subscription and the warm page.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        retries = 0
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        // serve.py may still be binding its port on a cold launch. Retry a few
        // times to cover that, then stop — a genuinely dead proxy is not going
        // to be fixed by a reload loop running for the life of the app.
        guard retries < 5, let url = (error as NSError)
            .userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView.url else { return }
        retries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.web.load(URLRequest(url: url))
        }
    }
}
