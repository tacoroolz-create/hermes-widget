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
    var onReply: ((String, String?) -> Void)?
    /// A real model-bound user turn, and then the completed pair. These feed
    /// Vera's native memory rather than creating a second store in the page.
    var onMemoryUser: ((String) -> Void)?
    var onMemoryTurn: ((String, String) -> Void)?
    var onMemoryNew: (() -> Void)?
    /// Explicit /imagine from the page. Proactive proposals use MemoryEngine.
    var onGenerateImage: ((String) -> Void)?
    /// Native Vera City transcript. The web page stays loaded as the
    /// conversation engine; these lines are what the split window shows.
    var onUserLine: ((String) -> Void)?
    var onSystemLine: ((String) -> Void)?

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

    deinit {
        // The user content controller retains its message handler, which is
        // this object, which retains the web view. Drop the handler so the
        // window can actually go away.
        web.configuration.userContentController.removeScriptMessageHandler(forName: "sprite")
    }

    /// Loaded at launch and kept loaded while hidden, so opening the chat is
    /// instant and a reply that lands while it is closed still reaches the
    /// sprite. (A page mid-stream stays awake; an idle one gets suspended —
    /// which is why proactive push lives in PushClient rather than here.)
    private func load(_ url: URL) {
        web.load(URLRequest(url: url))
    }

    func reload() { web.reload() }

    /// Cancel a reply that is still coming. Presses the page's own STOP — the
    /// send button doubles as it mid-stream — rather than reaching for the
    /// AbortController, which is module-scoped and never lands on `window`.
    /// Silencing her voice is not enough on its own: the stream would finish
    /// regardless and be read out the moment it landed.
    func stopStream() {
        web.evaluateJavaScript("""
          (function () {
            const btn = document.getElementById('send-btn');
            if (btn && btn.textContent === 'STOP') btn.click();
          })()
        """)
    }

    /// Show a message the host received on the agent's behalf. Runs when the
    /// page next gets the chance — a suspended page executes this on resume,
    /// which is fine: the bubble has already told the user, and the message is
    /// in the log by the time they open the window to read it.
    func deliverPush(_ text: String) {
        guard let json = try? JSONSerialization.data(withJSONObject: [text]),
              let literal = String(data: json, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.hermesPush && window.hermesPush(\(literal)[0])")
    }

    /// Run only when the page is loaded and no model reply is streaming. A
    /// memory opening is a conversation start, not an interruption that should
    /// interleave itself with an answer already on its way.
    func ifReadyForOpening(_ done: @escaping (Bool) -> Void) {
        web.evaluateJavaScript("""
          (function () {
            return document.readyState === 'complete'
              && typeof window.hermesPush === 'function'
              && document.getElementById('send-btn')?.textContent !== 'STOP';
          })()
        """) { result, _ in
            DispatchQueue.main.async { done(result as? Bool == true) }
        }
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

    /// Fold a character's model and system prompt into the page's own config —
    /// the same hermes-cfg keys the CFG panel writes — and poke the live cfg
    /// object too, so the NEXT message already answers as her without a reload
    /// costing the transcript. Empty values are "no opinion": nothing is
    /// touched, whatever the user set by hand keeps answering.
    func applyCharacterSettings(model: String, prompt: String) {
        guard let data = try? JSONEncoder().encode(["model": model, "system": prompt]),
              let literal = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("""
          (function (s) {
            try {
              const stored = JSON.parse(localStorage.getItem('hermes-cfg') || '{}');
              if (s.model) stored.model = s.model;
              if (s.system) stored.system = s.system;
              localStorage.setItem('hermes-cfg', JSON.stringify(stored));
              if (typeof cfg === 'object' && cfg) {
                if (s.model) cfg.model = s.model;
                if (s.system) cfg.system = s.system;
              }
            } catch (e) {}
          })(\(literal))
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
        onSystemLine?(text)
        guard let json = try? JSONSerialization.data(withJSONObject: [text]),
              let literal = String(data: json, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.appendSystemMsg && appendSystemMsg(\(literal)[0])")
    }

    /// Say something as the user. Typed into the real input and submitted, so
    /// slash commands, history, streaming and the expression scan all behave
    /// exactly as they do from the keyboard.
    ///
    /// Mid-stream the submit handler reads as STOP and would *cancel* the reply
    /// instead of sending — spoken words silently killing a typed answer. So it
    /// waits its turn, and whatever is already half-typed in the box is put back
    /// afterwards rather than being overwritten by something said out loud.
    func send(_ text: String) {
        guard let json = try? JSONSerialization.data(withJSONObject: [text]),
              let literal = String(data: json, encoding: .utf8) else { return }
        web.evaluateJavaScript("""
          (function (t) {
            const input = document.getElementById('input');
            const form = document.getElementById('input-form');
            if (!input || !form) return;
            (function go(waited) {
              // The button is the only honest signal from out here: `streaming`
              // is a module-scoped binding and never lands on `window`.
              if (document.getElementById('send-btn')?.textContent === 'STOP') {
                // ponytail: two minutes, then give up on auto-sending — but
                // never swallow the words: park them in the input box instead.
                if (waited > 240) {
                  input.value = input.value
                    ? input.value.replace(/\\s*$/, ' ') + t : t;
                  input.dispatchEvent(new Event('input'));
                  return;
                }
                return setTimeout(() => go(waited + 1), 500);
              }
              // Snapshot at submit time, not when the wait began — anything
              // typed during the wait must survive the restore.
              const typed = input.value;
              input.value = t;
              form.requestSubmit();
              if (typed) {
                input.value = typed;
                input.dispatchEvent(new Event('input'));
              }
            })(0);
          })(\(literal)[0])
        """)
    }

    // MARK: - Visibility

    var isShown: Bool { window?.isVisible ?? false }

    /// Whether the window has ever been on screen. WebKit suspends a page
    /// whose window has never appeared; `wake()` gets it past that.
    private(set) var hasAppeared = false

    /// Get the page past WebKit's suspension without showing a window. The
    /// first voice command in background mode needs the page awake to run
    /// its JS. WebKit's visibility is tracked by the window server via
    /// async IPC, so a synchronous orderFront → orderOut in the same tick
    /// can race: the page may never see "visible" before it's gone again.
    /// Moving the window off-screen keeps it on the window server's books
    /// (and therefore unsuspended) without a visible flash.
    func wake() {
        guard let window, !hasAppeared else { return }
        let saved = window.frame
        window.setFrameOrigin(CGPoint(x: -100_000, y: -100_000))
        window.orderFront(nil)
        hasAppeared = true
        // Restore after a tick — long enough for the window server to
        // register the page as visible, short enough to never be seen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.window?.orderOut(nil)
            self?.window?.setFrameOrigin(saved.origin)
        }
    }

    func show(besideSprite spriteFrame: NSRect) {
        guard let window else { return }
        position(beside: spriteFrame)
        window.makeKeyAndOrderFront(nil)
        hasAppeared = true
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
        case "reply":
            let text = payload["text"] as? String ?? ""
            onReply?(text, payload["mood"] as? String)
            if let user = payload["memoryUser"] as? String {
                onMemoryTurn?(user, text)
            }
        case "memory-user":
            if let text = payload["text"] as? String {
                onUserLine?(text)
                onMemoryUser?(text)
            }
        case "memory-new": onMemoryNew?()
        case "generate-image":
            if let prompt = payload["text"] as? String { onGenerateImage?(prompt) }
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
