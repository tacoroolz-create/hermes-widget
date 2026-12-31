import AppKit

/// The servers Hermes talks to, and the commands that start them.
///
/// Three of them — the model behind the agent, the voice she speaks in, the
/// recogniser that hears you — and until now each was configured somewhere
/// different, or not at all: the model in the setup pane, the two voice
/// addresses in the voice panel with no way to launch either. A local server is
/// a command, an address and a thing to pick from it, three times over, so it is
/// one window with the same three rows three times.
///
/// The launch commands are why this exists. A voice server that has to be
/// started in a terminal before she can talk is a feature you stop using.
final class EndpointsController: NSWindowController, NSWindowDelegate {
    private let voice: Voice
    /// Told when the model settings change, so a running serve.py hears about it
    /// without the conversation on screen being dropped — the setup pane's job,
    /// borrowed.
    private let onModelChange: () -> Void

    private let speakCommand = NSTextField(string: "")
    private let speakAddress = NSTextField(string: "")
    private let speakVoice = NSPopUpButton()
    private let speakStatus = NSTextField(labelWithString: "")

    private let listenCommand = NSTextField(string: "")
    private let listenAddress = NSTextField(string: "")
    private let listenStatus = NSTextField(labelWithString: "")

    private let modelCommand = NSTextField(string: "")
    private let modelAddress = NSTextField(string: "")
    private let modelName = NSTextField(string: "")
    private let modelStatus = NSTextField(labelWithString: "")

    private var tick: Timer?

    init(voice: Voice, onModelChange: @escaping () -> Void) {
        self.voice = voice
        self.onModelChange = onModelChange
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 10),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Endpoints"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        super.init(window: panel)
        panel.delegate = self
        panel.contentView = build()
        panel.setContentSize(panel.contentView!.fittingSize)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Layout

    private func build() -> NSView {
        for field in [speakCommand, speakAddress, listenCommand, listenAddress,
                      modelCommand, modelAddress, modelName] {
            field.target = self
            field.action = #selector(save)
            field.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        }
        speakCommand.placeholderString = "python3 ~/kokoro_server.py"
        speakAddress.placeholderString = "System synthesiser (Apple)"
        listenCommand.placeholderString = "whisper-server --port 8000"
        listenAddress.placeholderString = "On-device (Apple)"
        modelCommand.placeholderString = "llama-server -hf … --port 8080"
        modelAddress.placeholderString = DirectProvider.kind(DirectProvider.savedKind).placeholder
        modelName.placeholderString = "model name the server answers to"

        speakVoice.target = self
        speakVoice.action = #selector(pickVoice)

        for label in [speakStatus, listenStatus, modelStatus] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
        }

        let stack = NSStackView(views: [
            heading("Voice — how she speaks"),
            row("Launch", speakCommand, button: "Start", action: #selector(startSpeaking)),
            row("Address", speakAddress),
            row("Voice", speakVoice, button: "Test", action: #selector(testVoice)),
            speakStatus,
            note("""
                Any server speaking the OpenAI shape (Kokoro) or Voicebox's. The \
                voices it offers appear above and under the menu bar icon ▸ \
                Voice; the choice is per character.
                """),
            NSBox(),

            heading("Speech — how she hears you"),
            row("Launch", listenCommand, button: "Start", action: #selector(startListening)),
            row("Address", listenAddress),
            listenStatus,
            note("""
                Blank is Apple's on-device recogniser, which needs nothing. \
                Anything else wants the full path, e.g. \
                http://127.0.0.1:8000/v1/audio/transcriptions
                """),
            NSBox(),

            heading("Model — what answers you"),
            row("Launch", modelCommand, button: "Start", action: #selector(startModel)),
            row("Address", modelAddress),
            row("Model", modelName),
            modelStatus,
            note("""
                Which provider these belong to, and its key, stay under \
                Agent ▸ Set Up Model… — this is the same setting, closer to the \
                command that serves it.
                """),
            NSBox(),

            note("""
                Commands run in your login shell, so `~` and a virtualenv's own \
                python resolve the way they do in a terminal. They are started \
                when Hermes needs them and stopped when Hermes quits — one \
                already listening on the address is left alone rather than \
                started twice.
                """),
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.widthAnchor.constraint(equalToConstant: 460).isActive = true
        return stack
    }

    private func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        return label
    }

    private func note(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.widthAnchor.constraint(equalToConstant: 420).isActive = true
        return label
    }

    private func row(_ title: String, _ control: NSView,
                     button: String? = nil, action: Selector? = nil) -> NSView {
        let name = NSTextField(labelWithString: title)
        name.alignment = .right
        name.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        name.widthAnchor.constraint(equalToConstant: 60).isActive = true
        var views: [NSView] = [name, control]
        if let button, let action {
            let push = NSButton(title: button, target: self, action: action)
            push.bezelStyle = .rounded
            push.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            views.append(push)
            control.widthAnchor.constraint(equalToConstant: 280).isActive = true
        } else {
            control.widthAnchor.constraint(equalToConstant: 340).isActive = true
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .firstBaseline
        return stack
    }

    // MARK: - Live

    override func showWindow(_ sender: Any?) {
        refresh()
        // Statuses go stale on their own — a server takes a while to bind, and
        // one started in a terminal can go away without telling anyone.
        tick = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.showStatus()
        }
        NSApp.activate(ignoringOtherApps: true)   // an accessory app is never frontmost
        super.showWindow(sender)
        window?.orderFrontRegardless()   // activation may be refused; this is not
    }

    func windowWillClose(_ note: Notification) {
        tick?.invalidate()
        tick = nil
    }

    private func refresh() {
        speakCommand.stringValue = voice.speakingCommand
        speakAddress.stringValue = voice.voiceboxURL
        listenCommand.stringValue = voice.listeningCommand
        listenAddress.stringValue = voice.speechURL
        modelCommand.stringValue = DirectProvider.savedCommand
        modelAddress.stringValue = DirectProvider.savedBase
        modelName.stringValue = DirectProvider.savedModel
        showVoices()
        showStatus()
    }

    /// The voices the address offers, both shapes, plus the system default.
    /// Rebuilt rather than ticked: a server that has just been started answers
    /// this a few seconds after it answers nothing.
    private func showVoices() {
        speakVoice.removeAllItems()
        speakVoice.addItem(withTitle: "System Default")
        speakVoice.lastItem?.representedObject = ""
        for entry in SpeechService.voices {
            speakVoice.addItem(withTitle: entry.label)
            speakVoice.lastItem?.representedObject = Voice.kokoroPrefix + entry.id
        }
        for profile in Voicebox.profiles {
            speakVoice.addItem(withTitle: profile.name)
            speakVoice.lastItem?.representedObject = Voice.voiceboxPrefix + profile.id
        }
        let chosen = voice.voiceIdentifier
        // An Apple voice is a real choice too, and it is not in this list —
        // the menu bar's Voice submenu is where the thirty of those live.
        if let index = speakVoice.itemArray.firstIndex(where: {
            $0.representedObject as? String == chosen
        }) {
            speakVoice.selectItem(at: index)
        } else if !chosen.isEmpty {
            speakVoice.addItem(withTitle: Voice.voices.first { $0.identifier == chosen }?.name
                               ?? chosen)
            speakVoice.lastItem?.representedObject = chosen
            speakVoice.selectItem(at: speakVoice.numberOfItems - 1)
        }
    }

    private func showStatus() {
        speakStatus.stringValue = status(LocalServer.speaking, address: voice.voiceboxURL,
                                         idle: "Apple's synthesiser — nothing to run.")
        listenStatus.stringValue = status(LocalServer.listening, address: voice.speechURL,
                                          idle: "Apple's recogniser — nothing to run.")
        modelStatus.stringValue = status(LocalServer.model, address: DirectProvider.savedBase,
                                         idle: "Nothing started from here.")
    }

    /// What a section can honestly say without a probe of its own. Reachability
    /// is `ensure`'s business and it only asks when it is about to start
    /// something; a status line that pinged three servers every two seconds
    /// would be a lot of nothing on the network.
    private func status(_ id: String, address: String, idle: String) -> String {
        if LocalServer.isRunning(id) { return "Running — started by Hermes, stops when it quits." }
        return address.isEmpty ? idle : "Not started by Hermes. Whatever is on \(address) answers."
    }

    // MARK: - Actions

    @objc private func save() {
        voice.speakingCommand = speakCommand.stringValue
        voice.listeningCommand = listenCommand.stringValue
        // Setting these restarts capture and refetches the voice lists, so they
        // are only written when they actually changed.
        if voice.voiceboxURL != speakAddress.stringValue.trimmed {
            voice.voiceboxURL = speakAddress.stringValue
        }
        if voice.speechURL != listenAddress.stringValue.trimmed {
            voice.speechURL = listenAddress.stringValue
        }
        let modelChanged = DirectProvider.savedCommand != modelCommand.stringValue
            || DirectProvider.savedBase != modelAddress.stringValue
            || DirectProvider.savedModel != modelName.stringValue
        DirectProvider.savedCommand = modelCommand.stringValue
        DirectProvider.savedBase = modelAddress.stringValue.trimmed
        DirectProvider.savedModel = modelName.stringValue.trimmed
        if modelChanged { onModelChange() }
        // A new address has new voices, a beat behind the field being typed in.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.showVoices()
        }
        showStatus()
    }

    @objc private func pickVoice() {
        guard let id = speakVoice.selectedItem?.representedObject as? String else { return }
        voice.voiceIdentifier = id
    }

    @objc private func testVoice() {
        save()
        voice.speak("This is the voice I will answer you in.", force: true)
    }

    @objc private func startSpeaking() { launch(LocalServer.speaking, voice.speakingCommand) }
    @objc private func startListening() { launch(LocalServer.listening, voice.listeningCommand) }
    @objc private func startModel() { launch(LocalServer.model, DirectProvider.savedCommand) }

    /// Start, or restart — the button is deliberately not a toggle. A server
    /// that is up but wedged is the case this is for, and "Stop" on its own is
    /// not something anyone came here to do.
    private func launch(_ id: String, _ command: String) {
        save()
        guard !command.trimmed.isEmpty else {
            return warn("There is no command to run in that box yet.")
        }
        do {
            try LocalServer.start(id, command)
        } catch {
            return warn(error.localizedDescription)
        }
        showStatus()
        // Loading a model takes seconds to a minute; the voices appearing is how
        // you know it finished.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self else { return }
            Voicebox.refresh(self.voice.voiceboxURL) { self.showVoices() }
            SpeechService.refreshVoices(self.voice.resolvedSpeechURL) { self.showVoices() }
        }
    }

    private func warn(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "Could not start that server"
        alert.informativeText = text
        alert.runModal()
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
