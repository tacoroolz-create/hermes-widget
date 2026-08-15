import AppKit
import ServiceManagement
import UniformTypeIdentifiers

/// Menu items whose title or checkmark is recomputed on open — looked up by tag
/// rather than by title, since the title is one of the things that changes.
private enum Tag {
    static let chat = 1, sprite = 2, size = 3, login = 4, voice = 5, voices = 6
    static let backends = 7, characters = 8, inputs = 9, outputs = 10, folder = 11
    static let wake = 12, profiles = 13, background = 14
    static let reading = 15, readingList = 16
}

/// Which Hermes profile answers — its own home directory, key and api_server
/// port. serve.py owns the live value and the roster; this is the seed it is
/// launched with and the memory of what was picked last.
enum Profile {
    static var saved: String {
        get { UserDefaults.standard.string(forKey: "profile") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "profile") }
    }

    /// Last roster serve.py reported. The menu is drawn synchronously, so it
    /// needs *something* on disk to draw before the proxy answers.
    static var roster: [String] {
        get { UserDefaults.standard.stringArray(forKey: "profile.roster") ?? ["default"] }
        set { UserDefaults.standard.set(newValue, forKey: "profile.roster") }
    }

    static func refreshLive(proxy: ProxyProcess?, then done: @escaping (String, [String]) -> Void) {
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/profile")
        else { done(saved, roster); return }

        let issuedAt = generation
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let live = body?["profile"] as? String
            let all = body?["available"] as? [String]
            DispatchQueue.main.async {
                guard issuedAt == generation else { done(saved, roster); return }
                if let all, !all.isEmpty { roster = all }
                if let live { saved = live }
                done(live ?? saved, roster)
            }
        }.resume()
    }

    static func select(_ name: String, proxy: ProxyProcess?,
                       then done: @escaping (_ ok: Bool, _ changed: Bool) -> Void) {
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/profile")
        else { done(false, false); return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["profile": name])

        URLSession.shared.dataTask(with: req) { data, response, _ in
            let ok = (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0)
            DispatchQueue.main.async {
                let changed = ok && saved != name
                if ok {
                    saved = name
                    generation &+= 1
                }
                done(ok, changed)
            }
        }.resume()
    }

    private static var generation: UInt64 = 0
}

/// The folder the Claude Code backend is allowed to work in.
///
/// serve.py owns the live value; this is the seed it launches with and the
/// memory of what was picked last, exactly like `Backend`. Empty means serve.py
/// chooses — home, not the app bundle it happens to be running from.
enum WorkingFolder {
    static var saved: String {
        get { UserDefaults.standard.string(forKey: "claude.cwd") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "claude.cwd") }
    }
}

/// Which agent answers. serve.py owns the live value; this is only the seed it
/// is launched with and the memory of what was picked last.
enum Backend {
    static let all = [("Hermes Agent", "hermes"), ("Claude Code", "claude")]

    static var saved: String {
        get { UserDefaults.standard.string(forKey: "backend") ?? "hermes" }
        set { UserDefaults.standard.set(newValue, forKey: "backend") }
    }

    /// What serve.py says is answering *right now*.
    ///
    /// The chat window's `/backend` command changes this without going near
    /// UserDefaults, so a menu drawn from the saved value alone shows a
    /// checkmark against the wrong agent and then refuses to switch to the one
    /// actually running, on the grounds that it is already selected.
    static func refreshLive(proxy: ProxyProcess?, then done: @escaping (String) -> Void) {
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/backend")
        else { done(saved); return }

        let issuedAt = generation
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let live = data
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .flatMap { $0["backend"] as? String }
            DispatchQueue.main.async {
                // Somebody switched while this was in flight, so what came back
                // describes the world before that. Reporting it would tick the
                // wrong item and, worse, persist the backend the widget starts
                // in next launch.
                guard issuedAt == generation else { done(saved); return }
                if let live { saved = live }
                done(live ?? saved)
            }
        }.resume()
    }

    /// Switch via the proxy, not by setting a local flag.
    ///
    /// The chat window's `/backend` command posts to this same endpoint. One
    /// mechanism with two front doors — a menu that flipped its own state
    /// instead would be a second source of truth, and the two would disagree
    /// the first time either was used alone.
    static func select(_ name: String, proxy: ProxyProcess?,
                       then done: @escaping (_ ok: Bool, _ changed: Bool) -> Void) {
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/backend")
        else { done(false, false); return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["backend": name])

        URLSession.shared.dataTask(with: req) { data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ok = (200..<300).contains(code)
            DispatchQueue.main.async {
                let changed = ok && saved != name
                if ok {
                    saved = name
                    // A refreshLive GET issued before this switch would
                    // otherwise land afterwards and write the old value back,
                    // which decides the backend the widget launches into.
                    generation &+= 1
                }
                done(ok, changed)
            }
        }.resume()
    }

    /// Bumped on every deliberate change so a slower in-flight read knows it
    /// is stale. All access is on the main queue.
    private static var generation: UInt64 = 0
}

/// Which character is drawn — the desktop sprite and the chat window's portrait.
///
/// The roster comes from the bundled `characters.json`, the same file app.js
/// reads, so adding a character is a manifest edit and never a Swift edit.
enum Character {
    struct Entry {
        let name: String, label: String, dir: String
        let glow: Sprite.Glow?, idle: Sprite.Idle?
    }

    static let all: [Entry] = load()

    static var saved: String {
        get { UserDefaults.standard.string(forKey: "character") ?? fallback }
        set { UserDefaults.standard.set(newValue, forKey: "character") }
    }

    /// Resolve the saved name against the roster. A character deleted from the
    /// manifest since it was chosen would otherwise leave the sprite pointed at
    /// a directory that is not in the bundle, and every PNG would fail to load.
    static var current: Entry? {
        all.first { $0.name == saved } ?? all.first { $0.name == fallback } ?? all.first
    }

    static func apply() {
        guard let c = current else { return }
        Sprite.use(directory: c.dir, glow: c.glow, idle: c.idle)
    }

    private static var fallback = "hermes"

    private static func load() -> [Entry] {
        guard let url = Bundle.main.url(forResource: "characters", withExtension: "json",
                                        subdirectory: "web"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dict = root["characters"] as? [String: [String: Any]]
        else {
            // No manifest in the bundle: keep the built-in character working
            // rather than shipping a sprite with no artwork.
            return [Entry(name: "hermes", label: "Hermes", dir: "body_sprites",
                          glow: nil, idle: nil)]
        }
        if let d = root["default"] as? String { fallback = d }

        // JSON objects have no order. Put the default first, then alphabetical,
        // so the menu does not reshuffle itself between launches.
        return dict.map { key, value in
            Entry(name: key,
                  label: value["label"] as? String ?? key,
                  dir: value["dir"] as? String ?? "body_sprites",
                  glow: Sprite.Glow(value["glow"] as? [String: Any]),
                  idle: Sprite.Idle(value["idle"] as? [String: Any]))
        }.sorted {
            $0.name == fallback ? true
                : $1.name == fallback ? false
                : $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var proxy: ProxyProcess?
    private var sprite: SpriteWindowController?
    private var chat: ChatWindowController?
    private let bubble = BubbleWindowController()
    private var push: PushClient?
    /// Lazy so the microphone is not touched before the app is up — creating it
    /// resumes listening if voice mode was left on.
    private lazy var voice = Voice()
    /// Pauses/resumes music and drives track controls. Created up front — it
    /// does nothing until asked, and the wake word can fire before anything
    /// else touches it.
    private let media = MediaController()
    /// Internet radio playback (AVPlayer + radio-browser.info). Same ducking
    /// rules as media — pause on wake, resume when she finishes speaking.
    private let radio = RadioController()
    /// Last radio search results, so "next station" can cycle through them.
    /// Kept on the AppDelegate because RadioController is stateless across
    /// searches — the list is session state, not playback state.
    private var radioResults: [RadioController.Station] = []
    /// Index into `radioResults` for "next station". -1 means "not started".
    private var radioIndex = -1
    private var voiceSettings: VoiceSettingsController?
    private var help: HelpWindow?
    private var statusItem: NSStatusItem?
    private var hotkey: Hotkey?
    /// Audiobook reader — created lazily on first "read me X" command.
    private var reader: Reader?
    /// Reading List management window — kept around so it survives closing.
    private var readingListController: ReadingListController?

    func applicationDidFinishLaunching(_ note: Notification) {
        let proxy: ProxyProcess
        do {
            proxy = try ProxyProcess()
        } catch {
            fatal(error.localizedDescription)
            return
        }
        self.proxy = proxy

        // Before the sprite exists: it draws its first frame in init, and doing
        // this afterwards would show the default character for one frame.
        Character.apply()

        let sprite = SpriteWindowController()
        let chat = ChatWindowController(url: proxy.url)
        self.sprite = sprite
        self.chat = chat

        // Clicking her toggles the chat. If she is mid-bubble, the click is
        // answering the bubble — dismiss it rather than leaving it hanging over
        // a conversation the user is now reading.
        sprite.onClick = { [weak self] in self?.toggleChat() }
        bubble.onClick = { [weak self] in self?.showChat() }

        chat.onExpression = { [weak sprite, weak self] in
            sprite?.set(expression: $0)
            self?.voice.playExpression($0)
        }
        chat.onReply = { [weak self] text in
            self?.voice.speak(text)
            self?.messageArrived()
        }

        // Unprompted messages are held open here rather than in the page — see
        // PushClient for why the page cannot be trusted to be awake for them.
        push = PushClient(url: proxy.pushURL) { [weak self] text in
            self?.chat?.deliverPush(text)
            self?.voice.speak(text)
            self?.messageArrived()
        }

        voice.onCommand = { [weak self] text in
            // Intent table first: a spoken menu action never reaches the AI.
            if let cmd = VoiceCommands.match(text) {
                self?.executeVoiceCommand(cmd)
                return
            }
            // Showing the chat is not politeness. WebKit suspends a page whose
            // window has never been on screen (see PushClient), and a suspended
            // page would queue the message instead of sending it.
            if self?.voice.backgroundMode == true {
                // Background mode: don't pop the chat. But wake the page once
                // so the JS runs — a never-shown page stays suspended.
                self?.chat?.wake()
            } else {
                self?.showChat()
            }
            self?.chat?.send(text)
        }
        // Between the wake word and the end of the sentence is a second and a
        // half of nothing. Say she heard it, or the only way to know is to
        // finish talking and wait.
        voice.onWake = { [weak self, weak sprite] in
            // Pause music/podcasts so she can hear the command and be heard
            // over the reply. The media key is a toggle, so it only fires
            // when ducking is on — resume happens in `onDoneSpeaking`.
            if self?.voice.duckMedia == true { self?.media.pause() }
            // Radio ducks too — pause() is a no-op if nothing is playing, so
            // it never starts a stream that was off.
            if self?.voice.duckMedia == true { self?.radio.pause() }
            // Background mode: no sprite reaction — she listens without moving.
            guard self?.voice.backgroundMode != true else { return }
            sprite?.set(expression: "surprised")
        }

        // She finished speaking a reply — resume whatever was paused on wake.
        // Always call resume() — it checks its own wasPaused flag, so it
        // won't start playback if nothing was paused. Checking duckMedia here
        // instead would leave music stuck if the user toggled ducking off
        // between the pause and the resume.
        voice.onDoneSpeaking = { [weak self] in
            self?.media.resume()
            self?.radio.resume()
        }

        // A stream URL that won't load is indistinguishable from silence.
        // The controller detects it after 5s and fires this — speak an
        // apology so the user isn't left waiting for music that never comes.
        radio.onDeadStream = { [weak self] in
            self?.voice.speak("That station isn't responding. Try another one.", force: true)
        }

        // Dropping a folder on her is the shortest possible way to say "work
        // here" — no panel, no path typed, which is the whole point of the app.
        sprite.onDrop = { [weak self] urls in self?.handleDrop(urls) }

        buildStatusItem(sprite: sprite)
        sprite.showWindow(nil)

        // ponytail: fixed at ⌥Space. Making it configurable means a recorder
        // control and a preferences window, and the menu already shows what it
        // is. Nil back means another launcher owns the combination — no alert,
        // the menu bar and the sprite both still work.
        hotkey = Hotkey.optionSpace { [weak self] in self?.summon() }

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func applicationWillTerminate(_ note: Notification) {
        sprite?.savePosition()
        push?.stop()
        voice.stop()
        proxy?.stop()
    }

    // MARK: - Chat

    private func toggleChat() {
        bubble.hide()
        guard let chat, let frame = sprite?.window?.frame else { return }
        chat.toggle(besideSprite: frame)
    }

    private func showChat() {
        bubble.hide()
        guard let chat, let frame = sprite?.window?.frame else { return }
        chat.show(besideSprite: frame)
    }

    /// The hotkey's toggle. Deliberately not `toggleChat()`: the chat floats, so
    /// it can be visible while another app is frontmost, and hiding it there
    /// would be the opposite of what the key was pressed for.
    private func summon() {
        if chat?.isShown == true && NSApp.isActive {
            chat?.hide()
        } else {
            showChat()
        }
    }

    /// Something was dragged onto the sprite. One folder means "work here";
    /// anything else lands in the message box as a path, which is what an agent
    /// needs to act on a file.
    private func handleDrop(_ urls: [URL]) {
        var isDirectory: ObjCBool = false
        if urls.count == 1,
           FileManager.default.fileExists(atPath: urls[0].path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            setWorkingFolder(urls[0].path)
            return
        }
        showChat()
        chat?.insert(urls.map { $0.path.contains(" ") ? "\"\($0.path)\"" : $0.path }
            .joined(separator: " "))
    }

    /// Tell serve.py where the agent may work, and remember it for next launch.
    private func setWorkingFolder(_ path: String) {
        WorkingFolder.saved = path
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/backend")
        else { return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["cwd": path])

        URLSession.shared.dataTask(with: req) { data, response, _ in
            let ok = (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0)
            let detail = data
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .flatMap { $0["detail"] as? String }
            DispatchQueue.main.async { [weak self] in
                // Silently changing where a permission-bypassed agent operates
                // is not something to do without saying so.
                self?.showChat()
                self?.chat?.system(ok
                    ? "◆ Working folder: \(path)\n◆ New conversation — the last one belonged to the old folder."
                    : "◆ Could not use that folder: \(detail ?? "the proxy refused it").")
            }
        }.resume()
    }

    /// The whole point of the bubble: she got something to say while the chat
    /// was not on screen. If it is already open, the message is already visible.
    private func messageArrived() {
        // Background mode: no bubble. The reply is in the chat log for later.
        guard !voice.backgroundMode else { return }
        guard let chat, !chat.isShown, let sprite, sprite.isVisible else { return }
        bubble.show(at: sprite.headAnchor)
    }

    @objc private func screensChanged() {
        sprite?.clampToScreen()
        bubble.hide()
    }

    // MARK: - Menu bar

    private func buildStatusItem(sprite: SpriteWindowController) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let url = Bundle.main.url(forResource: "menubar", withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            image.isTemplate = true  // correct in light, dark and Menu Bar 2 spacing
            image.size = NSSize(width: 18, height: 18)
            item.button?.image = image
        } else {
            item.button?.title = "H"
        }
        item.button?.toolTip = "Hermes"

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Show Chat", action: #selector(menuToggleChat), keyEquivalent: "").tag = Tag.chat
        menu.addItem(withTitle: "Show Sprite", action: #selector(menuToggleSprite), keyEquivalent: "").tag = Tag.sprite
        menu.addItem(.separator())

        let sizes = NSMenu()
        for (title, value) in [("Small", 0.55), ("Medium", 0.75), ("Large", 1.0)] {
            let entry = NSMenuItem(title: title, action: #selector(menuSetSize), keyEquivalent: "")
            entry.representedObject = value
            sizes.addItem(entry)
        }
        let sizeItem = NSMenuItem(title: "Sprite Size", action: nil, keyEquivalent: "")
        sizeItem.submenu = sizes
        sizeItem.tag = Tag.size
        menu.addItem(sizeItem)

        let characters = NSMenu()
        for entry in Character.all {
            let item = NSMenuItem(title: entry.label, action: #selector(menuSetCharacter),
                                  keyEquivalent: "")
            item.representedObject = entry.name
            characters.addItem(item)
        }
        let characterItem = NSMenuItem(title: "Character", action: nil, keyEquivalent: "")
        characterItem.submenu = characters
        characterItem.tag = Tag.characters
        menu.addItem(characterItem)
        menu.addItem(withTitle: "Reset Position", action: #selector(menuResetPosition), keyEquivalent: "")
        menu.addItem(.separator())

        let backends = NSMenu()
        for (title, value) in Backend.all {
            let entry = NSMenuItem(title: title, action: #selector(menuSetBackend), keyEquivalent: "")
            entry.representedObject = value
            backends.addItem(entry)
        }
        let backendItem = NSMenuItem(title: "Backend", action: nil, keyEquivalent: "")
        backendItem.submenu = backends
        backendItem.tag = Tag.backends
        menu.addItem(backendItem)
        // Populated on open: the roster comes from the proxy, which may not be
        // up yet when this menu is built.
        let profileItem = NSMenuItem(title: "Profile", action: nil, keyEquivalent: "")
        profileItem.submenu = NSMenu()
        profileItem.tag = Tag.profiles
        menu.addItem(profileItem)
        menu.addItem(withTitle: "Working Folder…", action: #selector(menuSetFolder),
                     keyEquivalent: "").tag = Tag.folder
        menu.addItem(.separator())

        menu.addItem(withTitle: "Voice Chat",
                     action: #selector(menuToggleVoice), keyEquivalent: "").tag = Tag.voice
        menu.addItem(withTitle: "Voice Settings…",
                     action: #selector(menuVoiceSettings), keyEquivalent: "").tag = Tag.wake
        menu.addItem(withTitle: "Voice Replies Only",
                     action: #selector(menuToggleBackground), keyEquivalent: "").tag = Tag.background
        menu.addItem(withTitle: "Add Reading File…",
                     action: #selector(menuAddReadingFile), keyEquivalent: "").tag = Tag.reading
        menu.addItem(withTitle: "Reading List…",
                     action: #selector(menuReadingList), keyEquivalent: "").tag = Tag.readingList
        let voiceItem = NSMenuItem(title: "Voice", action: nil, keyEquivalent: "")
        voiceItem.submenu = voiceMenu()
        voiceItem.tag = Tag.voices
        menu.addItem(voiceItem)

        let inputs = deviceMenu(input: true, action: #selector(menuSetInput))
        let inputItem = NSMenuItem(title: "Microphone", action: nil, keyEquivalent: "")
        inputItem.submenu = inputs
        inputItem.tag = Tag.inputs
        menu.addItem(inputItem)

        let outputs = deviceMenu(input: false, action: #selector(menuSetOutput))
        let outputItem = NSMenuItem(title: "Speaker", action: nil, keyEquivalent: "")
        outputItem.submenu = outputs
        outputItem.tag = Tag.outputs
        menu.addItem(outputItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Reload Chat", action: #selector(menuReload), keyEquivalent: "")
        menu.addItem(withTitle: "Restart Hermes", action: #selector(menuRestart), keyEquivalent: "r")
        menu.addItem(withTitle: "Open in Browser", action: #selector(menuOpenInBrowser), keyEquivalent: "")
        menu.addItem(withTitle: "Launch at Login",
                     action: #selector(menuToggleLogin), keyEquivalent: "").tag = Tag.login
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hermes Help", action: #selector(menuHelp), keyEquivalent: "?")

        for entry in menu.items where entry.action != nil { entry.target = self }
        for entry in sizes.items { entry.target = self }
        for entry in characters.items { entry.target = self }
        for entry in backends.items { entry.target = self }

        // Quit is added after the retargeting loop on purpose: `terminate:` is
        // NSApplication's, and pointing it at this delegate — which does not
        // respond to it — is enough for AppKit to grey the item out.
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit Hermes",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp

        item.menu = menu
        statusItem = item
        sprite.contextMenu = menu  // right-clicking her gets the same menu
    }

    @objc private func menuToggleChat() { toggleChat() }

    @objc private func menuToggleSprite() {
        guard let sprite else { return }
        sprite.setVisible(!sprite.isVisible)
        if !sprite.isVisible { bubble.hide() }
    }

    @objc private func menuSetSize(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        sprite?.scale = CGFloat(value)
        sprite?.savePosition()
        bubble.hide()
    }

    @objc private func menuSetCharacter(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, name != Character.saved
        else { return }
        Character.saved = name
        Character.apply()
        // The sprite holds a CGImage per expression, and the chat page holds the
        // paths in CSS variables. Both are now stale, and neither notices on its
        // own — the expression did not change, only the art behind it.
        sprite?.refresh()
        chat?.setCharacter(name)
        bubble.hide()
    }

    @objc private func menuResetPosition() {
        sprite?.resetPosition()
        bubble.hide()
    }

    @objc private func menuSetBackend(_ sender: NSMenuItem) {
        // Deliberately not skipping when the name matches what is already
        // selected: the saved value can be stale, and refusing on that basis
        // is what made the menu unable to switch back to the live backend.
        // Posting the same value again is harmless.
        guard let name = sender.representedObject as? String else { return }
        Backend.select(name, proxy: proxy) { [weak self] ok, changed in
            // Reloading is how the page picks up the new backend, but it also
            // destroys the transcript, which lives only in memory. Only worth
            // it when the backend actually moved — clicking the already-ticked
            // item should not cost the conversation.
            guard ok, changed else { return }
            // The page caches which backend is answering and holds a transcript
            // belonging to it. Reloading re-reads both rather than leaving one
            // agent's conversation on screen under the other's name.
            self?.chat?.reload()
        }
    }

    @objc private func menuSetProfile(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        Profile.select(name, proxy: proxy) { [weak self] ok, changed in
            // The page holds the old profile's name, model list and key, and
            // the header is drawn from the first of those.
            guard ok, changed else { return }
            self?.chat?.reload()
        }
    }

    @objc private func menuToggleVoice() { voice.enabled.toggle() }

    @objc private func menuToggleBackground() { voice.backgroundMode.toggle() }

    // MARK: - Reading files (audiobook mode)

    /// Open a file picker, copy the chosen text/markdown files into
    /// ~/HermesReading/ so the Reader can find them. Overwrites same-named
    /// files — she just picked the new one, so that's what she wants.
    @objc private func menuAddReadingFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Reading List"
        panel.message = "Text and Markdown files are copied to ~/HermesReading/."
        // allowedContentTypes is the modern API (allowedFileTypes is deprecated
        // in macOS 12). UTType.text covers .txt/.text; the markdown UTI is
        // added explicitly so .md/.markdown are picked up.
        panel.allowedContentTypes = [
            UTType.text,
            UTType("net.daringfireball.markdown") ?? UTType.plainText
        ]
        NSApp.activate(ignoringOtherApps: true)   // accessory app is never frontmost
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        let folder = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("HermesReading")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var copied = 0
        for url in panel.urls {
            let dest = folder.appendingPathComponent(url.lastPathComponent)
            // Overwrite: remove first if present, then copy.
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                copied += 1
            }
        }

        // Force-speak so the confirmation is heard even with voice off —
        // she just used the menu, not her voice, so the TTS flag is irrelevant.
        if copied > 0 {
            voice.speak("Added \(copied) file\(copied == 1 ? "" : "s") to your reading list.", force: true)
        }
    }

    /// Open the Reading List management window. Creates the Reader lazily
    /// if it doesn't exist yet — the window needs it to list files.
    @objc private func menuReadingList() {
        if readingListController == nil {
            readingListController = ReadingListController(reader: ensureReader())
        }
        NSApp.activate(ignoringOtherApps: true)
        readingListController?.showWindow(nil)
    }

    // MARK: - Spoken commands

    /// Execute a voice command matched by `VoiceCommands.match` — the spoken
    /// equivalent of clicking the menu item. Each case calls the same code path
    /// the menu does, so there is one source of truth per action.
    private func executeVoiceCommand(_ cmd: VoiceCommand) {
        switch cmd {
        case .switchBackend(let name):
            // Same path as menuSetBackend: post to the proxy, reload on change.
            Backend.select(name, proxy: proxy) { [weak self] ok, changed in
                guard ok, changed else { return }
                self?.chat?.reload()
            }
            endDuck()
        case .hideSprite:
            sprite?.setVisible(false)
            bubble.hide()
            endDuck()
        case .showSprite:
            sprite?.setVisible(true)
            endDuck()
        case .stopTalking:
            voice.stopSpeaking()
            endDuck()
        case .openSettings:
            menuVoiceSettings()
            endDuck()
        case .openHelp:
            menuHelp()
            endDuck()
        case .reloadChat:
            chat?.reload()
            endDuck()
        case .restart:
            menuRestart()
        case .voiceOff:
            voice.enabled = false
            endDuck()
        case .voiceOn:
            voice.enabled = true
            endDuck()
        case .backgroundOn:
            voice.backgroundMode = true
            endDuck()
        case .backgroundOff:
            voice.backgroundMode = false
            endDuck()
        // --- Reader (audiobook mode) ---
        // Reader cases deliberately do NOT endDuck(): music resuming over the
        // narration would be worse than staying paused while she reads.
        case .readFile(let name):
            // Interrupt any current TTS reply so she doesn't talk over the reading.
            voice.stopSpeaking()
            ensureReader().read(name)
        case .pauseReading:
            reader?.pause()
        case .resumeReading:
            reader?.resume()
        case .backUp:
            reader?.backUp()
        case .skipAhead:
            reader?.skipAhead()
        case .bookmark:
            reader?.bookmark()
        case .stopReading:
            reader?.stop()
        // --- Media control (music/podcasts) ---
        case .pauseMedia:
            media.userPause()
        case .resumeMedia:
            media.userResume()
        case .nextTrack:
            // Release the duck first: skipping while duck-paused would change
            // the track silently and leave the music stopped.
            endDuck()
            media.nextTrack()
        case .previousTrack:
            endDuck()
            media.previousTrack()
        case .whatPlaying:
            // Speak the track name, or say nothing is playing. Forced so it
            // is heard even when voice mode is off — the user asked.
            let name = media.currentTrack() ?? "Nothing"
            voice.speak(name == "Nothing" ? "Nothing is playing." : "This is \(name).",
                        force: true)
        // --- Web radio ---
        case .playRadio(let genre):
            // Empty genre: play from favorites, or tell the user to search.
            if genre.isEmpty {
                guard !favoriteStations.isEmpty else {
                    voice.speak("You don't have any saved stations yet. Try 'play jazz radio' to find one.",
                                force: true)
                    return
                }
                playStations(favoriteStations, at: 0)
                return
            }
            // Favorite match: play it with the rest of the favorites behind it,
            // so "next station" has somewhere to go from here too.
            if let favURL = radio.favoriteNamed(genre) {
                let favs = favoriteStations
                playStations(favs, at: favs.firstIndex { $0.url == favURL } ?? 0)
                return
            }
            // Otherwise search radio-browser by tag, take the first result.
            radio.searchByTag(tag: genre) { [weak self] stations in
                guard let self else { return }
                guard !stations.isEmpty else {
                    self.voice.speak("No stations found for \(genre).", force: true)
                    return
                }
                self.playStations(stations, at: 0)
            }
        case .stopRadio:
            radio.stop()
            voice.speak("Radio stopped.", force: true)
        case .nextStation:
            guard !radioResults.isEmpty else {
                voice.speak("Search for a station first.", force: true)
                return
            }
            // Cycle through the list, wrapping around.
            playStations(radioResults, at: (radioIndex + 1) % radioResults.count)
        case .saveStation:
            guard let current = radio.current else {
                voice.speak("Nothing is playing to save.", force: true)
                return
            }
            radio.addFavorite(name: current.name, url: current.url)
            voice.speak("Saved \(current.name) to your favorites.", force: true)
        case .whatStation:
            if let current = radio.current {
                voice.speak("This is \(current.name).", force: true)
            } else {
                voice.speak("Nothing is playing on the radio.", force: true)
            }
        }
    }

    /// Saved stations as `Station`s. Favorites keep only a name and a URL —
    /// the directory's tags and country are not worth persisting.
    private var favoriteStations: [RadioController.Station] {
        radio.favorites().map {
            RadioController.Station(name: $0.name, url: $0.url, tags: [], country: "")
        }
    }

    /// The one way playback starts, so the playlist behind "next station" is
    /// always the list that started it — a search or the favorites. Setting
    /// `current` without `radioResults` is what used to dead-end cycling.
    private func playStations(_ stations: [RadioController.Station], at index: Int) {
        guard stations.indices.contains(index) else { return }
        radioResults = stations
        radioIndex = index
        radio.play(station: stations[index])
        voice.speak("Playing \(stations[index].name).", force: true)
    }

    /// The one place a Reader is made, so its speech always gates the mic —
    /// without this the open microphone transcribes the book being read aloud.
    private func ensureReader() -> Reader {
        if let reader { return reader }
        let r = Reader()
        r.onSpeaking = { [weak self] on in self?.voice.externallySpeaking = on }
        reader = r
        return r
    }

    /// Release the wake-word duck for commands that produce no spoken reply.
    /// Those never reach `onDoneSpeaking`, so without this the music paused on
    /// wake would stay paused forever. Both resumes are wasPaused-guarded
    /// no-ops when nothing was ducked.
    private func endDuck() {
        media.resume()
        radio.resume()
    }

    @objc private func menuHelp() {
        let window = help ?? HelpWindow()
        help = window
        NSApp.activate(ignoringOtherApps: true)   // an accessory app is never frontmost
        window.showWindow(nil)
    }

    @objc private func menuVoiceSettings() {
        let panel = voiceSettings ?? VoiceSettingsController(voice: voice)
        voiceSettings = panel
        panel.showWindow(nil)
    }

    @objc private func menuSetFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"
        panel.message = "Claude Code reads and writes files in this folder."
        if !WorkingFolder.saved.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: WorkingFolder.saved)
        }
        // An accessory app is never frontmost when its status menu is used, and
        // a modal panel behind everything else looks like a hang.
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setWorkingFolder(url.path)
    }

    /// The voice list: the system's own, then whatever profiles Voicebox has.
    /// Rebuilt rather than ticked — a profile made in Voicebox while this app
    /// is running should show up the next time the menu opens.
    private func voiceMenu() -> NSMenu {
        let menu = NSMenu()
        let systemDefault = NSMenuItem(title: "System Default", action: #selector(menuSetVoice),
                                       keyEquivalent: "")
        systemDefault.representedObject = ""
        menu.addItem(systemDefault)
        menu.addItem(.separator())
        for entry in Voice.voices {
            let item = NSMenuItem(title: entry.name, action: #selector(menuSetVoice),
                                  keyEquivalent: "")
            item.representedObject = entry.identifier
            menu.addItem(item)
        }
        if !Voicebox.profiles.isEmpty {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "Voicebox", action: nil, keyEquivalent: ""))
            for profile in Voicebox.profiles {
                let item = NSMenuItem(title: profile.name, action: #selector(menuSetVoice),
                                      keyEquivalent: "")
                item.representedObject = Voice.voiceboxPrefix + profile.id
                menu.addItem(item)
            }
        }
        for entry in menu.items where entry.action != nil {
            entry.target = self
            entry.state = (entry.representedObject as? String) == voice.voiceIdentifier ? .on : .off
        }
        return menu
    }

    /// One device submenu, checkmark already set, targets already wired.
    private func deviceMenu(input: Bool, action: Selector) -> NSMenu {
        let chosen = input ? voice.inputUID : voice.outputUID
        let menu = NSMenu()
        let systemDefault = NSMenuItem(title: "System Default", action: action, keyEquivalent: "")
        systemDefault.representedObject = ""
        menu.addItem(systemDefault)
        menu.addItem(.separator())
        for entry in AudioDevice.list(input: input) {
            let item = NSMenuItem(title: entry.name, action: action, keyEquivalent: "")
            item.representedObject = entry.uid
            menu.addItem(item)
        }
        for entry in menu.items where entry.action != nil {
            entry.target = self
            entry.state = (entry.representedObject as? String) == chosen ? .on : .off
        }
        // A device saved while it was plugged in, now absent: say so rather than
        // showing no checkmark anywhere and looking like nothing is selected.
        if !chosen.isEmpty && !menu.items.contains(where: { $0.state == .on }) {
            let missing = NSMenuItem(title: "Saved device unavailable", action: nil, keyEquivalent: "")
            missing.state = .on
            menu.addItem(.separator())
            menu.addItem(missing)
        }
        return menu
    }

    @objc private func menuSetInput(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        voice.inputUID = uid
    }

    @objc private func menuSetOutput(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        voice.outputUID = uid
        voice.speak("Hey. You should be hearing me here.", force: true)
    }

    @objc private func menuSetVoice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        voice.voiceIdentifier = id
        voice.speak("Hey. This is how I sound.", force: true)
    }

    @objc private func menuReload() { chat?.reload() }

    /// Relaunch. The proxy is a child process that dies with us, and the new
    /// instance picks its own port, so this is start-the-copy-then-go.
    @objc private func menuRestart() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                           configuration: config) { _, error in
            DispatchQueue.main.async {
                if let error {
                    let alert = NSAlert()
                    alert.messageText = "Could not restart Hermes"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                    return
                }
                NSApp.terminate(nil)
            }
        }
    }

    @objc private func menuOpenInBrowser() {
        guard let url = proxy?.url else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func menuToggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            // Unsigned builds can be refused here. Say so rather than silently
            // leaving the checkmark wrong.
            let alert = NSAlert()
            alert.messageText = "Could not change the login item"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func fatal(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Hermes could not start"
        alert.informativeText = message
        alert.runModal()
        NSApp.terminate(nil)
    }
}

// Menu titles and checkmarks are computed when the menu opens — they track
// state that changes from three different places.
extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        if let item = menu.item(withTag: Tag.chat) {
            item.title = (chat?.isShown ?? false) ? "Hide Chat" : "Show Chat"
            // Advertised only when it registered — another launcher may own
            // ⌥Space, and a menu promising a key that does nothing is worse
            // than one that promises nothing.
            item.keyEquivalent = hotkey == nil ? "" : " "
            item.keyEquivalentModifierMask = .option
        }
        menu.item(withTag: Tag.sprite)?.title = (sprite?.isVisible ?? false) ? "Hide Sprite" : "Show Sprite"
        // The folder is the agent's blast radius; showing only its last
        // component keeps the menu narrow, and the full path is one /cwd away.
        menu.item(withTag: Tag.folder)?.title = WorkingFolder.saved.isEmpty
            ? "Working Folder: Home…"
            : "Working Folder: \((WorkingFolder.saved as NSString).lastPathComponent)…"
        menu.item(withTag: Tag.login)?.state =
            SMAppService.mainApp.status == .enabled ? .on : .off

        if let backends = menu.item(withTag: Tag.backends)?.submenu {
            // Draw immediately from the last known value, then correct it once
            // the proxy answers — menuNeedsUpdate cannot wait on the network.
            let mark = { (live: String) in
                for entry in backends.items {
                    entry.state = (entry.representedObject as? String) == live ? .on : .off
                }
            }
            mark(Backend.saved)
            Backend.refreshLive(proxy: proxy) { mark($0) }
        }

        if let profiles = menu.item(withTag: Tag.profiles)?.submenu {
            // Rebuilt rather than ticked: a profile directory can appear or go
            // away between two openings of this menu.
            let draw = { (live: String, all: [String]) in
                profiles.removeAllItems()
                for name in all {
                    let entry = NSMenuItem(title: name, action: #selector(self.menuSetProfile),
                                           keyEquivalent: "")
                    entry.representedObject = name
                    entry.state = name == live ? .on : .off
                    profiles.addItem(entry)
                }
            }
            draw(Profile.saved, Profile.roster)
            Profile.refreshLive(proxy: proxy) { draw($0, $1) }
        }

        menu.item(withTag: Tag.voice)?.state = voice.enabled ? .on : .off
        menu.item(withTag: Tag.background)?.state = voice.backgroundMode ? .on : .off
        // Drawn from the profiles we already have, then again once Voicebox
        // answers — menuNeedsUpdate cannot wait on the network.
        menu.item(withTag: Tag.voices)?.submenu = voiceMenu()
        Voicebox.refresh(voice.voiceboxURL) { [weak self] in
            guard let self else { return }
            menu.item(withTag: Tag.voices)?.submenu = self.voiceMenu()
        }

        // Rebuilt rather than ticked: headphones come and go.
        menu.item(withTag: Tag.inputs)?.submenu =
            deviceMenu(input: true, action: #selector(menuSetInput))
        menu.item(withTag: Tag.outputs)?.submenu =
            deviceMenu(input: false, action: #selector(menuSetOutput))

        if let characters = menu.item(withTag: Tag.characters)?.submenu {
            let live = Character.current?.name
            for entry in characters.items {
                entry.state = (entry.representedObject as? String) == live ? .on : .off
            }
        }

        if let sizes = menu.item(withTag: Tag.size)?.submenu {
            for entry in sizes.items {
                let value = entry.representedObject as? Double ?? 0
                entry.state = abs(value - Double(sprite?.scale ?? 0)) < 0.001 ? .on : .off
            }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// Menu bar only, no Dock icon. LSUIElement in Info.plist says the same thing;
// this makes an un-bundled binary behave the same way when testing.
app.setActivationPolicy(.accessory)
app.run()
