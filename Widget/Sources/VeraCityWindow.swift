import AppKit
import RealityKit

/// Callbacks the Vera City chrome needs from the existing app delegate.
protocol VeraCityHost: AnyObject {
    func veraCitySubmit(_ text: String)
    func veraCityMic()
    func veraCityChip(_ name: String)
    func veraCityNowPlayingPause()
    func veraCityNowPlayingStop()
    func veraCityNowPlayingSkip()
    func veraCityNowPlayingPrevious()
    func veraCityNowPlayingPlayPause()
    func veraCitySetVolume(_ percent: Int)
    func veraCityVolume() -> Int
    func veraCityStations() -> [(id: String, name: String)]
    func veraCityPlayStation(_ id: String)
    func veraCityMusicSource() -> GardenMusicPanel.Source
    func veraCitySetMusicSource(_ source: GardenMusicPanel.Source)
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
    func veraCityMusicPlaying() -> Bool
    func veraCityFocusText() -> String?
    func veraCityVoiceEnabled() -> Bool
    func veraCityBackendTitle() -> String
    func veraCityVoiceSnapshot() -> VeraCityVoiceSnapshot
    func veraCityVoiceAction(_ action: VeraCityVoiceAction)
    func veraCityPrepareVoiceMenu()
    func veraCitySelectPersona(_ id: String)
    func veraCityApplyGardenPrompt(_ prompt: String)
    func veraCityRefreshSpeechHealth()
}

/// Split window: RealityKit garden on the left, status + chat on the right.
final class VeraCityWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    weak var host: VeraCityHost?
    let garden = GardenSceneController()
    private let gardenView = GardenSceneView()
    private let gardenHost = NSView()
    private let cameraOverlay = NSStackView()
    private let split = NSSplitView()
    private let transcript = NSTextView()
    private let input = NSTextField()
    private let nowPlayingBar = NSView()
    private let nowPlayingMarquee = GardenMarqueeLabel()
    private let nowPlayingPrev = NSButton()
    private let nowPlayingPlay = NSButton()
    private let nowPlayingNext = NSButton()
    private var menuScroll: NSScrollView?
    private var lightingButtons: [NSButton] = []
    private var backendButtons: [NSButton] = []
    private let timeSlider = NSSlider(value: 12, minValue: 0, maxValue: 24, target: nil, action: nil)
    private let timeLabel = NSTextField(labelWithString: "Live")
    private let liveClockButton = VeraCityControlButton(title: "Live Clock: On", target: nil, action: nil)
    private let rainSlider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let breezeSlider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let wildlifeSlider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let swayButton = VeraCityControlButton(title: "Sway to Music: On", target: nil, action: nil)
    private let catButton = VeraCityControlButton(title: "Garden Cat: On", target: nil, action: nil)
    private let dressLabel = NSTextField(labelWithString: "Dress")
    private let dressStack = NSStackView()
    private let veraCharacterButton = VeraCityControlButton(title: "Vera", target: nil, action: nil)
    private let miaCharacterButton = VeraCityControlButton(title: "Mia", target: nil, action: nil)
    private let gardenStageButton = VeraCityControlButton(title: "Tea Garden", target: nil, action: nil)
    private let apartmentStageButton = VeraCityControlButton(title: "Synthwave Apartment", target: nil, action: nil)
    private let promptButton = VeraCityControlButton(title: "Character Prompt…", target: nil, action: nil)
    private var cameraPresetButtons: [NSButton] = []
    private var dressButtons: [NSButton] = []
    private var titleLabel = NSTextField(labelWithString: "Vera City")
    private var paneView: NSView?
    private var transcriptScroll: NSScrollView?
    static var currentTheme = GardenTheme.tokens(for: .teaGarden)
    private let toastLabel = NSTextField(labelWithString: "")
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
        window.title = GardenPrompts.windowTitle(GardenRoster.restore().character)
        window.minSize = NSSize(width: 900, height: 560)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("VeraCityWindow")
        super.init(window: window)
        window.delegate = self
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = build()
        startStatusTimer()
        garden.onSnapshot = { _ in }
        garden.onToast = { [weak self] text in self?.showToast(text) }
        refreshEvenLightButtons()
        refreshCompanionButtons()
        applyChrome()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var isShown: Bool { window?.isVisible == true && window?.isMiniaturized == false }

    func showGarden() {
        gardenView.isHidden = false
        garden.setAmbienceRain(garden.ambience.rain)
        host?.veraCitySelectPersona(garden.character.rawValue)
        applyChrome()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        onShown?()
        refreshStatus()
    }

    func hideGarden() {
        gardenView.isHidden = true
        garden.ambienceEngine.stop()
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
    func appendVera(_ text: String) {
        append(prefix: GardenPrompts.senderLabel(garden.character), text: text)
    }
    func appendSystem(_ text: String) { append(prefix: nil, text: text) }

    func insert(_ text: String) {
        input.stringValue = input.stringValue.isEmpty ? text : input.stringValue + " " + text
        window?.makeFirstResponder(input)
        garden.noteTyping()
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

        garden.attach(to: gardenView)
        gardenView.environment.background = .color(
            NSColor(calibratedRed: 0.62, green: 0.80, blue: 0.95, alpha: 1))
        gardenView.onZoom = { [weak self] delta in self?.garden.zoomCamera(delta: delta) }
        gardenView.onOrbit = { [weak self] dx, dy in self?.garden.orbitCamera(deltaX: dx, deltaY: dy) }
        gardenView.onClick = { [weak self] point in self?.handleGardenClick(point) }

        gardenHost.wantsLayer = true
        gardenView.translatesAutoresizingMaskIntoConstraints = false
        gardenHost.addSubview(gardenView)
        buildCameraOverlay()
        buildNowPlayingBar()
        NSLayoutConstraint.activate([
            gardenView.leadingAnchor.constraint(equalTo: gardenHost.leadingAnchor),
            gardenView.trailingAnchor.constraint(equalTo: gardenHost.trailingAnchor),
            gardenView.topAnchor.constraint(equalTo: gardenHost.topAnchor),
            gardenView.bottomAnchor.constraint(equalTo: gardenHost.bottomAnchor),
        ])

        let right = buildRightPane()
        split.addArrangedSubview(gardenHost)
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
        paneView = pane

        let title = NSTextField(labelWithString: GardenPrompts.windowTitle(garden.character))
        titleLabel = title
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

        focusLabel.font = Self.sans(22, weight: .medium)
        focusLabel.textColor = Self.ink
        focusLabel.drawsBackground = false
        toastLabel.font = Self.sans(12, weight: .medium)
        toastLabel.textColor = Self.ink
        toastLabel.drawsBackground = false
        toastLabel.isHidden = true
        let chips = NSStackView(views: [
            styledButton("Chat", #selector(chipChat)),
            styledButton("Radio", #selector(chipRadio)),
            styledButton("Focus 20m", #selector(chipFocus)),
            styledButton("Roam", #selector(chipRoam)),
        ])
        chips.spacing = 6

        let status = NSStackView(views: [toastLabel, focusLabel, chips])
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
        transcriptScroll = scroll

        input.placeholderAttributedString = NSAttributedString(
            string: GardenPrompts.inputPlaceholder(garden.character),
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
        backendButtons.removeAll()
        for (title, id) in Backend.all {
            let b = styledButton(title, #selector(backendPressed(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(id)
            backendButtons.append(b)
            backends.addArrangedSubview(b)
        }
        menuStack.addArrangedSubview(backends)
        menuStack.addArrangedSubview(button("Stations & Podcasts…", #selector(stationsPressed)))
        menuStack.addArrangedSubview(button("Schedule…", #selector(schedulePressed)))
        menuStack.addArrangedSubview(button("Memory…", #selector(memoryPressed)))
        menuStack.addArrangedSubview(button("Focus 20m", #selector(chipFocus)))
        menuStack.addArrangedSubview(label("Character"))
        veraCharacterButton.target = self
        veraCharacterButton.action = #selector(veraCharacterPressed)
        styleControl(veraCharacterButton, title: "Vera", active: true)
        miaCharacterButton.target = self
        miaCharacterButton.action = #selector(miaCharacterPressed)
        styleControl(miaCharacterButton, title: "Mia")
        let characters = NSStackView(views: [veraCharacterButton, miaCharacterButton])
        characters.spacing = 4
        menuStack.addArrangedSubview(characters)
        promptButton.target = self
        promptButton.action = #selector(promptPressed)
        styleControl(promptButton, title: "Character Prompt…")
        menuStack.addArrangedSubview(promptButton)
        menuStack.addArrangedSubview(label("Stage"))
        gardenStageButton.target = self
        gardenStageButton.action = #selector(gardenStagePressed)
        styleControl(gardenStageButton, title: "Tea Garden", active: true)
        apartmentStageButton.target = self
        apartmentStageButton.action = #selector(apartmentStagePressed)
        styleControl(apartmentStageButton, title: "Synthwave Apartment")
        let stages = NSStackView(views: [gardenStageButton, apartmentStageButton])
        stages.spacing = 4
        menuStack.addArrangedSubview(stages)
        menuStack.addArrangedSubview(label("Lighting"))
        evenLightMenuButton.target = self
        evenLightMenuButton.action = #selector(evenLightPressed)
        evenLightMenuButton.setButtonType(.toggle)
        styleMenuButton(evenLightMenuButton, title: "Even Light: Off")
        menuStack.addArrangedSubview(evenLightMenuButton)
        liveClockButton.target = self
        liveClockButton.action = #selector(liveClockPressed)
        liveClockButton.setButtonType(.toggle)
        styleMenuButton(liveClockButton, title: "Live Clock: On")
        menuStack.addArrangedSubview(liveClockButton)
        timeSlider.target = self
        timeSlider.action = #selector(timeSliderChanged)
        timeSlider.isContinuous = true
        timeLabel.font = Self.sans(12, weight: .medium)
        timeLabel.textColor = Self.ink
        timeLabel.drawsBackground = false
        let timeRow = NSStackView(views: [label("Time of Day"), timeLabel])
        timeRow.spacing = 8
        menuStack.addArrangedSubview(timeRow)
        menuStack.addArrangedSubview(timeSlider)
        timeSlider.widthAnchor.constraint(equalToConstant: 240).isActive = true
        lightingButtons.removeAll()
        for mode in GardenLighting.Mode.allCases {
            let b = styledButton(mode.menuTitle, #selector(lightingPressed(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(mode.rawValue)
            lightingButtons.append(b)
            menuStack.addArrangedSubview(b)
        }
        menuStack.addArrangedSubview(label("Camera"))
        let presets = NSStackView()
        presets.spacing = 4
        cameraPresetButtons.removeAll()
        for preset in GardenCamera.Preset.allCases {
            let b = styledButton(preset.menuTitle(for: garden.character), #selector(cameraPresetPressed(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(preset.rawValue)
            cameraPresetButtons.append(b)
            presets.addArrangedSubview(b)
        }
        menuStack.addArrangedSubview(presets)
        let zoomRow = NSStackView(views: [
            styledButton("−", #selector(zoomOutPressed)),
            styledButton("+", #selector(zoomInPressed)),
            styledButton("Reset Camera", #selector(resetCameraPressed)),
        ])
        zoomRow.spacing = 4
        menuStack.addArrangedSubview(zoomRow)
        menuStack.addArrangedSubview(label("Garden Ambience"))
        menuStack.addArrangedSubview(ambienceRow("Gentle Rain", rainSlider, #selector(rainChanged)))
        menuStack.addArrangedSubview(ambienceRow("Soft Breeze", breezeSlider, #selector(breezeChanged)))
        menuStack.addArrangedSubview(ambienceRow("Birds / Crickets", wildlifeSlider, #selector(wildlifeChanged)))
        swayButton.target = self
        swayButton.action = #selector(swayPressed)
        swayButton.setButtonType(.toggle)
        styleMenuButton(swayButton, title: "Sway to Music: On")
        menuStack.addArrangedSubview(swayButton)
        catButton.target = self
        catButton.action = #selector(catPressed)
        catButton.setButtonType(.toggle)
        styleMenuButton(catButton, title: "Garden Cat: On")
        menuStack.addArrangedSubview(catButton)
        dressLabel.font = Self.serif(13, weight: .semibold)
        dressLabel.textColor = Self.ink
        dressLabel.drawsBackground = false
        menuStack.addArrangedSubview(dressLabel)
        dressStack.spacing = 4
        dressStack.orientation = .vertical
        dressStack.alignment = .leading
        dressButtons.removeAll()
        for preset in GardenWardrobe.Preset.allCases {
            let b = styledButton(preset.menuTitle, #selector(dressPressed(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(preset.rawValue)
            dressButtons.append(b)
            dressStack.addArrangedSubview(b)
        }
        menuStack.addArrangedSubview(dressStack)
        menuStack.addArrangedSubview(label("Emotes"))
        let emotes = NSStackView()
        emotes.spacing = 4
        for (title, id) in [("Laugh", "laugh"), ("Shrug", "shrug"), ("Sad", "sad"), ("Bow", "bow")] {
            let b = styledButton(title, #selector(emotePressed(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(id)
            emotes.addArrangedSubview(b)
        }
        menuStack.addArrangedSubview(emotes)
        menuStack.addArrangedSubview(label("Idle Actions"))
        let idleActions = NSStackView()
        idleActions.orientation = .vertical
        idleActions.alignment = .leading
        idleActions.spacing = 4
        var idleRow = NSStackView()
        idleRow.spacing = 4
        for (index, action) in GardenEmotes.spriteIdleActions.enumerated() {
            if index > 0 && index % 3 == 0 {
                idleActions.addArrangedSubview(idleRow)
                idleRow = NSStackView()
                idleRow.spacing = 4
            }
            let b = styledButton(action.title, #selector(emotePressed(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(action.id)
            idleRow.addArrangedSubview(b)
        }
        idleActions.addArrangedSubview(idleRow)
        menuStack.addArrangedSubview(idleActions)
        menuStack.addArrangedSubview(button("Set Up Model…", #selector(modelPressed)))
        menuStack.addArrangedSubview(button("Settings…", #selector(settingsPressed)))
        refreshEvenLightButtons()
        refreshCompanionButtons()
    }

    private func buildNowPlayingBar() {
        nowPlayingBar.wantsLayer = true
        nowPlayingBar.layer?.cornerRadius = 14
        nowPlayingBar.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0.97, blue: 0.98, alpha: 0.88).cgColor
        nowPlayingBar.layer?.borderWidth = 1
        nowPlayingBar.layer?.borderColor = NSColor(srgbRed: 0.85, green: 0.54, blue: 0.60, alpha: 1).cgColor
        nowPlayingBar.translatesAutoresizingMaskIntoConstraints = false
        configureSymbolButton(nowPlayingPrev, symbol: "backward.fill", action: #selector(previousPressed))
        configureSymbolButton(nowPlayingPlay, symbol: "play.fill", action: #selector(playPausePressed))
        configureSymbolButton(nowPlayingNext, symbol: "forward.fill", action: #selector(skipPressed))
        nowPlayingMarquee.translatesAutoresizingMaskIntoConstraints = false
        nowPlayingMarquee.setTitle("Nothing playing")
        let stack = NSStackView(views: [nowPlayingMarquee, nowPlayingPrev, nowPlayingPlay, nowPlayingNext])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        nowPlayingBar.addSubview(stack)
        gardenHost.addSubview(nowPlayingBar)
        NSLayoutConstraint.activate([
            nowPlayingBar.leadingAnchor.constraint(equalTo: gardenHost.leadingAnchor, constant: 10),
            nowPlayingBar.topAnchor.constraint(equalTo: gardenHost.topAnchor, constant: 10),
            nowPlayingBar.widthAnchor.constraint(equalToConstant: 280),
            nowPlayingBar.heightAnchor.constraint(equalToConstant: 36),
            stack.leadingAnchor.constraint(equalTo: nowPlayingBar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: nowPlayingBar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: nowPlayingBar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: nowPlayingBar.bottomAnchor),
            nowPlayingMarquee.widthAnchor.constraint(equalToConstant: 168),
            nowPlayingMarquee.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    private func configureSymbolButton(_ button: NSButton, symbol: String, action: Selector) {
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)
        button.contentTintColor = Self.ink
        button.target = self
        button.action = action
        button.setButtonType(.momentaryPushIn)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    private func buildCameraOverlay() {
        cameraOverlay.orientation = .horizontal
        cameraOverlay.spacing = 6
        cameraOverlay.translatesAutoresizingMaskIntoConstraints = false
        for (title, sel) in [("−", #selector(zoomOutPressed)),
                             ("+", #selector(zoomInPressed)),
                             ("Reset", #selector(resetCameraPressed))] as [(String, Selector)] {
            cameraOverlay.addArrangedSubview(styledButton(title, sel))
        }
        gardenHost.addSubview(cameraOverlay)
        NSLayoutConstraint.activate([
            cameraOverlay.leadingAnchor.constraint(equalTo: gardenHost.leadingAnchor, constant: 10),
            cameraOverlay.bottomAnchor.constraint(equalTo: gardenHost.bottomAnchor, constant: -10),
        ])
    }

    private func ambienceRow(_ title: String, _ slider: NSSlider, _ sel: Selector) -> NSView {
        slider.target = self
        slider.action = sel
        slider.isContinuous = true
        slider.widthAnchor.constraint(equalToConstant: 180).isActive = true
        let row = NSStackView(views: [label(title), slider])
        row.spacing = 8
        return row
    }

    private func styleMenuPanel() {
        menuPanel.wantsLayer = true
        menuPanel.appearance = NSAppearance(named: .aqua)
        menuPanel.layer?.backgroundColor = Self.beige.cgColor
        menuPanel.layer?.cornerRadius = 8
        menuPanel.layer?.borderWidth = 1
        menuPanel.layer?.borderColor = Self.warmBorder.cgColor
        menuPanel.isHidden = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let document = GardenFlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        menuStack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(menuStack)
        scroll.documentView = document
        menuScroll = scroll
        menuPanel.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: menuPanel.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: menuPanel.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: menuPanel.topAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: menuPanel.bottomAnchor, constant: -8),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            menuStack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            menuStack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            menuStack.topAnchor.constraint(equalTo: document.topAnchor),
            menuStack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            menuPanel.heightAnchor.constraint(lessThanOrEqualToConstant: 280),
            menuPanel.heightAnchor.constraint(greaterThanOrEqualToConstant: 180),
        ])
    }

    private func scrollMenuToTop() {
        guard let scroll = menuScroll else { return }
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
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
        if button !== evenLightBarButton, button !== evenLightMenuButton,
           button !== liveClockButton, button !== swayButton, button !== catButton {
            button.setButtonType(.momentaryPushIn)
            if !active { button.state = .off }
        }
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
        nowPlayingMarquee.setTitle(playing.active ? playing.title : "Nothing playing")
        let symbol = (host?.veraCityMusicPlaying() ?? false) ? "pause.fill" : "play.fill"
        nowPlayingPlay.image = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)
        host?.veraCityRefreshSpeechHealth()
        refreshCompanionButtons()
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
        if menuOpen {
            scrollMenuToTop()
            DispatchQueue.main.async { [weak self] in self?.scrollMenuToTop() }
        }
    }

    @objc private func evenLightPressed() {
        setEvenLight(!garden.lighting.evenLight)
        host?.veraCitySetEvenLight(garden.lighting.evenLight)
    }

    @objc private func sendPressed() {
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input.stringValue = ""
        garden.endTypingAttention()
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
    @objc private func playPausePressed() { host?.veraCityNowPlayingPlayPause() }
    @objc private func previousPressed() { host?.veraCityNowPlayingPrevious() }
    @objc private func stopPressed() { host?.veraCityNowPlayingStop() }
    @objc private func skipPressed() { host?.veraCityNowPlayingSkip() }
    @objc private func liveClockPressed() {
        garden.lighting.setLiveClock(!garden.lighting.timeOfDay.liveClock)
        refreshCompanionButtons()
    }
    @objc private func timeSliderChanged() {
        garden.lighting.scrubHour(timeSlider.doubleValue)
        refreshCompanionButtons()
    }
    @objc private func cameraPresetPressed(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let preset = GardenCamera.Preset(rawValue: raw) else { return }
        garden.applyCameraPreset(preset)
        refreshCompanionButtons()
    }
    @objc private func zoomInPressed() { garden.zoomIn() }
    @objc private func zoomOutPressed() { garden.zoomOut() }
    @objc private func resetCameraPressed() {
        garden.resetCamera()
        refreshCompanionButtons()
    }
    @objc private func rainChanged() { garden.setAmbienceRain(rainSlider.doubleValue / 100) }
    @objc private func breezeChanged() { garden.setAmbienceBreeze(breezeSlider.doubleValue / 100) }
    @objc private func wildlifeChanged() { garden.setAmbienceWildlife(wildlifeSlider.doubleValue / 100) }
    @objc private func swayPressed() {
        garden.setSwayEnabled(!garden.swayEnabled)
        refreshCompanionButtons()
    }
    @objc private func catPressed() {
        garden.setCatVisible(!garden.catVisible)
        refreshCompanionButtons()
    }
    @objc private func veraCharacterPressed() {
        garden.setCharacter(.vera)
        host?.veraCitySelectPersona(garden.character.rawValue)
        refreshCompanionButtons()
    }
    @objc private func miaCharacterPressed() {
        garden.setCharacter(.mia)
        host?.veraCitySelectPersona(garden.character.rawValue)
        refreshCompanionButtons()
    }
    @objc private func gardenStagePressed() {
        garden.setStage(.teaGarden)
        refreshCompanionButtons()
    }
    @objc private func apartmentStagePressed() {
        garden.setStage(.synthwaveApartment)
        refreshCompanionButtons()
    }
    @objc private func dressPressed(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        garden.setDress(GardenWardrobe.preset(raw: raw))
        refreshCompanionButtons()
    }
    @objc private func stationsPressed() { host?.veraCityOpenStations() }
    @objc private func schedulePressed() { host?.veraCityOpenSchedule() }
    @objc private func memoryPressed() { host?.veraCityOpenMemory() }
    @objc private func settingsPressed() { host?.veraCityOpenSettings() }
    @objc private func modelPressed() { host?.veraCityOpenModelSetup() }

    @objc private func backendPressed(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue { host?.veraCitySetBackend(id) }
        refreshCompanionButtons()
    }

    @objc private func emotePressed(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue {
            playEmote(id)
        }
        refreshCompanionButtons()
    }

    @objc private func lightingPressed(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
              let mode = GardenLighting.Mode(rawValue: raw) else { return }
        setLighting(mode)
        host?.veraCitySetLighting(mode)
        refreshCompanionButtons()
    }

    private func handleGardenClick(_ point: NSPoint) {
        let hits = gardenView.hitEntities(at: point)
        switch garden.handleSceneClick(hit: hits) {
        case .cat:
            garden.petCat()
        case .vera:
            presentVeraMenu(at: point)
        case .none:
            break
        }
    }

    private func presentVeraMenu(at point: NSPoint) {
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .aqua)
        for item in GardenClickMenu.items(lock: garden.lock, character: garden.character) {
            menu.addItem(clickMenuItem(item))
        }
        menu.popUp(positioning: nil, at: point, in: gardenView)
    }

    private func clickMenuItem(_ model: GardenClickMenu.Item) -> NSMenuItem {
        let item = NSMenuItem(title: model.title, action: nil, keyEquivalent: "")
        item.state = model.checked ? .on : .off
        item.isEnabled = model.enabled
        if !model.children.isEmpty {
            let submenu = NSMenu()
            submenu.appearance = NSAppearance(named: .aqua)
            for child in model.children { submenu.addItem(clickMenuItem(child)) }
            item.submenu = submenu
            return item
        }
        if let action = model.action {
            item.target = self
            item.action = #selector(veraMenuPressed(_:))
            item.representedObject = GardenClickActionBox(action)
        }
        return item
    }

    @objc private func veraMenuPressed(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? GardenClickActionBox else { return }
        garden.applyLockAction(box.action)
    }

    private func refreshCompanionButtons() {
        let live = garden.lighting.timeOfDay.liveClock
        liveClockButton.state = live ? .on : .off
        styleControl(liveClockButton, title: live ? "Live Clock: On" : "Live Clock: Off", active: live)
        liveClockButton.target = self
        liveClockButton.action = #selector(liveClockPressed)
        timeLabel.stringValue = garden.lighting.timeLabel
        if live {
            timeSlider.doubleValue = garden.lighting.resolvedHour
        } else {
            timeSlider.doubleValue = garden.lighting.timeOfDay.sliderHour
        }
        rainSlider.doubleValue = garden.ambience.rain * 100
        breezeSlider.doubleValue = garden.ambience.breeze * 100
        wildlifeSlider.doubleValue = garden.ambience.wildlife * 100
        styleControl(swayButton, title: garden.swayEnabled ? "Sway to Music: On" : "Sway to Music: Off",
                     active: garden.swayEnabled)
        swayButton.target = self
        swayButton.action = #selector(swayPressed)
        styleControl(catButton, title: garden.catVisible ? "Garden Cat: On" : "Garden Cat: Off",
                     active: garden.catVisible)
        catButton.target = self
        catButton.action = #selector(catPressed)
        let veraOn = garden.character == .vera
        styleControl(veraCharacterButton, title: "Vera", active: veraOn)
        styleControl(miaCharacterButton, title: "Mia", active: !veraOn)
        veraCharacterButton.target = self
        veraCharacterButton.action = #selector(veraCharacterPressed)
        miaCharacterButton.target = self
        miaCharacterButton.action = #selector(miaCharacterPressed)
        let gardenOn = garden.stage == .teaGarden
        styleControl(gardenStageButton, title: "Tea Garden", active: gardenOn)
        styleControl(apartmentStageButton, title: "Synthwave Apartment", active: !gardenOn)
        gardenStageButton.target = self
        gardenStageButton.action = #selector(gardenStagePressed)
        apartmentStageButton.target = self
        apartmentStageButton.action = #selector(apartmentStagePressed)
        let dressOn = garden.character.dressPickerEnabled
        dressLabel.isHidden = !dressOn
        dressStack.isHidden = !dressOn
        for button in cameraPresetButtons {
            let active = button.identifier?.rawValue == garden.cameraPose.preset.rawValue
            if let preset = GardenCamera.Preset(rawValue: button.identifier?.rawValue ?? "") {
                styleControl(button, title: preset.menuTitle(for: garden.character), active: active)
            }
            button.target = self
            button.action = #selector(cameraPresetPressed(_:))
        }
        for button in dressButtons {
            let active = button.identifier?.rawValue == garden.dress.rawValue
            if let preset = GardenWardrobe.Preset(rawValue: button.identifier?.rawValue ?? "") {
                styleControl(button, title: preset.menuTitle, active: active)
            }
            button.target = self
            button.action = #selector(dressPressed(_:))
        }
        for button in lightingButtons {
            let active = button.identifier?.rawValue == garden.lighting.mode.rawValue
            if let mode = GardenLighting.Mode(rawValue: button.identifier?.rawValue ?? "") {
                styleControl(button, title: mode.menuTitle, active: active)
            }
            button.target = self
            button.action = #selector(lightingPressed(_:))
        }
        let backend = host?.veraCityBackendTitle() ?? Backend.saved
        for button in backendButtons {
            let active = button.identifier?.rawValue == backend
            styleControl(button, title: button.title, active: active)
            button.target = self
            button.action = #selector(backendPressed(_:))
        }
        applyChrome()
    }

    private func applyChrome() {
        let theme = GardenTheme.tokens(for: garden.stage)
        Self.currentTheme = theme
        window?.title = GardenPrompts.windowTitle(garden.character)
        titleLabel.stringValue = GardenPrompts.windowTitle(garden.character)
        titleLabel.textColor = ns(theme.text)
        titleLabel.font = themeFont(22, weight: .semibold, header: true)
        paneView?.layer?.backgroundColor = ns(theme.background).cgColor
        menuPanel.layer?.backgroundColor = ns(theme.card).cgColor
        menuPanel.layer?.borderColor = ns(theme.border).cgColor
        nowPlayingBar.layer?.backgroundColor = ns(theme.card).withAlphaComponent(0.9).cgColor
        nowPlayingBar.layer?.borderColor = ns(theme.accentAlt).cgColor
        nowPlayingMarquee.textColor = ns(theme.text)
        nowPlayingPrev.contentTintColor = ns(theme.accentAlt)
        nowPlayingPlay.contentTintColor = ns(theme.accent)
        nowPlayingNext.contentTintColor = ns(theme.accentAlt)
        titleLabel.textColor = ns(theme.accentAlt)
        focusLabel.textColor = ns(theme.text)
        toastLabel.textColor = ns(theme.text)
        transcript.textColor = ns(theme.text)
        transcript.backgroundColor = ns(theme.card)
        transcript.font = themeFont(13, weight: .regular)
        input.textColor = ns(theme.text)
        input.backgroundColor = ns(theme.card)
        input.font = themeFont(13, weight: .regular)
        input.placeholderAttributedString = NSAttributedString(
            string: GardenPrompts.inputPlaceholder(garden.character),
            attributes: [
                .foregroundColor: ns(theme.mutedText),
                .font: themeFont(13, weight: .regular),
            ])
        voiceStatus.textColor = ns(theme.text)
        timeLabel.textColor = ns(theme.text)
        restyleTree(menuStack)
        restyleTree(paneView)
    }

    private func restyleTree(_ view: NSView?) {
        guard let view else { return }
        if let button = view as? NSButton {
            let active = (button as? VeraCityControlButton)?.activeFill ?? false
            styleControl(button, title: button.title, active: active)
        } else if let field = view as? NSTextField, field !== input {
            field.textColor = ns(Self.currentTheme.text)
            if field.font?.pointSize ?? 0 >= 13 {
                field.font = themeFont(field.font?.pointSize ?? 13, weight: .semibold, header: true)
            }
        }
        if let stack = view as? NSStackView {
            stack.arrangedSubviews.forEach(restyleTree)
        } else {
            view.subviews.forEach(restyleTree)
        }
    }

    private func themeFont(_ size: CGFloat, weight: NSFont.Weight, header: Bool = false) -> NSFont {
        switch Self.currentTheme.fontKind {
        case .rounded:
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            if let rounded = base.fontDescriptor.withDesign(.rounded) {
                return NSFont(descriptor: rounded, size: size) ?? base
            }
            return base
        case .tech:
            if header {
                return NSFont(name: "Futura-Bold", size: size)
                    ?? NSFont(name: "DIN Alternate", size: size)
                    ?? NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
            }
            return NSFont.monospacedSystemFont(ofSize: size, weight: weight == .regular ? .regular : .medium)
        }
    }

    private func ns(_ rgb: GardenTheme.RGB) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb.r), green: CGFloat(rgb.g), blue: CGFloat(rgb.b), alpha: 1)
    }

    @objc private func promptPressed() {
        presentPromptSheet()
    }

    private func presentPromptSheet() {
        let alert = NSAlert()
        alert.messageText = "Character Prompt"
        alert.informativeText = "Saved separately for Vera and Mia, and sent with the next chat."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 86, width: 280, height: 26), pullsDown: false)
        picker.addItems(withTitles: ["Vera", "Mia"])
        picker.selectItem(withTitle: garden.character.menuTitle)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 280, height: 80))
        let text = NSTextView(frame: scroll.bounds)
        text.isRichText = false
        text.font = themeFont(12, weight: .regular)
        let selected = picker.titleOfSelectedItem == "Mia" ? GardenRoster.Character.mia : .vera
        text.string = GardenPrompts.load(selected)
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 118))
        box.addSubview(picker)
        box.addSubview(scroll)
        picker.target = self
        alert.accessoryView = box
        picker.action = #selector(promptCharacterChanged(_:))
        promptEditor = text
        promptPicker = picker
        if alert.runModal() == .alertFirstButtonReturn {
            let character = picker.titleOfSelectedItem == "Mia" ? GardenRoster.Character.mia : .vera
            GardenPrompts.save(text.string, for: character)
            if character == garden.character {
                host?.veraCityApplyGardenPrompt(GardenPrompts.load(character))
            }
        }
        promptEditor = nil
        promptPicker = nil
    }

    private var promptEditor: NSTextView?
    private var promptPicker: NSPopUpButton?

    @objc private func promptCharacterChanged(_ sender: NSPopUpButton) {
        let character = sender.titleOfSelectedItem == "Mia" ? GardenRoster.Character.mia : .vera
        promptEditor?.string = GardenPrompts.load(character)
    }

    private func showToast(_ text: String) {
        toastLabel.stringValue = text
        toastLabel.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            self?.toastLabel.isHidden = true
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(insertNewline(_:)) {
            sendPressed()
            return true
        }
        return false
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === input else { return }
        garden.noteTyping()
    }

    // MARK: - Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hideGarden()
        return false
    }

    func windowDidMiniaturize(_ notification: Notification) {
        gardenView.isHidden = true
        onHidden?()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        gardenView.isHidden = false
        onShown?()
    }
}

/// Boxes a voice action for NSMenuItem.representedObject.
private final class VeraCityVoiceActionBox: NSObject {
    let action: VeraCityVoiceAction
    init(_ action: VeraCityVoiceAction) { self.action = action }
}

private final class GardenClickActionBox: NSObject {
    let action: GardenClickMenu.Action
    init(_ action: GardenClickMenu.Action) { self.action = action }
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

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if !activeFill {
            state = .off
        }
        refreshChrome()
    }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += 18
        size.height = max(size.height, 26)
        return size
    }

    func refreshChrome() {
        let theme = VeraCityWindowController.currentTheme
        let fill: NSColor
        if activeFill {
            fill = NSColor(srgbRed: CGFloat(theme.buttonActive.r), green: CGFloat(theme.buttonActive.g),
                           blue: CGFloat(theme.buttonActive.b), alpha: 1)
        } else if hovering || isHighlighted {
            fill = NSColor(srgbRed: CGFloat(theme.accentAlt.r), green: CGFloat(theme.accentAlt.g),
                           blue: CGFloat(theme.accentAlt.b), alpha: 0.28)
        } else {
            fill = NSColor(srgbRed: CGFloat(theme.buttonFill.r), green: CGFloat(theme.buttonFill.g),
                           blue: CGFloat(theme.buttonFill.b), alpha: 1)
        }
        layer?.backgroundColor = fill.cgColor
        let radius = theme.usesPillButtons ? max(bounds.height / 2, 14) : CGFloat(theme.cornerRadius)
        layer?.cornerRadius = radius
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(srgbRed: CGFloat(theme.border.r), green: CGFloat(theme.border.g),
                                     blue: CGFloat(theme.border.b), alpha: 1).cgColor
        let ink = NSColor(srgbRed: CGFloat(theme.text.r), green: CGFloat(theme.text.g),
                          blue: CGFloat(theme.text.b), alpha: 1)
        contentTintColor = ink
        let font: NSFont
        switch theme.fontKind {
        case .rounded:
            let base = NSFont.systemFont(ofSize: 12, weight: .medium)
            font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 12) } ?? base
        case .tech:
            font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        }
        attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: ink,
            .font: font,
        ])
    }
}

/// Document view whose origin is the top-left, so the hamburger drawer can
/// open at y = 0 without clipping the first item.
private final class GardenFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Compact horizontally scrolling track title for the upper-left Now Playing bar.
private final class GardenMarqueeLabel: NSView {
    var textColor: NSColor = .labelColor {
        didSet { label.textColor = textColor }
    }

    private let label = NSTextField(labelWithString: "")
    private var offset: CGFloat = 0
    private var timer: Timer?
    private var title = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        label.drawsBackground = false
        label.isBezeled = false
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setTitle(_ text: String) {
        guard text != title else { return }
        title = text
        label.stringValue = text
        label.sizeToFit()
        offset = 0
        needsLayout = true
        restart()
    }

    override func layout() {
        super.layout()
        label.frame.origin = NSPoint(x: -offset, y: max(0, (bounds.height - label.frame.height) / 2))
    }

    private func restart() {
        timer?.invalidate()
        timer = nil
        guard label.frame.width > bounds.width + 4 else {
            offset = 0
            needsLayout = true
            return
        }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let overflow = label.frame.width - bounds.width
        guard overflow > 4 else { return }
        offset += 0.6
        if offset > overflow + 24 { offset = -18 }
        needsLayout = true
    }
}
