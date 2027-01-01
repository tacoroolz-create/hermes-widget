import AppKit
import RealityKit
import SwiftUI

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

    // In-window Voice & Tech controls (eliminates menu-bar dependency)
    func veraCityTechSnapshot() -> VeraCityTechSnapshot
    func veraCitySelectDirectProvider(_ kindID: String)
    func veraCitySaveDirectConfig(model: String, baseURL: String)
    func veraCitySpotifyLogin()
    func veraCitySpotifyDisconnect()
    func veraCitySetSpotifyOutput(_ output: SpotifyController.Output)
    func veraCitySaveConnection(kind: String, value: String)
    func veraCityOpenEndpoints()
    func veraCityOpenCharacterSettings()
    func veraCityOpenReadingList()
    func veraCityAddReadingFile()
    func veraCityOpenGeneration()
    func veraCitySetWorkingFolder()
    func veraCityToggleSprite()
    func veraCityReloadChat()
    func veraCityOpenInBrowser()
    func veraCityRestartApp()
    func veraCityCheckForUpdates()
    func veraCityOpenHelp()
}

/// Split window: RealityKit garden on the left, chat-first themed SwiftUI sidebar on the right.
final class VeraCityWindowController: NSWindowController, NSWindowDelegate {
    weak var host: VeraCityHost?
    let garden = GardenSceneController()
    private let gardenView = GardenSceneView()
    private let gardenHost = NSView()
    private let split = NSSplitView()
    private let uiState = VeraCityUIState()
    private var sidebarHostView: NSHostingView<VeraCitySidebarView>?
    private var expandPillHostView: NSHostingView<VeraCityExpandPillView>?
    private var viewportOverlayHostView: NSHostingView<VeraCityViewportOverlayView>?

    private var savedSidebarWidth: CGFloat = 380
    private var statusTimer: Timer?
    private var keyMonitor: Any?
    private var promptEditor: NSTextView?
    private var promptPicker: NSPopUpButton?

    var onHidden: (() -> Void)?
    var onShown: (() -> Void)?

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1220, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = GardenPrompts.windowTitle(GardenRoster.restore().character)
        window.minSize = NSSize(width: 820, height: 540)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("VeraCityWindow")
        super.init(window: window)
        window.delegate = self

        syncSceneToState()
        window.contentView = build()
        applyWindowAppearance()
        installKeyMonitor()
        startStatusTimer()

        garden.onSnapshot = { _ in }
        garden.onToast = { [weak self] text in self?.showToast(text) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        statusTimer?.invalidate()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    var isShown: Bool { window?.isVisible == true && window?.isMiniaturized == false }

    func showGarden() {
        gardenView.isHidden = false
        garden.setAmbienceRain(garden.ambience.rain)
        host?.veraCitySelectPersona(garden.character.rawValue)
        syncSceneToState()
        applyWindowAppearance()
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
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if case .user = uiState.messages.last?.role, uiState.messages.last?.text == trimmed {
            return
        }
        uiState.messages.append(VeraChatMessage(role: .user, text: trimmed))
    }

    func appendVera(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let sender = GardenPrompts.senderLabel(garden.character)
        uiState.messages.append(VeraChatMessage(role: .assistant(sender), text: trimmed))
    }

    func appendSystem(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        uiState.messages.append(VeraChatMessage(role: .system, text: trimmed))
    }

    func insert(_ text: String) {
        uiState.inputText = uiState.inputText.isEmpty ? text : uiState.inputText + " " + text
        if uiState.sidebarCollapsed {
            setSidebarCollapsed(false)
        }
        garden.noteTyping()
    }

    func setLighting(_ mode: GardenLighting.Mode) {
        garden.lighting.setMode(mode)
        uiState.lightingMode = mode
    }

    func setEvenLight(_ on: Bool) {
        garden.lighting.setEvenLight(on)
        uiState.evenLight = on
    }

    func playEmote(_ name: String) {
        garden.playEmote(name, manual: true)
    }

    func playExpression(_ expression: String) {
        garden.playExpression(expression)
    }

    func toggleSidebar() {
        setSidebarCollapsed(!uiState.sidebarCollapsed)
    }

    func setSidebarCollapsed(_ collapsed: Bool) {
        guard let sidebar = sidebarHostView else { return }
        if collapsed == uiState.sidebarCollapsed && sidebar.isHidden == collapsed { return }

        if collapsed {
            let currentWidth = sidebar.frame.width
            if currentWidth >= 300 {
                savedSidebarWidth = currentWidth
            }
        }

        uiState.sidebarCollapsed = collapsed
        expandPillHostView?.isHidden = !collapsed

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.allowsImplicitAnimation = true
            sidebar.isHidden = collapsed
            if !collapsed, let totalWidth = window?.contentView?.bounds.width {
                let targetWidth = min(max(savedSidebarWidth, 340), max(340, totalWidth * 0.45))
                split.setPosition(totalWidth - targetWidth, ofDividerAt: 0)
            }
            split.adjustSubviews()
        }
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
        NSLayoutConstraint.activate([
            gardenView.leadingAnchor.constraint(equalTo: gardenHost.leadingAnchor),
            gardenView.trailingAnchor.constraint(equalTo: gardenHost.trailingAnchor),
            gardenView.topAnchor.constraint(equalTo: gardenHost.topAnchor),
            gardenView.bottomAnchor.constraint(equalTo: gardenHost.bottomAnchor),
        ])

        // Floating Expand Sidebar button (top-right of 3D viewport when sidebar is collapsed)
        let expandPill = NSHostingView(rootView: VeraCityExpandPillView(state: uiState) { [weak self] in
            self?.setSidebarCollapsed(false)
        })
        expandPill.translatesAutoresizingMaskIntoConstraints = false
        expandPill.isHidden = true
        gardenHost.addSubview(expandPill)
        NSLayoutConstraint.activate([
            expandPill.topAnchor.constraint(equalTo: gardenHost.topAnchor, constant: 12),
            expandPill.trailingAnchor.constraint(equalTo: gardenHost.trailingAnchor, constant: -12),
        ])
        expandPillHostView = expandPill

        // Subtle themed bottom-left camera zoom + Now Playing bar on the 3D viewport
        let viewportOverlay = NSHostingView(rootView: VeraCityViewportOverlayView(
            state: uiState,
            onZoomOut: { [weak self] in self?.garden.zoomOut() },
            onZoomIn: { [weak self] in self?.garden.zoomIn() },
            onResetCamera: { [weak self] in self?.garden.resetCamera() },
            onPrev: { [weak self] in self?.host?.veraCityNowPlayingPrevious() },
            onPlayPause: { [weak self] in self?.host?.veraCityNowPlayingPlayPause() },
            onNext: { [weak self] in self?.host?.veraCityNowPlayingSkip() }
        ))
        viewportOverlay.translatesAutoresizingMaskIntoConstraints = false
        gardenHost.addSubview(viewportOverlay)
        NSLayoutConstraint.activate([
            viewportOverlay.leadingAnchor.constraint(equalTo: gardenHost.leadingAnchor, constant: 12),
            viewportOverlay.bottomAnchor.constraint(equalTo: gardenHost.bottomAnchor, constant: -12),
            viewportOverlay.trailingAnchor.constraint(lessThanOrEqualTo: gardenHost.trailingAnchor, constant: -12),
        ])
        viewportOverlayHostView = viewportOverlay

        // SwiftUI Right Sidebar
        let sidebarView = VeraCitySidebarView(state: uiState, actions: makeActions())
        let hosting = NSHostingView(rootView: sidebarView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.widthAnchor.constraint(greaterThanOrEqualToConstant: 330).isActive = true
        sidebarHostView = hosting

        split.addArrangedSubview(gardenHost)
        split.addArrangedSubview(hosting)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 1)

        DispatchQueue.main.async { [weak self] in
            guard let self, let width = self.window?.contentView?.bounds.width else { return }
            let sidebarWidth = min(max(380, width * 0.32), 440)
            self.savedSidebarWidth = sidebarWidth
            self.split.setPosition(width - sidebarWidth, ofDividerAt: 0)
        }

        return split
    }

    private func makeActions() -> VeraCityUIActions {
        VeraCityUIActions(
            toggleSidebar: { [weak self] in self?.toggleSidebar() },
            submitText: { [weak self] text in
                guard let self else { return }
                self.garden.endTypingAttention()
                self.appendUser(text)
                self.host?.veraCitySubmit(text)
            },
            noteTyping: { [weak self] in self?.garden.noteTyping() },
            toggleMic: { [weak self] in
                guard let self else { return }
                if self.uiState.listeningMode == "ptt" {
                    if self.uiState.voiceSnapshot.conversationOpen {
                        self.host?.veraCityVoiceAction(.endConversation)
                    } else {
                        self.host?.veraCityVoiceAction(.listenNow)
                    }
                } else {
                    self.host?.veraCityMic()
                }
                self.refreshStatus()
            },
            chip: { [weak self] name in self?.host?.veraCityChip(name) },

            // Stage
            selectCharacter: { [weak self] slot in
                guard let self else { return }
                guard let rosterChar = slot.rosterCharacter, slot.available else {
                    self.showToast("\(slot.name)'s 3D model is coming soon — preview their \(slot.defaultTheme.displayName) theme below!")
                    return
                }
                self.garden.setCharacter(rosterChar)
                self.host?.veraCitySelectPersona(rosterChar.rawValue)
                self.uiState.character = rosterChar
                self.uiState.outfit = self.garden.outfit
                self.window?.title = GardenPrompts.windowTitle(rosterChar)
                self.applyWindowAppearance()
                self.refreshStatus()
            },
            selectStage: { [weak self] stageOption in
                guard let self else { return }
                self.garden.setStage(stageOption)
                self.uiState.stage = stageOption
                self.refreshStatus()
            },
            selectDress: { [weak self] preset in
                guard let self else { return }
                self.garden.setDress(preset)
                self.uiState.dress = preset
            },
            selectOutfit: { [weak self] outfit in
                guard let self else { return }
                self.garden.setOutfit(outfit)
                self.uiState.outfit = self.garden.outfit
            },
            selectThemeMode: { [weak self] mode in
                guard let self else { return }
                self.uiState.themeMode = mode
                mode.persist()
                self.applyWindowAppearance()
            },
            selectShadingMode: { [weak self] mode in
                guard let self else { return }
                self.garden.setShadingMode(mode)
                self.uiState.shadingMode = mode
            },
            setEvenLight: { [weak self] on in
                guard let self else { return }
                self.garden.lighting.setEvenLight(on)
                self.host?.veraCitySetEvenLight(on)
                self.uiState.evenLight = on
            },
            setLiveClock: { [weak self] on in
                guard let self else { return }
                self.garden.lighting.setLiveClock(on)
                self.uiState.liveClock = on
            },
            setTimeHour: { [weak self] hour in
                guard let self else { return }
                self.garden.lighting.scrubHour(hour)
                self.uiState.timeHour = hour
                self.uiState.liveClock = false
            },
            setLightingMode: { [weak self] mode in
                guard let self else { return }
                self.garden.lighting.setMode(mode)
                self.host?.veraCitySetLighting(mode)
                self.uiState.lightingMode = mode
            },
            setCameraPreset: { [weak self] preset in self?.garden.applyCameraPreset(preset) },
            zoomIn: { [weak self] in self?.garden.zoomIn() },
            zoomOut: { [weak self] in self?.garden.zoomOut() },
            resetCamera: { [weak self] in self?.garden.resetCamera() },
            setRain: { [weak self] pct in
                self?.uiState.rain = pct
                self?.garden.setAmbienceRain(pct / 100.0)
            },
            setBreeze: { [weak self] pct in
                self?.uiState.breeze = pct
                self?.garden.setAmbienceBreeze(pct / 100.0)
            },
            setWildlife: { [weak self] pct in
                self?.uiState.wildlife = pct
                self?.garden.setAmbienceWildlife(pct / 100.0)
            },
            setSway: { [weak self] on in
                self?.uiState.swayEnabled = on
                self?.garden.setSwayEnabled(on)
            },
            setCat: { [weak self] on in
                self?.uiState.catVisible = on
                self?.garden.setCatVisible(on)
            },
            playEmote: { [weak self] id in
                self?.host?.veraCityPlayEmote(id)
                self?.garden.playEmote(id, manual: true)
            },
            openPromptSheet: { [weak self] in self?.presentPromptSheet() },

            // Now playing
            prevTrack: { [weak self] in self?.host?.veraCityNowPlayingPrevious() },
            playPauseTrack: { [weak self] in self?.host?.veraCityNowPlayingPlayPause() },
            nextTrack: { [weak self] in self?.host?.veraCityNowPlayingSkip() },
            stopTrack: { [weak self] in self?.host?.veraCityNowPlayingStop() },
            setMusicSource: { [weak self] src in
                self?.uiState.musicSource = src
                self?.host?.veraCitySetMusicSource(src)
            },
            setVolume: { [weak self] vol in
                self?.uiState.volume = Double(vol)
                self?.host?.veraCitySetVolume(vol)
            },

            // Voice
            prepareVoiceMenu: { [weak self] in
                self?.host?.veraCityPrepareVoiceMenu()
                self?.refreshStatus()
            },
            selectTTSEngine: { [weak self] engine in
                guard let self else { return }
                self.uiState.ttsEngine = engine
                self.host?.veraCityPrepareVoiceMenu()
                let voices = self.uiState.voiceSnapshot.voices
                let match: VeraCityVoiceChoice?
                switch engine {
                case "kokoro":
                    match = voices.first { $0.id.hasPrefix(Voice.kokoroPrefix) }
                case "voicebox":
                    match = voices.first { $0.id.hasPrefix(Voice.voiceboxPrefix) }
                default:
                    match = voices.first { !$0.id.hasPrefix(Voice.kokoroPrefix) && !$0.id.hasPrefix(Voice.voiceboxPrefix) }
                }
                if let match {
                    self.host?.veraCityVoiceAction(.selectVoice(match.id))
                } else {
                    self.showToast("No \(engine.capitalized) voices loaded yet — check Tech → Connections")
                }
                self.refreshStatus()
            },
            selectListeningMode: { [weak self] mode in
                guard let self else { return }
                self.uiState.listeningMode = mode
                UserDefaults.standard.set(mode, forKey: "veraCity.voice.listeningMode")
                if mode == "always" && !self.uiState.voiceSnapshot.listenOn {
                    self.host?.veraCityVoiceAction(.toggleListen)
                }
                self.refreshStatus()
            },
            voiceAction: { [weak self] action in
                self?.host?.veraCityVoiceAction(action)
                self?.refreshStatus()
            },
            setFormantLipSync: { [weak self] on in
                self?.garden.formantLipSyncEnabled = on
                self?.uiState.formantLipSync = on
            },
            setTalkingGestures: { [weak self] on in
                self?.garden.talkingGesturesEnabled = on
                self?.uiState.talkingGestures = on
            },
            setLookUpOnTyping: { [weak self] on in
                self?.garden.lookUpOnTypingEnabled = on
                self?.uiState.lookUpOnTyping = on
            },

            // Tech & Connections
            selectBackend: { [weak self] id in
                self?.host?.veraCitySetBackend(id)
                self?.refreshStatus()
            },
            selectDirectProvider: { [weak self] kindID in
                self?.host?.veraCitySelectDirectProvider(kindID)
                self?.refreshStatus()
                self?.syncEditableDirectFields()
            },
            saveDirectConfig: { [weak self] model, baseURL in
                self?.host?.veraCitySaveDirectConfig(model: model, baseURL: baseURL)
                self?.showToast("Saved LLM model & endpoint")
                self?.refreshStatus()
            },
            spotifyLogin: { [weak self] in
                self?.host?.veraCitySpotifyLogin()
                self?.refreshStatus()
            },
            spotifyDisconnect: { [weak self] in
                self?.host?.veraCitySpotifyDisconnect()
                self?.showToast("Disconnected Spotify")
                self?.refreshStatus()
            },
            setSpotifyOutput: { [weak self] output in
                self?.host?.veraCitySetSpotifyOutput(output)
                self?.refreshStatus()
            },
            saveConnection: { [weak self] kind, value in
                self?.host?.veraCitySaveConnection(kind: kind, value: value)
                self?.showToast("Connection saved")
                self?.refreshStatus()
            },
            openEndpoints: { [weak self] in self?.host?.veraCityOpenEndpoints() },
            openModelSetup: { [weak self] in self?.host?.veraCityOpenModelSetup() },
            openMemory: { [weak self] in self?.host?.veraCityOpenMemory() },
            openSchedule: { [weak self] in self?.host?.veraCityOpenSchedule() },
            openStations: { [weak self] in self?.host?.veraCityOpenStations() },
            openReadingList: { [weak self] in self?.host?.veraCityOpenReadingList() },
            addReadingFile: { [weak self] in self?.host?.veraCityAddReadingFile() },
            openCharacterSettings: { [weak self] in self?.host?.veraCityOpenCharacterSettings() },
            openGeneration: { [weak self] in self?.host?.veraCityOpenGeneration() },
            setWorkingFolder: { [weak self] in self?.host?.veraCitySetWorkingFolder() },
            openFeatures: { [weak self] in self?.host?.veraCityOpenSettings() },
            toggleSprite: { [weak self] in self?.host?.veraCityToggleSprite() },
            reloadChat: { [weak self] in self?.host?.veraCityReloadChat() },
            openInBrowser: { [weak self] in self?.host?.veraCityOpenInBrowser() },
            restartApp: { [weak self] in self?.host?.veraCityRestartApp() },
            checkUpdates: { [weak self] in self?.host?.veraCityCheckForUpdates() },
            openHelp: { [weak self] in self?.host?.veraCityOpenHelp() }
        )
    }

    // MARK: - Keyboard Shortcut (⌘\)

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let win = self.window, win.isKeyWindow else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command && event.charactersIgnoringModifiers == "\\" {
                self.toggleSidebar()
                return nil
            }
            return event
        }
    }

    // MARK: - State Sync

    private func syncSceneToState() {
        uiState.character = garden.character
        uiState.outfit = garden.outfit
        uiState.stage = garden.stage
        uiState.shadingMode = garden.shadingMode
        uiState.dress = garden.dress
        uiState.evenLight = garden.lighting.evenLight
        uiState.liveClock = garden.lighting.timeOfDay.liveClock
        uiState.timeHour = garden.lighting.resolvedHour
        uiState.lightingMode = garden.lighting.mode
        uiState.rain = garden.ambience.rain * 100
        uiState.breeze = garden.ambience.breeze * 100
        uiState.wildlife = garden.ambience.wildlife * 100
        uiState.swayEnabled = garden.swayEnabled
        uiState.catVisible = garden.catVisible
        uiState.formantLipSync = garden.formantLipSyncEnabled
        uiState.talkingGestures = garden.talkingGesturesEnabled
        uiState.lookUpOnTyping = garden.lookUpOnTypingEnabled
        window?.title = GardenPrompts.windowTitle(garden.character)
    }

    private func syncEditableDirectFields() {
        uiState.editableModel = DirectProvider.savedModel
        uiState.editableEndpointURL = DirectProvider.savedBase
    }

    private func applyWindowAppearance() {
        window?.appearance = uiState.palette.nsAppearance
    }

    private func startStatusTimer() {
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshStatus()
        }
    }

    private func refreshStatus() {
        guard let host else { return }
        host.veraCityRefreshSpeechHealth()

        let snap = host.veraCityVoiceSnapshot()
        uiState.voiceSnapshot = snap
        if snap.voiceID.hasPrefix(Voice.kokoroPrefix) {
            uiState.ttsEngine = "kokoro"
        } else if snap.voiceID.hasPrefix(Voice.voiceboxPrefix) {
            uiState.ttsEngine = "voicebox"
        } else {
            uiState.ttsEngine = "apple"
        }

        let np = host.veraCityNowPlaying()
        uiState.nowPlayingTitle = np.title
        uiState.nowPlayingActive = np.active
        uiState.musicPlaying = host.veraCityMusicPlaying()
        uiState.musicSource = host.veraCityMusicSource()
        uiState.volume = Double(host.veraCityVolume())
        uiState.focusText = host.veraCityFocusText()

        let tech = host.veraCityTechSnapshot()
        let prevKind = uiState.tech.directKind
        uiState.tech = tech
        if prevKind != tech.directKind {
            syncEditableDirectFields()
        }

        if uiState.liveClock {
            uiState.timeHour = garden.lighting.resolvedHour
        }
    }

    // MARK: - 3D Scene Click Menu & Prompt Sheet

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
        menu.appearance = uiState.palette.nsAppearance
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
            submenu.appearance = uiState.palette.nsAppearance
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
        text.font = NSFont.systemFont(ofSize: 12)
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

    @objc private func promptCharacterChanged(_ sender: NSPopUpButton) {
        let character = sender.titleOfSelectedItem == "Mia" ? GardenRoster.Character.mia : .vera
        promptEditor?.string = GardenPrompts.load(character)
    }

    private func showToast(_ text: String) {
        uiState.toastText = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            if self?.uiState.toastText == text {
                self?.uiState.toastText = nil
            }
        }
    }

    // MARK: - Window Delegate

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

/// Subtle themed camera zoom + Now Playing bar tucked into the bottom-left of the 3D viewport.
private struct VeraCityViewportOverlayView: View {
    @ObservedObject var state: VeraCityUIState
    let onZoomOut: () -> Void
    let onZoomIn: () -> Void
    let onResetCamera: () -> Void
    let onPrev: () -> Void
    let onPlayPause: () -> Void
    let onNext: () -> Void

    private var palette: VeraThemePalette { state.palette }

    var body: some View {
        HStack(spacing: 8) {
            // Camera zoom pill
            HStack(spacing: 4) {
                overlayIconButton("minus", action: onZoomOut)
                overlayIconButton("plus", action: onZoomIn)
                Button(action: onResetCamera) {
                    Text("Reset")
                        .font(palette.bodyFont(10.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                    .fill(palette.panelBackground.opacity(0.84))
            )
            .overlay(
                RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: palette.borderWidth)
            )

            // Now Playing pill (shown when active)
            if state.nowPlayingActive {
                HStack(spacing: 6) {
                    VeraLEDPip(status: state.musicPlaying ? .connected : .warning, palette: palette, size: 6)
                    Text(state.nowPlayingTitle)
                        .font(palette.bodyFont(11, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: 190, alignment: .leading)
                    overlayIconButton("backward.fill", action: onPrev)
                    overlayIconButton(state.musicPlaying ? "pause.fill" : "play.fill", action: onPlayPause)
                    overlayIconButton("forward.fill", action: onNext)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                        .fill(palette.panelBackground.opacity(0.86))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                        .strokeBorder(palette.borderStrong.opacity(0.75), lineWidth: palette.borderWidth)
                )
            }
        }
        .preferredColorScheme(palette.colorScheme)
    }

    private func overlayIconButton(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: max(3, palette.pillRadius - 3), style: .continuous)
                        .fill(palette.cardElevated.opacity(0.8))
                )
        }
        .buttonStyle(.plain)
    }
}

private final class GardenClickActionBox: NSObject {
    let action: GardenClickMenu.Action
    init(_ action: GardenClickMenu.Action) { self.action = action }
}
