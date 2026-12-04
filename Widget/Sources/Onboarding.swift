import AppKit
import AVFoundation
import Speech

/// What somebody sees the first time they open Hermes.
///
/// Before this existed, first launch was a sprite on the desktop and a config
/// panel with nine fields, and it assumed you already had a Hermes Agent server
/// on port 8642 — which is true of exactly one person. Three panes: who she is,
/// what she thinks with, and whether she may listen.
///
/// The same window is the settings pane afterwards. `show(page:)` opens it at
/// whichever step the menu asked for, and the buttons at the bottom read
/// "Done" rather than "Next" when it was not opened as a first run.
final class OnboardingController: NSWindowController {
    enum Page: Int, CaseIterable { case character, model, voice }

    /// Set once the last pane is dismissed. Checked at launch, and the only
    /// thing standing between a new user and the old cold-start experience.
    static var completed: Bool {
        get { UserDefaults.standard.bool(forKey: "onboarded") }
        set { UserDefaults.standard.set(newValue, forKey: "onboarded") }
    }

    private let proxy: ProxyProcess?
    private let voice: Voice
    /// What happens when the window closes: the character may have changed, the
    /// backend may have changed, and the app owns both of those.
    private let onFinish: (_ characterChanged: Bool) -> Void

    private var page: Page = .character
    private var firstRun = true
    private var characterChanged = false

    private let body = NSView()
    private let heading = NSTextField(labelWithString: "")
    private let subheading = NSTextField(wrappingLabelWithString: "")
    private let backButton = NSButton(title: "Back", target: nil, action: nil)
    private let nextButton = NSButton(title: "Continue", target: nil, action: nil)
    private let dots = NSStackView()

    // Model pane state, held because the panes are rebuilt on every navigation.
    private let kindPopup = NSPopUpButton()
    private let baseField = NSTextField()
    private let keyField = NSSecureTextField()
    private let modelField = NSComboBox()
    private let modelStatus = NSTextField(labelWithString: "")
    private let commandField = NSTextField()
    private let launchButton = NSButton()
    private var chosenBackend = Backend.saved

    init(proxy: ProxyProcess?, voice: Voice,
         onFinish: @escaping (_ characterChanged: Bool) -> Void) {
        self.proxy = proxy
        self.voice = voice
        self.onFinish = onFinish

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Welcome to Hermes"
        window.center()
        super.init(window: window)
        window.contentView = buildChrome()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(page: Page = .character, firstRun: Bool = true) {
        self.firstRun = firstRun
        self.page = page
        window?.title = firstRun ? "Welcome to Hermes" : "Vera Agent Settings"
        render()
        // An accessory app has no Dock icon to click, so the window would open
        // behind whatever is in front without this.
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Chrome

    private func buildChrome() -> NSView {
        let root = NSView()

        heading.font = .systemFont(ofSize: 22, weight: .semibold)
        subheading.font = .systemFont(ofSize: 13)
        subheading.textColor = .secondaryLabelColor

        backButton.target = self
        backButton.action = #selector(goBack)
        backButton.bezelStyle = .rounded
        nextButton.target = self
        nextButton.action = #selector(goNext)
        nextButton.bezelStyle = .rounded
        nextButton.keyEquivalent = "\r"

        dots.orientation = .horizontal
        dots.spacing = 6

        for view in [heading, subheading, body, backButton, nextButton, dots] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }

        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            heading.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28),
            heading.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),

            subheading.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 6),
            subheading.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            subheading.trailingAnchor.constraint(equalTo: heading.trailingAnchor),

            body.topAnchor.constraint(equalTo: subheading.bottomAnchor, constant: 18),
            body.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: heading.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: nextButton.topAnchor, constant: -18),

            dots.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            dots.centerYAnchor.constraint(equalTo: nextButton.centerYAnchor),

            nextButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            nextButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -22),
            nextButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 100),

            backButton.trailingAnchor.constraint(equalTo: nextButton.leadingAnchor, constant: -10),
            backButton.centerYAnchor.constraint(equalTo: nextButton.centerYAnchor),
        ])
        return root
    }

    private func render() {
        body.subviews.forEach { $0.removeFromSuperview() }

        let content: NSView
        switch page {
        case .character:
            heading.stringValue = "Who would you like?"
            subheading.stringValue = "She lives on your desktop. You can change your mind "
                + "any time from the menu bar."
            content = characterPane()
        case .model:
            heading.stringValue = "What should she think with?"
            subheading.stringValue = "Vera Agent needs a model to talk to. Nothing you type here "
                + "leaves this Mac except the messages you send to the provider you pick."
            content = modelPane()
        case .voice:
            heading.stringValue = "Would you like to talk to her?"
            subheading.stringValue = "Optional, and off until you switch it on."
            content = voicePane()
        }

        content.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: body.topAnchor),
            content.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            content.bottomAnchor.constraint(lessThanOrEqualTo: body.bottomAnchor),
        ])

        backButton.isHidden = !firstRun || page == Page.allCases.first
        nextButton.title = !firstRun ? "Done"
            : (page == Page.allCases.last ? "Start Using Hermes" : "Continue")
        renderDots()
    }

    private func renderDots() {
        dots.arrangedSubviews.forEach { dots.removeArrangedSubview($0); $0.removeFromSuperview() }
        guard firstRun else { return }
        for step in Page.allCases {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            dot.layer?.backgroundColor = step == page
                ? NSColor.controlAccentColor.cgColor
                : NSColor.tertiaryLabelColor.cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 8).isActive = true
            dots.addArrangedSubview(dot)
        }
    }

    // MARK: - Pane 1: character

    private func characterPane() -> NSView {
        let grid = NSStackView()
        grid.orientation = .horizontal
        grid.distribution = .fillEqually
        grid.spacing = 12

        // ponytail: a single row, not a wrapping grid. Four characters fit; the
        // day there are twelve this wants an NSCollectionView.
        for entry in Character.all.prefix(5) {
            grid.addArrangedSubview(characterTile(entry))
        }

        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = Character.all.count > 5
        scroll.drawsBackground = false
        scroll.documentView = grid
        grid.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: scroll.topAnchor),
            grid.heightAnchor.constraint(equalToConstant: 250),
        ])
        return scroll
    }

    private func characterTile(_ entry: Character.Entry) -> NSView {
        let selected = entry.name == Character.saved

        let tile = NSButton()
        tile.title = ""
        tile.bezelStyle = .shadowlessSquare
        tile.isBordered = false
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 10
        tile.layer?.borderWidth = selected ? 3 : 1
        tile.layer?.borderColor = selected
            ? NSColor.controlAccentColor.cgColor
            : NSColor.separatorColor.cgColor
        tile.target = self
        tile.action = #selector(pickCharacter(_:))
        tile.identifier = NSUserInterfaceItemIdentifier(entry.name)

        let image = NSImageView()
        // The portrait is a 4x2 sheet of expressions; the first cell is the
        // neutral head, which is the one worth showing in a picker.
        image.image = entry.portrait.flatMap { Self.firstCell(of: $0) }
        image.imageScaling = .scaleProportionallyUpOrDown
        // Every character is drawn at a pixel scale, and interpolation turns
        // them to mush at tile size.
        image.layer?.magnificationFilter = .nearest

        let name = NSTextField(labelWithString: entry.label)
        name.alignment = .center
        name.font = .systemFont(ofSize: 13, weight: selected ? .semibold : .regular)

        let stack = NSStackView(views: [image, name])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: tile.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -12),
            image.heightAnchor.constraint(equalToConstant: 150),
        ])
        return tile
    }

    /// The top-left cell of a 4×2 portrait sheet — the neutral expression.
    private static func firstCell(of url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let full = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let w = full.width / 4, h = full.height / 2
        guard w > 0, h > 0,
              let cell = full.cropping(to: CGRect(x: 0, y: 0, width: w, height: h))
        else { return NSImage(cgImage: full, size: .zero) }
        return NSImage(cgImage: cell, size: NSSize(width: w, height: h))
    }

    @objc private func pickCharacter(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue, name != Character.saved else { return }
        Character.saved = name
        Character.apply()
        characterChanged = true
        render()
    }

    // MARK: - Pane 2: model

    private func modelPane() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12

        kindPopup.removeAllItems()
        kindPopup.target = self
        kindPopup.action = #selector(kindChanged)
        // The two agent backends and the three BYOK providers are one list to
        // someone choosing, so they are one popup — which of them is a "backend"
        // and which a "provider kind" is our vocabulary, not theirs.
        kindPopup.addItem(withTitle: "Hermes Agent")
        kindPopup.lastItem?.representedObject = "backend:hermes"
        kindPopup.addItem(withTitle: "Claude Code (this Mac)")
        kindPopup.lastItem?.representedObject = "backend:claude"
        kindPopup.menu?.addItem(.separator())
        for kind in DirectProvider.kinds {
            kindPopup.addItem(withTitle: kind.label)
            kindPopup.lastItem?.representedObject = "direct:\(kind.id)"
        }
        let want = chosenBackend == "direct"
            ? "direct:\(DirectProvider.savedKind)" : "backend:\(chosenBackend)"
        kindPopup.selectItem(at: kindPopup.itemArray.firstIndex {
            ($0.representedObject as? String) == want
        } ?? 0)

        baseField.placeholderString = "Address"
        baseField.stringValue = DirectProvider.savedBase
        keyField.placeholderString = "API key"
        keyField.stringValue = DirectProvider.key
        modelField.usesDataSource = false
        modelField.completes = true
        modelField.stringValue = DirectProvider.savedModel
        modelStatus.font = .systemFont(ofSize: 11)
        modelStatus.textColor = .secondaryLabelColor

        commandField.placeholderString = "llama-server -hf … --port 8080"
        commandField.stringValue = DirectProvider.savedCommand
        commandField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        launchButton.title = "Start"
        launchButton.bezelStyle = .rounded
        launchButton.target = self
        launchButton.action = #selector(launchServer)

        stack.addArrangedSubview(row("Provider", kindPopup))
        stack.addArrangedSubview(row("Address", baseField))
        stack.addArrangedSubview(row("API key", keyField))
        stack.addArrangedSubview(row("Model", modelField))
        stack.addArrangedSubview(row("Server", commandField))
        stack.addArrangedSubview(row("", launchButton))
        stack.addArrangedSubview(modelStatus)

        let getKey = NSButton(title: "Get an API key…", target: self, action: #selector(openKeyPage))
        getKey.bezelStyle = .inline
        getKey.isBordered = false
        getKey.contentTintColor = .linkColor
        stack.addArrangedSubview(getKey)

        let test = NSButton(title: "Test Connection", target: self, action: #selector(testConnection))
        test.bezelStyle = .rounded
        stack.addArrangedSubview(test)

        for field in [baseField, keyField, commandField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 340).isActive = true
        }
        modelField.translatesAutoresizingMaskIntoConstraints = false
        modelField.widthAnchor.constraint(equalToConstant: 340).isActive = true

        updateModelFields()
        return stack
    }

    private func row(_ label: String, _ control: NSView) -> NSView {
        let name = NSTextField(labelWithString: label)
        name.alignment = .right
        name.translatesAutoresizingMaskIntoConstraints = false
        name.widthAnchor.constraint(equalToConstant: 80).isActive = true
        let stack = NSStackView(views: [name, control])
        stack.orientation = .horizontal
        stack.spacing = 10
        return stack
    }

    /// Show only the fields the selected provider actually has. Ollama needs no
    /// key; the two agent backends need neither address nor key.
    private func updateModelFields() {
        let selection = (kindPopup.selectedItem?.representedObject as? String) ?? "backend:hermes"
        let isDirect = selection.hasPrefix("direct:")
        let kind = isDirect ? DirectProvider.kind(String(selection.dropFirst(7))) : nil

        baseField.superview?.isHidden = !isDirect
        keyField.superview?.isHidden = !(kind?.needsKey ?? false)
        modelField.superview?.isHidden = !isDirect
        modelStatus.isHidden = !isDirect
        commandField.superview?.isHidden = !isDirect
        launchButton.superview?.isHidden = !isDirect
        launchButton.title = LocalServer.isRunning(LocalServer.model) ? "Restart" : "Start"

        if let kind {
            baseField.placeholderString = kind.placeholder
            modelStatus.stringValue = kind.id == "ollama"
                ? "Nothing leaves this Mac. Needs Ollama running — ollama serve."
                : "Your key is stored in the macOS Keychain, never in a file."
        }
        if !isDirect {
            modelStatus.stringValue = ""
        }
        refreshModelList()
    }

    private func refreshModelList() {
        guard chosenBackendIsDirect else { return }
        // Save first: the list comes from the provider, and the provider is not
        // reachable until it has an address and a key.
        commitModelPane(pushKey: true)
        DirectProvider.models(proxy: proxy) { [weak self] models in
            guard let self, !models.isEmpty else { return }
            let typed = self.modelField.stringValue
            self.modelField.removeAllItems()
            self.modelField.addItems(withObjectValues: models)
            if typed.isEmpty, let first = models.first { self.modelField.stringValue = first }
        }
    }

    private var chosenBackendIsDirect: Bool {
        ((kindPopup.selectedItem?.representedObject as? String) ?? "").hasPrefix("direct:")
    }

    @objc private func kindChanged() {
        guard let selection = kindPopup.selectedItem?.representedObject as? String else { return }
        if selection.hasPrefix("direct:") {
            chosenBackend = "direct"
            DirectProvider.savedKind = String(selection.dropFirst(7))
            // Re-read: base, model and key are all stored per kind.
            baseField.stringValue = DirectProvider.savedBase
            keyField.stringValue = DirectProvider.key
            modelField.stringValue = DirectProvider.savedModel
            commandField.stringValue = DirectProvider.savedCommand
            modelField.removeAllItems()
        } else {
            chosenBackend = String(selection.dropFirst(8))
        }
        updateModelFields()
    }

    @objc private func openKeyPage() {
        let selection = (kindPopup.selectedItem?.representedObject as? String) ?? ""
        guard selection.hasPrefix("direct:") else { return }
        let kind = DirectProvider.kind(String(selection.dropFirst(7)))
        guard !kind.keyURL.isEmpty, let url = URL(string: kind.keyURL) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func launchServer() {
        commitModelPane(pushKey: true)
        let command = commandField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else {
            modelStatus.stringValue = "Nothing to start — the Server box is empty."
            modelStatus.textColor = .secondaryLabelColor
            return
        }
        do {
            try LocalServer.start(LocalServer.model, command)
        } catch {
            modelStatus.stringValue = "Could not start it — \(error.localizedDescription)"
            modelStatus.textColor = .systemRed
            return
        }
        launchButton.title = "Restart"
        modelStatus.stringValue = "Starting…"
        modelStatus.textColor = .secondaryLabelColor
        // Loading several GB of weights takes longer than one health check is
        // willing to wait, so poll rather than declaring it dead on the first no.
        waitForServer(attemptsLeft: 20)
    }

    private func waitForServer(attemptsLeft: Int) {
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/health")
        else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let body = data.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            let ok = (body?["ok"] as? Bool) ?? false
            DispatchQueue.main.async {
                guard let self else { return }
                if ok {
                    self.modelStatus.stringValue = "Running — \((body?["detail"] as? String) ?? "")"
                    self.modelStatus.textColor = .systemGreen
                    self.refreshModelList()
                } else if attemptsLeft > 0, LocalServer.isRunning(LocalServer.model) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        self.waitForServer(attemptsLeft: attemptsLeft - 1)
                    }
                } else {
                    // Either the command exited or it never listened. Both mean
                    // the same thing to someone looking at this pane.
                    self.launchButton.title = "Start"
                    self.modelStatus.stringValue = LocalServer.isRunning(LocalServer.model)
                        ? "Started, but nothing is answering at that address yet."
                        : "The command exited. Check it runs in Terminal."
                    self.modelStatus.textColor = .systemRed
                }
            }
        }.resume()
    }

    @objc private func testConnection() {
        commitModelPane(pushKey: true)
        modelStatus.stringValue = "Checking…"
        modelStatus.textColor = .secondaryLabelColor
        guard let proxy, let url = URL(string: "http://127.0.0.1:\(proxy.port)/api/health")
        else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, response, error in
            let body = data.flatMap {
                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
            }
            let ok = (body?["ok"] as? Bool) ?? false
            let detail = (body?["detail"] as? String) ?? error?.localizedDescription ?? ""
            DispatchQueue.main.async {
                guard let self else { return }
                self.modelStatus.stringValue = ok ? "Connected — \(detail)" : "Not reachable — \(detail)"
                self.modelStatus.textColor = ok ? .systemGreen : .systemRed
            }
        }.resume()
    }

    /// Persist what is on screen. Called on every navigation away from the pane
    /// and before anything that needs the provider to be live.
    private func commitModelPane(pushKey: Bool) {
        guard !kindPopup.itemArray.isEmpty else { return }
        if chosenBackendIsDirect {
            DirectProvider.savedBase = baseField.stringValue
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DirectProvider.savedModel = modelField.stringValue
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DirectProvider.savedCommand = commandField.stringValue
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if pushKey { DirectProvider.key = keyField.stringValue }
            DirectProvider.push(proxy: proxy)
        }
        guard chosenBackend != Backend.saved else { return }
        Backend.select(chosenBackend, proxy: proxy) { _, _ in }
    }

    // MARK: - Pane 3: voice

    private func voicePane() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14

        // The explanation comes *before* the system prompt, deliberately. A
        // desktop pet that asks for the microphone with no preamble reads as
        // spyware, and the honest answer — that recognition is on-device — is
        // the reassuring one, so there is no reason to make people guess it.
        let explain = NSTextField(wrappingLabelWithString: """
            Say "Hey Mia" and she answers. macOS transcribes speech on this \
            Mac — the audio never leaves it, and nothing is recorded or saved. \
            Only the words after the wake phrase are sent to the model you chose \
            on the previous step, exactly like typing them.

            She listens only while Voice Chat is on. macOS shows an orange dot \
            in the menu bar the whole time, and you can switch it off from the \
            menu bar icon whenever you like.
            """)
        explain.font = .systemFont(ofSize: 13)
        stack.addArrangedSubview(explain)

        let enable = NSButton(title: "Turn On Voice Chat", target: self,
                              action: #selector(enableVoice))
        enable.bezelStyle = .rounded
        stack.addArrangedSubview(enable)

        let status = NSTextField(labelWithString: voice.enabled
            ? "Voice chat is on." : "You can turn this on later from the menu bar.")
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.identifier = NSUserInterfaceItemIdentifier("voiceStatus")
        stack.addArrangedSubview(status)

        explain.translatesAutoresizingMaskIntoConstraints = false
        explain.widthAnchor.constraint(equalToConstant: 490).isActive = true
        return stack
    }

    @objc private func enableVoice() {
        // Setting `enabled` is what triggers the two system prompts, which is
        // why this pane exists to precede it.
        voice.enabled = true
        let status = body.subviews.first?.subviews.first {
            $0.identifier?.rawValue == "voiceStatus"
        } as? NSTextField
        status?.stringValue = "Voice chat is on. Say \"\(voice.wakeWord)\" to try it."
    }

    // MARK: - Navigation

    @objc private func goBack() {
        commitIfNeeded()
        guard let index = Page.allCases.firstIndex(of: page), index > 0 else { return }
        page = Page.allCases[index - 1]
        render()
    }

    @objc private func goNext() {
        commitIfNeeded()
        guard firstRun, let index = Page.allCases.firstIndex(of: page),
              index + 1 < Page.allCases.count
        else {
            finish()
            return
        }
        page = Page.allCases[index + 1]
        render()
    }

    private func commitIfNeeded() {
        if page == .model { commitModelPane(pushKey: true) }
    }

    private func finish() {
        Self.completed = true
        close()
        onFinish(characterChanged)
        characterChanged = false
    }
}
