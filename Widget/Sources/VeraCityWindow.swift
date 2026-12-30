import AppKit
import SceneKit

/// Callbacks the Vera City chrome needs from the existing app delegate.
protocol VeraCityHost: AnyObject {
    func veraCitySubmit(_ text: String)
    func veraCityMic()
    func veraCityChip(_ name: String)
    func veraCityNowPlayingPause()
    func veraCityNowPlayingStop()
    func veraCityNowPlayingSkip()
    func veraCitySetBackend(_ id: String)
    func veraCityOpenSchedule()
    func veraCityOpenMemory()
    func veraCityOpenModelSetup()
    func veraCityOpenSettings()
    func veraCityOpenStations()
    func veraCitySetEvenLight(_ on: Bool)
    func veraCitySetLighting(_ mode: GardenLighting.Mode)
    func veraCityPlayEmote(_ name: String)
    func veraCityNowPlaying() -> (title: String, active: Bool)
    func veraCityFocusText() -> String?
    func veraCityVoiceEnabled() -> Bool
    func veraCityBackendTitle() -> String
    func veraCityVoiceSnapshot() -> VeraCityVoiceSnapshot
    func veraCityVoiceAction(_ action: VeraCityVoiceAction)
    func veraCityPrepareVoiceMenu()
}

/// Split window: SceneKit garden on the left, status + chat on the right.
final class VeraCityWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    weak var host: VeraCityHost?
    let garden = GardenSceneController()
    private let scnView = SCNView()
    private let split = NSSplitView()
    private let transcript = NSTextView()
    private let input = NSTextField()
    private let nowPlaying = NSTextField(labelWithString: "Nothing playing")
    private let focusLabel = NSTextField(labelWithString: "")
    private let voiceDot = NSView()
    private let menuStack = NSStackView()
    private let menuPanel = NSView()
    private let evenLightBarButton = VeraCityControlButton(title: "Even Light", target: nil, action: nil)
    private let evenLightMenuButton = VeraCityControlButton(title: "Even Light: Off", target: nil, action: nil)
    private let voiceMenuButton = VeraCityControlButton(title: "Voice ▾", target: nil, action: nil)
    private let voiceStatus = NSTextField(labelWithString: "Mic Off · System Default")
    private var menuOpen = false
    private var statusTimer: Timer?
    var onHidden: (() -> Void)?
    var onShown: (() -> Void)?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "Vera City"
        window.minSize = NSSize(width: 900, height: 560)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("VeraCityWindow")
        super.init(window: window)
        window.delegate = self
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = build()
        startStatusTimer()
        garden.onSnapshot = { _ in }
        refreshEvenLightButtons()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var isShown: Bool { window?.isVisible == true && window?.isMiniaturized == false }

    func showGarden() {
        scnView.isPlaying = true
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        onShown?()
        refreshStatus()
    }

    func hideGarden() {
        scnView.isPlaying = false
        window?.orderOut(nil)
        onHidden?()
    }

    func apply(intent: GardenIntent) {
        garden.apply(intent: intent)
    }

    func appendUser(_ text: String) {
        let line = "You: \(text)"
        if transcript.string.hasSuffix(line) { return }
        append(prefix: "You", text: text)
    }
    func appendVera(_ text: String) { append(prefix: "Vera", text: text) }
    func appendSystem(_ text: String) { append(prefix: nil, text: text) }

    func insert(_ text: String) {
        input.stringValue = input.stringValue.isEmpty ? text : input.stringValue + " " + text
        window?.makeFirstResponder(input)
    }

    func setLighting(_ mode: GardenLighting.Mode) {
        garden.lighting.setMode(mode)
    }

    func setEvenLight(_ on: Bool) {
        garden.lighting.setEvenLight(on)
        refreshEvenLightButtons()
    }

    func playEmote(_ name: String) {
        garden.playEmote(name, manual: true)
    }

    func playExpression(_ expression: String) {
        garden.playExpression(expression)
    }

    // MARK: - Layout

    private func build() -> NSView {
        split.isVertical = true
        split.dividerStyle = .thin

        scnView.scene = garden.scene
        scnView.pointOfView = garden.cameraNode
        scnView.allowsCameraControl = true
        scnView.preferredFramesPerSecond = 30
        scnView.antialiasingMode = .multisampling4X
        scnView.autoenablesDefaultLighting = false
        scnView.isPlaying = true
        scnView.loops = true
        scnView.backgroundColor = NSColor(calibratedRed: 0.62, green: 0.80, blue: 0.95, alpha: 1)

        let right = buildRightPane()
        split.addArrangedSubview(scnView)
        split.addArrangedSubview(right)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 1)

        DispatchQueue.main.async { [weak self] in
            guard let self, let width = self.window?.contentView?.bounds.width else { return }
            self.split.setPosition(width * 0.68, ofDividerAt: 0)
        }
        return split
    }

    private func buildRightPane() -> NSView {
        let pane = NSView()
        pane.wantsLayer = true
        pane.appearance = NSAppearance(named: .aqua)
        pane.layer?.backgroundColor = Self.beige.cgColor

        let title = NSTextField(labelWithString: "Vera City")
        title.font = Self.serif(22, weight: .semibold)
        title.textColor = Self.ink
        title.drawsBackground = false
        voiceDot.wantsLayer = true
        voiceDot.layer?.cornerRadius = 5
        voiceDot.layer?.backgroundColor = NSColor.systemGray.cgColor
        voiceDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            voiceDot.widthAnchor.constraint(equalToConstant: 10),
            voiceDot.heightAnchor.constraint(equalToConstant: 10),
        ])
        styleControl(evenLightBarButton, title: "Even Light")
        evenLightBarButton.target = self
        evenLightBarButton.action = #selector(evenLightPressed)
        evenLightBarButton.setButtonType(.toggle)
        let burger = styledButton("☰", #selector(toggleMenu))

        let header = NSStackView(views: [title, NSView(), evenLightBarButton, voiceDot, burger])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8

        menuStack.orientation = .vertical
        menuStack.alignment = .leading
        menuStack.spacing = 6
        fillMenu()
        styleMenuPanel()

        nowPlaying.font = Self.sans(13, weight: .medium)
        nowPlaying.textColor = Self.ink
        nowPlaying.drawsBackground = false
        nowPlaying.lineBreakMode = .byTruncatingTail
        focusLabel.font = Self.sans(22, weight: .medium)
        focusLabel.textColor = Self.ink
        focusLabel.drawsBackground = false
        let pause = styledButton("Pause", #selector(pausePressed))
        let stop = styledButton("Stop", #selector(stopPressed))
        let skip = styledButton("Skip", #selector(skipPressed))
        let transport = NSStackView(views: [pause, stop, skip])
        transport.spacing = 6

        let chips = NSStackView(views: [
            styledButton("Chat", #selector(chipChat)),
            styledButton("Radio", #selector(chipRadio)),
            styledButton("Focus 20m", #selector(chipFocus)),
            styledButton("Roam", #selector(chipRoam)),
        ])
        chips.spacing = 6

        let status = NSStackView(views: [nowPlaying, transport, focusLabel, chips])
        status.orientation = .vertical
        status.alignment = .leading
        status.spacing = 8

        transcript.isEditable = false
        transcript.isRichText = false
        transcript.font = Self.sans(13, weight: .regular)
        transcript.textColor = Self.ink
        transcript.backgroundColor = NSColor(srgbRed: 1, green: 0.99, blue: 0.96, alpha: 1)
        transcript.insertionPointColor = Self.ink
        transcript.appearance = NSAppearance(named: .aqua)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = transcript
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        input.placeholderAttributedString = NSAttributedString(
            string: "Talk to Vera…",
            attributes: [
                .foregroundColor: NSColor(srgbRed: 0.35, green: 0.32, blue: 0.28, alpha: 1),
                .font: Self.sans(13, weight: .regular),
            ])
        input.font = Self.sans(13, weight: .regular)
        input.textColor = Self.ink
        input.backgroundColor = NSColor(srgbRed: 1, green: 0.99, blue: 0.96, alpha: 1)
        input.drawsBackground = true
        input.appearance = NSAppearance(named: .aqua)
        input.delegate = self
        input.target = self
        input.action = #selector(sendPressed)
        let send = styledButton("Send", #selector(sendPressed))
        let mic = styledButton("Mic", #selector(micPressed))
        let composer = NSStackView(views: [input, send, mic])
        composer.spacing = 6
        input.setContentHuggingPriority(.defaultLow, for: .horizontal)

        styleControl(voiceMenuButton, title: "Voice ▾")
        voiceMenuButton.target = self
        voiceMenuButton.action = #selector(voiceMenuPressed)
        voiceStatus.font = Self.sans(12, weight: .medium)
        voiceStatus.textColor = Self.ink
        voiceStatus.drawsBackground = false
        voiceStatus.lineBreakMode = .byTruncatingTail
        let voiceFooter = NSStackView(views: [voiceMenuButton, voiceStatus])
        voiceFooter.orientation = .horizontal
        voiceFooter.alignment = .centerY
        voiceFooter.spacing = 8

        let root = NSStackView(views: [header, menuPanel, status, scroll, composer, voiceFooter])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        root.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            root.topAnchor.constraint(equalTo: pane.topAnchor),
            root.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            pane.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 180),
            scroll.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            composer.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            voiceFooter.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            header.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
            menuPanel.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -24),
        ])
        return pane
    }

    private func fillMenu() {
        menuStack.addArrangedSubview(label("Backend"))
        let backends = NSStackView()
        backends.spacing = 4
        for (title, id) in Backend.all {
            let b = styledButton(title, #selector(backendPressed(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(id)
            backends.addArrangedSubview(b)
        }
        menuStack.addArrangedSubview(backends)
        menuStack.addArrangedSubview(button("Stations & Podcasts…", #selector(stationsPressed)))
        menuStack.addArrangedSubview(button("Schedule…", #selector(schedulePressed)))
        menuStack.addArrangedSubview(button("Memory…", #selector(memoryPressed)))
        menuStack.addArrangedSubview(button("Focus 20m", #selector(chipFocus)))
        menuStack.addArrangedSubview(label("Lighting"))
        evenLightMenuButton.target = self
        evenLightMenuButton.action = #selector(evenLightPressed)
        evenLightMenuButton.setButtonType(.toggle)
        styleMenuButton(evenLightMenuButton, title: "Even Light: Off")
        menuStack.addArrangedSubview(evenLightMenuButton)
        for mode in GardenLighting.Mode.allCases {
            let b = styledButton(mode.menuTitle, #selector(lightingPressed(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(mode.rawValue)
            menuStack.addArrangedSubview(b)
        }
        menuStack.addArrangedSubview(label("Emotes"))
        let emotes = NSStackView()
        emotes.spacing = 4
        for (title, id) in [("Laugh", "laugh"), ("Shrug", "shrug"), ("Sad", "sad"), ("Bow", "bow")] {
            let b = styledButton(title, #selector(emotePressed(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(id)
            emotes.addArrangedSubview(b)
        }
        menuStack.addArrangedSubview(emotes)
        menuStack.addArrangedSubview(button("Set Up Model…", #selector(modelPressed)))
        menuStack.addArrangedSubview(button("Settings…", #selector(settingsPressed)))
        refreshEvenLightButtons()
    }

    private func styleMenuPanel() {
        menuPanel.wantsLayer = true
        menuPanel.appearance = NSAppearance(named: .aqua)
        menuPanel.layer?.backgroundColor = Self.beige.cgColor
        menuPanel.layer?.cornerRadius = 8
        menuPanel.layer?.borderWidth = 1
        menuPanel.layer?.borderColor = Self.warmBorder.cgColor
        menuPanel.isHidden = true
        menuStack.translatesAutoresizingMaskIntoConstraints = false
        menuPanel.addSubview(menuStack)
        NSLayoutConstraint.activate([
            menuStack.leadingAnchor.constraint(equalTo: menuPanel.leadingAnchor, constant: 10),
            menuStack.trailingAnchor.constraint(equalTo: menuPanel.trailingAnchor, constant: -10),
            menuStack.topAnchor.constraint(equalTo: menuPanel.topAnchor, constant: 10),
            menuStack.bottomAnchor.constraint(equalTo: menuPanel.bottomAnchor, constant: -10),
        ])
    }

    private func styledButton(_ title: String, _ sel: Selector) -> NSButton {
        let b = VeraCityControlButton(title: title, target: self, action: sel)
        styleControl(b, title: title)
        return b
    }

    private func button(_ title: String, _ sel: Selector) -> NSButton {
        styledButton(title, sel)
    }

    private func label(_ text: String) -> NSTextField {
        let f = NSTextField(labelWithString: text)
        f.font = Self.serif(13, weight: .semibold)
        f.textColor = Self.ink
        f.drawsBackground = false
        return f
    }

    private func styleMenuButton(_ button: NSButton, title: String) {
        styleControl(button, title: title)
    }

    private func styleControl(_ button: NSButton, title: String, active: Bool = false) {
        button.appearance = NSAppearance(named: .aqua)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.contentTintColor = Self.ink
        button.attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: Self.ink,
            .font: Self.sans(12, weight: .medium),
        ])
        button.wantsLayer = true
        button.layer?.backgroundColor = (active ? Self.sage : Self.parchment).cgColor
        button.layer?.cornerRadius = 6
        button.layer?.borderWidth = 1
        button.layer?.borderColor = Self.warmBorder.cgColor
        if let custom = button as? VeraCityControlButton {
            custom.activeFill = active
            custom.refreshChrome()
        }
    }

    private func refreshEvenLightButtons() {
        let on = garden.lighting.evenLight
        evenLightBarButton.state = on ? .on : .off
        evenLightMenuButton.state = on ? .on : .off
        styleControl(evenLightBarButton, title: on ? "Even Light: On" : "Even Light", active: on)
        styleControl(evenLightMenuButton, title: on ? "Even Light: On" : "Even Light: Off", active: on)
        evenLightBarButton.target = self
        evenLightBarButton.action = #selector(evenLightPressed)
        evenLightMenuButton.target = self
        evenLightMenuButton.action = #selector(evenLightPressed)
    }

    static func serif(_ size: CGFloat, weight: NSFont.Weight) -> NSFont {
        NSFont(name: "Georgia", size: size)
            ?? NSFont(name: "New York", size: size)
            ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func sans(_ size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let name: String
        switch weight {
        case .medium, .semibold, .bold: name = "AvenirNext-Medium"
        default: name = "AvenirNext-Regular"
        }
        return NSFont(name: name, size: size) ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    static let beige = NSColor(srgbRed: 0.95, green: 0.91, blue: 0.84, alpha: 1)
    static let parchment = NSColor(srgbRed: 0.898, green: 0.843, blue: 0.745, alpha: 1) // #E5D7BE
    static let parchmentHover = NSColor(srgbRed: 0.847, green: 0.776, blue: 0.659, alpha: 1) // #D8C6A8
    static let sage = NSColor(srgbRed: 0.812, green: 0.878, blue: 0.800, alpha: 1) // #CFE0CC
    static let ink = NSColor(srgbRed: 0.102, green: 0.102, blue: 0.102, alpha: 1) // #1A1A1A
    static let warmBorder = NSColor(srgbRed: 0.725, green: 0.663, blue: 0.557, alpha: 1) // #B9A98E

    // MARK: - Status

    private func startStatusTimer() {
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
        RunLoop.main.add(timer, forMode: .common)
        statusTimer = timer
    }

    private func refreshStatus() {
        let playing = host?.veraCityNowPlaying() ?? (title: "Nothing playing", active: false)
        nowPlaying.stringValue = playing.active ? "Now Playing · \(playing.title)" : "Nothing playing"
        if let focus = host?.veraCityFocusText() {
            focusLabel.stringValue = focus
            focusLabel.isHidden = false
        } else {
            focusLabel.stringValue = ""
            focusLabel.isHidden = true
        }
        let voiceOn = host?.veraCityVoiceEnabled() ?? false
        voiceDot.layer?.backgroundColor = (voiceOn ? NSColor.systemGreen : NSColor.systemGray).cgColor
        refreshVoiceFooter()
    }

    private func refreshVoiceFooter() {
        let snapshot = host?.veraCityVoiceSnapshot() ?? VeraCityVoiceSnapshot(
            listenOn: false, conversationOpen: false, speaking: false, backgroundMode: false,
            voiceID: "", voiceName: "System Default", voices: [],
            inputID: "", inputs: [], outputID: "", outputs: [])
        voiceStatus.stringValue = VeraCityVoiceMenu.statusText(snapshot)
        voiceMenuButton.activeFill = snapshot.listenOn || snapshot.speaking
        voiceMenuButton.needsDisplay = true
    }

    private func append(prefix: String?, text: String) {
        let line = prefix.map { "\($0): \(text)" } ?? text
        let existing = transcript.string
        transcript.string = existing.isEmpty ? line : existing + "\n" + line
        transcript.scrollToEndOfDocument(nil)
    }

    // MARK: - Actions

    @objc private func toggleMenu() {
        menuOpen.toggle()
        menuPanel.isHidden = !menuOpen
    }

    @objc private func evenLightPressed() {
        setEvenLight(!garden.lighting.evenLight)
        host?.veraCitySetEvenLight(garden.lighting.evenLight)
    }

    @objc private func sendPressed() {
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input.stringValue = ""
        host?.veraCitySubmit(text)
    }

    @objc private func micPressed() {
        host?.veraCityMic()
        refreshVoiceFooter()
    }

    @objc private func voiceMenuPressed() {
        host?.veraCityPrepareVoiceMenu()
        let snapshot = host?.veraCityVoiceSnapshot() ?? VeraCityVoiceSnapshot(
            listenOn: false, conversationOpen: false, speaking: false, backgroundMode: false,
            voiceID: "", voiceName: "System Default", voices: [],
            inputID: "", inputs: [], outputID: "", outputs: [])
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .aqua)
        for item in VeraCityVoiceMenu.items(snapshot) {
            menu.addItem(menuItem(item))
        }
        let origin = NSPoint(x: 0, y: voiceMenuButton.bounds.height + 4)
        menu.popUp(positioning: nil, at: origin, in: voiceMenuButton)
        refreshVoiceFooter()
    }

    private func menuItem(_ model: VeraCityVoiceMenuItem) -> NSMenuItem {
        let item = NSMenuItem(title: model.title, action: nil, keyEquivalent: "")
        item.state = model.checked ? .on : .off
        item.isEnabled = model.enabled
        if !model.children.isEmpty {
            let submenu = NSMenu()
            submenu.appearance = NSAppearance(named: .aqua)
            for child in model.children {
                submenu.addItem(menuItem(child))
            }
            item.submenu = submenu
            return item
        }
        if let action = model.action {
            item.target = self
            item.action = #selector(voiceMenuItemPressed(_:))
            item.representedObject = VeraCityVoiceActionBox(action)
        }
        return item
    }

    @objc private func voiceMenuItemPressed(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? VeraCityVoiceActionBox else { return }
        host?.veraCityVoiceAction(box.action)
        refreshVoiceFooter()
    }
    @objc private func chipChat() { host?.veraCityChip("chat") }
    @objc private func chipRadio() { host?.veraCityChip("radio") }
    @objc private func chipFocus() { host?.veraCityChip("focus") }
    @objc private func chipRoam() { host?.veraCityChip("roam") }
    @objc private func pausePressed() { host?.veraCityNowPlayingPause() }
    @objc private func stopPressed() { host?.veraCityNowPlayingStop() }
    @objc private func skipPressed() { host?.veraCityNowPlayingSkip() }
    @objc private func stationsPressed() { host?.veraCityOpenStations() }
    @objc private func schedulePressed() { host?.veraCityOpenSchedule() }
    @objc private func memoryPressed() { host?.veraCityOpenMemory() }
    @objc private func settingsPressed() { host?.veraCityOpenSettings() }
    @objc private func modelPressed() { host?.veraCityOpenModelSetup() }

    @objc private func backendPressed(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue { host?.veraCitySetBackend(id) }
    }

    @objc private func emotePressed(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue {
            playEmote(id)
        }
    }

    @objc private func lightingPressed(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let mode = GardenLighting.Mode(rawValue: raw) else { return }
        setLighting(mode)
        host?.veraCitySetLighting(mode)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(insertNewline(_:)) {
            sendPressed()
            return true
        }
        return false
    }

    // MARK: - Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hideGarden()
        return false
    }

    func windowDidMiniaturize(_ notification: Notification) {
        scnView.isPlaying = false
        onHidden?()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        scnView.isPlaying = true
        onShown?()
    }
}

/// Boxes a voice action for NSMenuItem.representedObject.
private final class VeraCityVoiceActionBox: NSObject {
    let action: VeraCityVoiceAction
    init(_ action: VeraCityVoiceAction) { self.action = action }
}

/// Borderless parchment button. System bezels paint Dark Mode white titles
/// on the beige pane, so this control draws its own fill and charcoal label.
private final class VeraCityControlButton: NSButton {
    var activeFill = false
    private var hovering = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    convenience init(title: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        refreshChrome()
    }

    private func setup() {
        isBordered = false
        bezelStyle = .regularSquare
        appearance = NSAppearance(named: .aqua)
        wantsLayer = true
        setButtonType(.momentaryPushIn)
        contentTintColor = VeraCityWindowController.ink
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        refreshChrome()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        refreshChrome()
    }

    override var state: NSControl.StateValue {
        didSet { refreshChrome() }
    }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += 18
        size.height = max(size.height, 26)
        return size
    }

    func refreshChrome() {
        let fill: NSColor
        if activeFill || state == .on {
            fill = VeraCityWindowController.sage
        } else if hovering || isHighlighted {
            fill = VeraCityWindowController.parchmentHover
        } else {
            fill = VeraCityWindowController.parchment
        }
        layer?.backgroundColor = fill.cgColor
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = VeraCityWindowController.warmBorder.cgColor
        contentTintColor = VeraCityWindowController.ink
        attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: VeraCityWindowController.ink,
            .font: VeraCityWindowController.sans(12, weight: .medium),
        ])
    }
}
