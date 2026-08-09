import AppKit
import ServiceManagement

/// Menu items whose title or checkmark is recomputed on open — looked up by tag
/// rather than by title, since the title is one of the things that changes.
private enum Tag {
    static let chat = 1, sprite = 2, size = 3, login = 4, voice = 5, voices = 6
    static let backends = 7, characters = 8, inputs = 9, outputs = 10, folder = 11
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
    private var statusItem: NSStatusItem?
    private var hotkey: Hotkey?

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

        chat.onExpression = { [weak sprite] in sprite?.set(expression: $0) }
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
            // Showing the chat is not politeness. WebKit suspends a page whose
            // window has never been on screen (see PushClient), and a suspended
            // page would queue the message instead of sending it.
            self?.showChat()
            self?.chat?.send(text)
        }
        // Between the wake word and the end of the sentence is a second and a
        // half of nothing. Say she heard it, or the only way to know is to
        // finish talking and wait.
        voice.onWake = { [weak sprite] in sprite?.set(expression: "surprised") }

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
        menu.addItem(withTitle: "Working Folder…", action: #selector(menuSetFolder),
                     keyEquivalent: "").tag = Tag.folder
        menu.addItem(.separator())

        menu.addItem(withTitle: "Voice Chat (\"Hey Hermes\")",
                     action: #selector(menuToggleVoice), keyEquivalent: "").tag = Tag.voice
        let voices = NSMenu()
        let systemDefault = NSMenuItem(title: "System Default", action: #selector(menuSetVoice),
                                       keyEquivalent: "")
        systemDefault.representedObject = ""
        voices.addItem(systemDefault)
        voices.addItem(.separator())
        for entry in Voice.voices {
            let item = NSMenuItem(title: entry.name, action: #selector(menuSetVoice), keyEquivalent: "")
            item.representedObject = entry.identifier
            voices.addItem(item)
        }
        let voiceItem = NSMenuItem(title: "Voice", action: nil, keyEquivalent: "")
        voiceItem.submenu = voices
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
        menu.addItem(withTitle: "Open in Browser", action: #selector(menuOpenInBrowser), keyEquivalent: "")
        menu.addItem(withTitle: "Launch at Login",
                     action: #selector(menuToggleLogin), keyEquivalent: "").tag = Tag.login

        for entry in menu.items where entry.action != nil { entry.target = self }
        for entry in sizes.items { entry.target = self }
        for entry in characters.items { entry.target = self }
        for entry in voices.items where entry.action != nil { entry.target = self }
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

    @objc private func menuToggleVoice() { voice.enabled.toggle() }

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

        menu.item(withTag: Tag.voice)?.state = voice.enabled ? .on : .off
        if let voices = menu.item(withTag: Tag.voices)?.submenu {
            for entry in voices.items {
                entry.state = (entry.representedObject as? String) == voice.voiceIdentifier ? .on : .off
            }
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
