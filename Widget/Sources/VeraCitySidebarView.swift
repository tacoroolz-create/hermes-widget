import AppKit
import SwiftUI

enum VeraCityMenuTab: String, CaseIterable, Identifiable, Sendable {
    case stage
    case voice
    case tech

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stage: return "Stage"
        case .voice: return "Voice"
        case .tech: return "Tech"
        }
    }

    var icon: String {
        switch self {
        case .stage: return "theatermasks"
        case .voice: return "waveform"
        case .tech: return "cpu"
        }
    }
}

struct VeraChatMessage: Identifiable, Equatable {
    enum Role: Equatable {
        case user
        case assistant(String)
        case system
    }

    let id = UUID()
    let role: Role
    let text: String
    let timestamp = Date()
}

struct VeraCityCharacterSlot: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let rosterCharacter: GardenRoster.Character?
    let available: Bool
    let defaultTheme: VeraThemeID
}

struct VeraCityTechSnapshot {
    var backendID: String = Backend.saved
    var directKind: String = DirectProvider.savedKind
    var directModel: String = DirectProvider.savedModel
    var directBaseURL: String = DirectProvider.savedBase
    var spotifyConfigured: Bool = SpotifyController.isConfigured
    var spotifyAuthorized: Bool = SpotifyController.isAuthorized
    var spotifyOutput: SpotifyController.Output = SpotifyController.Output.saved
    var spotifyPlayerReady: Bool = false
    var sttURL: String = ""
    var ttsURL: String = ""
    var voiceboxURL: String = ""
    var kokoroVoicesCount: Int = 0
    var voiceboxProfilesCount: Int = 0
    var kokoroStatus: String = ""
}

final class VeraCityUIState: ObservableObject {
    // Sidebar & menus
    @Published var sidebarCollapsed: Bool = false
    @Published var activeMenu: VeraCityMenuTab? = nil // Starts collapsed so chat fills panel!

    // Theme
    @Published var themeMode: VeraThemeMode = VeraThemeMode.restore()
    @Published var shadingMode: GardenCelShading.Mode = GardenCelShading.Mode.restore()

    // Stage
    @Published var character: GardenRoster.Character = .vera
    @Published var stage: GardenRoster.Stage = .teaGarden
    @Published var dress: GardenWardrobe.Preset = .classicCream
    @Published var outfit: GardenRoster.Outfit = .veraWhiteDress
    @Published var evenLight: Bool = false
    @Published var liveClock: Bool = true
    @Published var timeHour: Double = 12
    @Published var lightingMode: GardenLighting.Mode = .auto
    @Published var rain: Double = 0
    @Published var breeze: Double = 0
    @Published var wildlife: Double = 0
    @Published var swayEnabled: Bool = true
    @Published var catVisible: Bool = true

    // Chat & status
    @Published var messages: [VeraChatMessage] = []
    @Published var inputText: String = ""
    @Published var toastText: String? = nil
    @Published var focusText: String? = nil
    @Published var nowPlayingTitle: String = "Nothing playing"
    @Published var nowPlayingActive: Bool = false
    @Published var musicPlaying: Bool = false
    @Published var musicSource: GardenMusicPanel.Source = .radio
    @Published var volume: Double = 70

    // Voice
    @Published var voiceSnapshot = VeraCityVoiceSnapshot(
        listenOn: false, conversationOpen: false, speaking: false, backgroundMode: false,
        voiceID: "", voiceName: "System Default", voices: [],
        inputID: "", inputs: [], outputID: "", outputs: [], speechFallback: ""
    )
    @Published var ttsEngine: String = "apple" // "kokoro" | "voicebox" | "apple"
    @Published var listeningMode: String = UserDefaults.standard.string(forKey: "veraCity.voice.listeningMode") ?? "always"
    @Published var formantLipSync: Bool = true
    @Published var talkingGestures: Bool = true
    @Published var lookUpOnTyping: Bool = true

    // Tech & connections
    @Published var tech = VeraCityTechSnapshot()
    @Published var editableModel: String = DirectProvider.savedModel
    @Published var editableEndpointURL: String = DirectProvider.savedBase
    @Published var showSceneExtras: Bool = false
    @Published var showAddConnection: Bool = false
    @Published var addConnKind: String = "spotify"
    @Published var addConnValue: String = ""
    @Published var showAllTools: Bool = false

    var resolvedTheme: VeraThemeID {
        VeraThemeID.resolve(mode: themeMode, character: character)
    }

    var palette: VeraThemePalette {
        VeraThemePalette.palette(for: resolvedTheme)
    }

    var characterSlots: [VeraCityCharacterSlot] {
        return [
            VeraCityCharacterSlot(id: "vera", name: "Vera", subtitle: "Tea Garden", rosterCharacter: .vera, available: true, defaultTheme: .garden),
            VeraCityCharacterSlot(id: "mia", name: "Mia", subtitle: "Synthwave Apt", rosterCharacter: .mia, available: true, defaultTheme: .futureY2K),
            VeraCityCharacterSlot(id: "pip", name: "Pip", subtitle: "Workshop", rosterCharacter: .pip, available: true, defaultTheme: .robot),
            VeraCityCharacterSlot(id: "mike", name: "Mike", subtitle: "Iron Study", rosterCharacter: .mike, available: true, defaultTheme: .gigachad),
        ]
    }
}

struct VeraCityUIActions {
    var toggleSidebar: () -> Void
    var submitText: (String) -> Void
    var noteTyping: () -> Void
    var toggleMic: () -> Void
    var chip: (String) -> Void

    // Stage
    var selectCharacter: (VeraCityCharacterSlot) -> Void
    var selectStage: (GardenRoster.Stage) -> Void
    var selectDress: (GardenWardrobe.Preset) -> Void
    var selectOutfit: (GardenRoster.Outfit) -> Void
    var selectThemeMode: (VeraThemeMode) -> Void
    var selectShadingMode: (GardenCelShading.Mode) -> Void
    var setEvenLight: (Bool) -> Void
    var setLiveClock: (Bool) -> Void
    var setTimeHour: (Double) -> Void
    var setLightingMode: (GardenLighting.Mode) -> Void
    var setCameraPreset: (GardenCamera.Preset) -> Void
    var zoomIn: () -> Void
    var zoomOut: () -> Void
    var resetCamera: () -> Void
    var setRain: (Double) -> Void
    var setBreeze: (Double) -> Void
    var setWildlife: (Double) -> Void
    var setSway: (Bool) -> Void
    var setCat: (Bool) -> Void
    var playEmote: (String) -> Void
    var openPromptSheet: () -> Void

    // Now playing
    var prevTrack: () -> Void
    var playPauseTrack: () -> Void
    var nextTrack: () -> Void
    var stopTrack: () -> Void
    var setMusicSource: (GardenMusicPanel.Source) -> Void
    var setVolume: (Int) -> Void

    // Voice
    var prepareVoiceMenu: () -> Void
    var selectTTSEngine: (String) -> Void
    var selectListeningMode: (String) -> Void
    var voiceAction: (VeraCityVoiceAction) -> Void
    var setFormantLipSync: (Bool) -> Void
    var setTalkingGestures: (Bool) -> Void
    var setLookUpOnTyping: (Bool) -> Void

    // Tech & connections
    var selectBackend: (String) -> Void
    var selectDirectProvider: (String) -> Void
    var saveDirectConfig: (String, String) -> Void
    var spotifyLogin: () -> Void
    var spotifyDisconnect: () -> Void
    var setSpotifyOutput: (SpotifyController.Output) -> Void
    var saveConnection: (String, String) -> Void
    var openEndpoints: () -> Void
    var openModelSetup: () -> Void
    var openMemory: () -> Void
    var openSchedule: () -> Void
    var openStations: () -> Void
    var openReadingList: () -> Void
    var addReadingFile: () -> Void
    var openCharacterSettings: () -> Void
    var openGeneration: () -> Void
    var setWorkingFolder: () -> Void
    var openFeatures: () -> Void
    var toggleSprite: () -> Void
    var reloadChat: () -> Void
    var openInBrowser: () -> Void
    var restartApp: () -> Void
    var checkUpdates: () -> Void
    var openHelp: () -> Void
}

// MARK: - Main Sidebar View

struct VeraCitySidebarView: View {
    @ObservedObject var state: VeraCityUIState
    let actions: VeraCityUIActions



    private var palette: VeraThemePalette { state.palette }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 8)

            menuTabRow
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            if let activeMenu = state.activeMenu {
                expandedMenuDrawer(activeMenu)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            Divider()
                .overlay(palette.border)

            chatSection
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(
            LinearGradient(
                colors: [palette.panelBackground, palette.panelBackgroundSecondary],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .overlay(
            Rectangle()
                .fill(palette.border)
                .frame(width: 1),
            alignment: .leading
        )
        .preferredColorScheme(palette.colorScheme)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: state.activeMenu)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(GardenPrompts.windowTitle(state.character))
                        .font(palette.titleFont(17))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    VeraLEDPip(
                        status: state.voiceSnapshot.speaking ? .connected : (state.voiceSnapshot.listenOn ? .accent : .offline),
                        palette: palette
                    )
                }
                Text("(state.stage.menuTitle) · (palette.id.displayName)")
                    .font(palette.monoFont(10))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let focus = state.focusText, !focus.isEmpty {
                Text(focus)
                    .font(palette.monoFont(10))
                    .foregroundStyle(palette.accentText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(palette.accent))
            }

            Button {
                actions.toggleSidebar()
            } label: {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 28, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                            .fill(palette.cardElevated)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: palette.borderWidth)
                    )
            }
            .buttonStyle(.plain)
            .help("Collapse Sidebar (⌘\\)")
        }
    }

    // MARK: - 3 Collapsible Menu Pills (Default Collapsed)

    private var menuTabRow: some View {
        HStack(spacing: 6) {
            ForEach(VeraCityMenuTab.allCases) { tab in
                let isOpen = state.activeMenu == tab
                Button {
                    if tab == .voice && !isOpen {
                        actions.prepareVoiceMenu()
                    }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        state.activeMenu = isOpen ? nil : tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 11, weight: .semibold))
                        Text(palette.uppercaseHeaders ? tab.title.uppercased() : tab.title)
                            .font(palette.bodyFont(11.5, weight: .semibold))
                            .tracking(palette.usesHUDCorners ? 1.1 : 0.4)
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .opacity(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .foregroundStyle(isOpen ? palette.accentText : palette.textPrimary)
                    .background(
                        RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                            .fill(isOpen ? palette.accent : palette.cardBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                            .strokeBorder(isOpen ? palette.accent : palette.border, lineWidth: palette.borderWidth)
                    )
                    .shadow(color: isOpen ? palette.glow : .clear, radius: 7)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Expanded Menu Drawer

    private func expandedMenuDrawer(_ tab: VeraCityMenuTab) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 10) {
                switch tab {
                case .stage:
                    stageMenuContent
                case .voice:
                    voiceMenuContent
                case .tech:
                    techMenuContent
                }
            }
            .padding(10)
        }
        .frame(maxHeight: 335)
        .background(
            RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                .fill(palette.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                .strokeBorder(palette.borderStrong.opacity(0.85), lineWidth: palette.borderWidth)
        )
        .overlay(
            Group {
                if palette.usesChromeBevel || palette.usesHUDCorners {
                    RoundedRectangle(cornerRadius: max(1, palette.cardRadius - 1), style: .continuous)
                        .strokeBorder(palette.innerHairline, lineWidth: 0.5)
                        .padding(1)
                }
            }
        )
    }

    // MARK: - Stage Menu

    private var stageMenuContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // WHO
            VStack(alignment: .leading, spacing: 6) {
                VeraSectionHeader(title: "Who", palette: palette)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(state.characterSlots) { slot in
                        let selected = slot.rosterCharacter == state.character
                        Button {
                            actions.selectCharacter(slot)
                        } label: {
                            HStack(spacing: 6) {
                                VeraLEDPip(
                                    status: selected ? .accent : (slot.available ? .connected : .offline),
                                    palette: palette,
                                    size: 6
                                )
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(slot.name)
                                        .font(palette.bodyFont(12, weight: .semibold))
                                        .foregroundStyle(selected ? palette.accentText : palette.textPrimary)
                                    Text(slot.subtitle)
                                        .font(palette.bodyFont(9.5))
                                        .foregroundStyle(selected ? palette.accentText.opacity(0.82) : palette.textMuted)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 2)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                                    .fill(selected ? palette.accent : palette.cardElevated)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                                    .strokeBorder(selected ? palette.accent : palette.border, lineWidth: palette.borderWidth)
                            )
                            .opacity(slot.available ? 1.0 : 0.65)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // WHERE
            VStack(alignment: .leading, spacing: 6) {
                VeraSectionHeader(title: "Where", palette: palette)
                HStack(spacing: 6) {
                    ForEach(GardenRoster.Stage.allCases, id: \.rawValue) { stageOption in
                        VeraPillButton(
                            title: stageOption == .synthwaveApartment ? "Synthwave Apt" : stageOption.menuTitle,
                            icon: stageOption == .teaGarden ? "leaf" : "sparkles",
                            active: state.stage == stageOption,
                            palette: palette
                        ) {
                            actions.selectStage(stageOption)
                        }
                    }
                }
            }

            // WEARING
            VStack(alignment: .leading, spacing: 6) {
                VeraSectionHeader(title: "Wearing", palette: palette, trailing: state.character.menuTitle)
                let outfits = GardenRoster.outfits(for: state.character)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 102), spacing: 5)], alignment: .leading, spacing: 5) {
                    ForEach(outfits) { option in
                        VeraPillButton(
                            title: option.menuTitle,
                            active: state.outfit == option,
                            palette: palette
                        ) {
                            actions.selectOutfit(option)
                        }
                    }
                }
                if state.character == .vera && state.outfit.supportsDressColorPresets {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 5)], alignment: .leading, spacing: 5) {
                        ForEach(GardenWardrobe.Preset.allCases, id: \.rawValue) { preset in
                            VeraPillButton(
                                title: preset.menuTitle,
                                active: state.dress == preset,
                                palette: palette
                            ) {
                                actions.selectDress(preset)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }

            // THEME
            VStack(alignment: .leading, spacing: 6) {
                VeraSectionHeader(title: "Theme", palette: palette, trailing: state.themeMode == .auto ? "Auto → \(palette.id.displayName)" : nil)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 5)], alignment: .leading, spacing: 5) {
                    ForEach(VeraThemeMode.allCases) { mode in
                        VeraPillButton(
                            title: mode.shortLabel,
                            active: state.themeMode == mode,
                            palette: palette
                        ) {
                            actions.selectThemeMode(mode)
                        }
                    }
                }
            }

            // SHADING (Cel-Shaded vs PBR across characters, props & stages)
            VStack(alignment: .leading, spacing: 6) {
                VeraSectionHeader(title: "Shading", palette: palette, trailing: state.shadingMode.label)
                HStack(spacing: 6) {
                    ForEach(GardenCelShading.Mode.allCases) { mode in
                        VeraPillButton(
                            title: mode.label,
                            icon: mode == .cel ? "paintpalette" : "sun.max",
                            active: state.shadingMode == mode,
                            palette: palette
                        ) {
                            actions.selectShadingMode(mode)
                        }
                    }
                }
            }

            // SCENE, LIGHTING & CAMERA EXTRAS
            DisclosureGroup(isExpanded: $state.showSceneExtras) {
                VStack(alignment: .leading, spacing: 8) {
                    // Camera
                    HStack(spacing: 5) {
                        ForEach(GardenCamera.Preset.allCases, id: \.rawValue) { preset in
                            VeraPillButton(title: preset.menuTitle(for: state.character), palette: palette) {
                                actions.setCameraPreset(preset)
                            }
                        }
                        VeraPillButton(title: "Reset", icon: "arrow.counterclockwise", palette: palette) {
                            actions.resetCamera()
                        }
                    }

                    // Lighting toggles & modes
                    VeraToggleRow(title: "Even Light", isOn: Binding(
                        get: { state.evenLight },
                        set: { actions.setEvenLight($0) }
                    ), palette: palette)

                    VeraToggleRow(title: "Live Clock", isOn: Binding(
                        get: { state.liveClock },
                        set: { actions.setLiveClock($0) }
                    ), palette: palette, useSecondaryAccent: true)

                    if !state.liveClock {
                        HStack(spacing: 6) {
                            Text("Hour")
                                .font(palette.bodyFont(11))
                                .foregroundStyle(palette.textSecondary)
                            Slider(value: Binding(
                                get: { state.timeHour },
                                set: { actions.setTimeHour($0) }
                            ), in: 0...24)
                            .tint(palette.accent)
                            Text(String(format: "%02d:00", Int(state.timeHour) % 24))
                                .font(palette.monoFont(10.5))
                                .foregroundStyle(palette.textMuted)
                                .frame(width: 40, alignment: .trailing)
                        }
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 5)], alignment: .leading, spacing: 5) {
                        ForEach(GardenLighting.Mode.allCases, id: \.rawValue) { mode in
                            VeraPillButton(title: mode.menuTitle, active: state.lightingMode == mode, palette: palette) {
                                actions.setLightingMode(mode)
                            }
                        }
                    }

                    // Ambience sliders
                    sliderRow("Rain", value: Binding(get: { state.rain }, set: { actions.setRain($0) }))
                    sliderRow("Breeze", value: Binding(get: { state.breeze }, set: { actions.setBreeze($0) }))
                    sliderRow("Wildlife", value: Binding(get: { state.wildlife }, set: { actions.setWildlife($0) }))

                    VeraToggleRow(title: "Sway to Music", isOn: Binding(
                        get: { state.swayEnabled },
                        set: { actions.setSway($0) }
                    ), palette: palette)

                    VeraToggleRow(title: "Garden Cat", isOn: Binding(
                        get: { state.catVisible },
                        set: { actions.setCat($0) }
                    ), palette: palette, useSecondaryAccent: true)

                    // Emotes & prompt
                    HStack(spacing: 5) {
                        ForEach([("Laugh", "laugh"), ("Shrug", "shrug"), ("Sad", "sad"), ("Bow", "bow")], id: \.1) { pair in
                            VeraPillButton(title: pair.0, palette: palette) {
                                actions.playEmote(pair.1)
                            }
                        }
                    }

                    VeraPillButton(title: "Character Prompt…", icon: "text.quote", palette: palette) {
                        actions.openPromptSheet()
                    }
                }
                .padding(.top, 6)
            } label: {
                VeraSectionHeader(title: "Scene, Camera & Ambience", palette: palette)
            }
            .tint(palette.accent)
        }
    }

    // MARK: - Voice Menu

    private var voiceMenuContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // TTS ENGINE
            VStack(alignment: .leading, spacing: 6) {
                VeraSectionHeader(title: "TTS Engine", palette: palette)
                HStack(spacing: 6) {
                    ForEach([("kokoro", "Kokoro"), ("voicebox", "Voicebox"), ("apple", "Apple")], id: \.0) { engine in
                        VeraPillButton(
                            title: engine.1,
                            active: state.ttsEngine == engine.0,
                            palette: palette
                        ) {
                            actions.selectTTSEngine(engine.0)
                        }
                    }
                }
            }

            // VOICE SELECTOR
            VStack(alignment: .leading, spacing: 5) {
                VeraSectionHeader(title: "Voice", palette: palette, trailing: state.voiceSnapshot.voiceName)
                Picker("Voice", selection: Binding(
                    get: { state.voiceSnapshot.voiceID },
                    set: { actions.voiceAction(.selectVoice($0)) }
                )) {
                    ForEach(filteredVoices, id: \.id) { choice in
                        Text(choice.name).tag(choice.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // LISTENING MODE
            VStack(alignment: .leading, spacing: 6) {
                VeraSectionHeader(title: "Listening Mode", palette: palette)
                HStack(spacing: 6) {
                    VeraPillButton(
                        title: "Always",
                        icon: "ear",
                        active: state.listeningMode == "always",
                        palette: palette
                    ) {
                        actions.selectListeningMode("always")
                    }
                    VeraPillButton(
                        title: "Push-to-Talk",
                        icon: "mic.fill",
                        active: state.listeningMode == "ptt",
                        palette: palette
                    ) {
                        actions.selectListeningMode("ptt")
                    }
                }
                HStack(spacing: 6) {
                    VeraPillButton(
                        title: state.voiceSnapshot.listenOn ? "Mic: On" : "Mic: Off",
                        icon: state.voiceSnapshot.listenOn ? "mic.fill" : "mic.slash",
                        active: state.voiceSnapshot.listenOn,
                        palette: palette
                    ) {
                        actions.voiceAction(.toggleListen)
                    }
                    VeraPillButton(title: "Listen Now", palette: palette) {
                        actions.voiceAction(.listenNow)
                    }
                    VeraPillButton(title: "Stop", icon: "stop.fill", palette: palette) {
                        actions.voiceAction(.stopOutput)
                    }
                }
            }

            // AUDIO OUTPUT & MIC
            VStack(alignment: .leading, spacing: 6) {
                VeraSectionHeader(title: "Audio Output", palette: palette)
                Picker("Speaker", selection: Binding(
                    get: { state.voiceSnapshot.outputID },
                    set: { actions.voiceAction(.selectOutput($0)) }
                )) {
                    ForEach(state.voiceSnapshot.outputs, id: \.id) { choice in
                        Text(choice.name).tag(choice.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)

                if !state.voiceSnapshot.inputs.isEmpty {
                    VeraSectionHeader(title: "Microphone", palette: palette)
                    Picker("Microphone", selection: Binding(
                        get: { state.voiceSnapshot.inputID },
                        set: { actions.voiceAction(.selectInput($0)) }
                    )) {
                        ForEach(state.voiceSnapshot.inputs, id: \.id) { choice in
                            Text(choice.name).tag(choice.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            // LIVE ENGINE TOGGLES
            VStack(alignment: .leading, spacing: 8) {
                VeraSectionHeader(title: "Live Animation & Speech", palette: palette)
                VeraToggleRow(
                    title: "Formant Lip-Sync",
                    subtitle: "Live 5-vowel LPC mouth animation",
                    isOn: Binding(get: { state.formantLipSync }, set: { actions.setFormantLipSync($0) }),
                    palette: palette
                )
                VeraToggleRow(
                    title: "Talking Gestures",
                    subtitle: "OpenANI-1 Core ML speech motion",
                    isOn: Binding(get: { state.talkingGestures }, set: { actions.setTalkingGestures($0) }),
                    palette: palette,
                    useSecondaryAccent: true
                )
                VeraToggleRow(
                    title: "Look-Up on Typing",
                    subtitle: "Glance toward camera while you type",
                    isOn: Binding(get: { state.lookUpOnTyping }, set: { actions.setLookUpOnTyping($0) }),
                    palette: palette
                )
                VeraToggleRow(
                    title: "Voice Replies Only",
                    isOn: Binding(
                        get: { state.voiceSnapshot.backgroundMode },
                        set: { _ in actions.voiceAction(.toggleBackground) }
                    ),
                    palette: palette,
                    useSecondaryAccent: true
                )
            }

            VeraPillButton(title: "Voice Settings…", icon: "slider.horizontal.3", palette: palette) {
                actions.voiceAction(.openSettings)
            }
        }
    }

    private var filteredVoices: [VeraCityVoiceChoice] {
        let all = state.voiceSnapshot.voices
        switch state.ttsEngine {
        case "kokoro":
            let k = all.filter { $0.id.hasPrefix(Voice.kokoroPrefix) }
            return k.isEmpty ? all : k
        case "voicebox":
            let v = all.filter { $0.id.hasPrefix(Voice.voiceboxPrefix) }
            return v.isEmpty ? all : v
        default:
            let a = all.filter { !$0.id.hasPrefix(Voice.kokoroPrefix) && !$0.id.hasPrefix(Voice.voiceboxPrefix) }
            return a.isEmpty ? all : a
        }
    }

    // MARK: - Tech Menu

    private var techMenuContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            // ACTIVE LLM
            VStack(alignment: .leading, spacing: 7) {
                VeraSectionHeader(title: "Active LLM", palette: palette, trailing: state.tech.backendID.uppercased())
                HStack(spacing: 5) {
                    ForEach(Backend.all, id: \.1) { item in
                        VeraPillButton(
                            title: item.0,
                            active: state.tech.backendID == item.1,
                            palette: palette
                        ) {
                            actions.selectBackend(item.1)
                        }
                    }
                }

                Picker("Provider", selection: Binding(
                    get: { state.tech.directKind },
                    set: { actions.selectDirectProvider($0) }
                )) {
                    ForEach(DirectProvider.kinds, id: \.id) { kind in
                        Text(kind.label).tag(kind.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                HStack(spacing: 6) {
                    TextField("Model ID", text: $state.editableModel)
                        .textFieldStyle(.plain)
                        .font(palette.monoFont(11))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: palette.pillRadius).fill(palette.inputBackground))
                        .overlay(RoundedRectangle(cornerRadius: palette.pillRadius).strokeBorder(palette.border, lineWidth: 1))
                }

                HStack(spacing: 6) {
                    TextField("API Endpoint URL", text: $state.editableEndpointURL)
                        .textFieldStyle(.plain)
                        .font(palette.monoFont(11))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: palette.pillRadius).fill(palette.inputBackground))
                        .overlay(RoundedRectangle(cornerRadius: palette.pillRadius).strokeBorder(palette.border, lineWidth: 1))
                    VeraPillButton(title: "Apply", active: true, palette: palette) {
                        actions.saveDirectConfig(state.editableModel, state.editableEndpointURL)
                    }
                }

                VeraPillButton(title: "Set Up Model…", icon: "wand.and.stars", palette: palette) {
                    actions.openModelSetup()
                }
            }

            // CONNECTIONS
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    VeraSectionHeader(title: "Connections", palette: palette)
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            state.showAddConnection.toggle()
                        }
                    } label: {
                        Label("Add Connection", systemImage: state.showAddConnection ? "minus.circle" : "plus.circle")
                            .font(palette.bodyFont(10.5, weight: .semibold))
                            .foregroundStyle(palette.accent)
                    }
                    .buttonStyle(.plain)
                }

                // Spotify card
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        VeraLEDPip(
                            status: state.tech.spotifyAuthorized ? .connected : (state.tech.spotifyConfigured ? .warning : .offline),
                            palette: palette
                        )
                        Text("Spotify")
                            .font(palette.bodyFont(12, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Text(state.tech.spotifyAuthorized ? "Connected" : (state.tech.spotifyConfigured ? "Needs Login" : "Not Set"))
                            .font(palette.monoFont(10))
                            .foregroundStyle(palette.textMuted)
                    }
                    HStack(spacing: 5) {
                        VeraPillButton(
                            title: state.tech.spotifyAuthorized ? "Reconnect" : "Login",
                            icon: "music.note",
                            active: !state.tech.spotifyAuthorized,
                            palette: palette
                        ) {
                            actions.spotifyLogin()
                        }
                        if state.tech.spotifyAuthorized {
                            VeraPillButton(title: "Disconnect", palette: palette) {
                                actions.spotifyDisconnect()
                            }
                        }
                    }
                    HStack(spacing: 5) {
                        VeraPillButton(
                            title: "Active Device",
                            active: state.tech.spotifyOutput == .activeDevice,
                            palette: palette
                        ) {
                            actions.setSpotifyOutput(.activeDevice)
                        }
                        VeraPillButton(
                            title: "Vera (In-App)",
                            active: state.tech.spotifyOutput == .vera,
                            palette: palette
                        ) {
                            actions.setSpotifyOutput(.vera)
                        }
                    }
                }
                .veraCard(palette, padding: 8)

                // Local Speech Servers (Kokoro / Whisper / Voicebox)
                VStack(alignment: .leading, spacing: 5) {
                    connectionStatusRow(
                        name: "Kokoro TTS",
                        status: state.tech.kokoroVoicesCount > 0 ? .connected : (state.tech.ttsURL.isEmpty ? .offline : .warning),
                        detail: state.tech.kokoroVoicesCount > 0 ? "Local · \(state.tech.kokoroVoicesCount) voices" : (state.tech.kokoroStatus.isEmpty ? "Offline / Default" : state.tech.kokoroStatus)
                    )
                    connectionStatusRow(
                        name: "Whisper STT",
                        status: state.tech.sttURL.isEmpty ? .offline : .connected,
                        detail: state.tech.sttURL.isEmpty ? "Apple On-Device" : "Local Server"
                    )
                    connectionStatusRow(
                        name: "Voicebox",
                        status: state.tech.voiceboxProfilesCount > 0 ? .connected : (state.tech.voiceboxURL.isEmpty ? .offline : .warning),
                        detail: state.tech.voiceboxProfilesCount > 0 ? "\(state.tech.voiceboxProfilesCount) profiles" : "Not Set"
                    )
                    VeraPillButton(title: "Server Endpoints…", icon: "server.rack", palette: palette) {
                        actions.openEndpoints()
                    }
                }
                .veraCard(palette, padding: 8)

                // + Add Connection inline flow
                if state.showAddConnection {
                    VStack(alignment: .leading, spacing: 6) {
                        VeraSectionHeader(title: "+ Add Connection", palette: palette)
                        Picker("Type", selection: $state.addConnKind) {
                            Text("Spotify Client ID").tag("spotify")
                            Text("Kokoro / Whisper Server URL").tag("speech")
                            Text("Voicebox URL").tag("voicebox")
                            Text("Custom LLM Endpoint URL").tag("llm")
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)

                        HStack(spacing: 6) {
                            TextField(addConnectionPlaceholder, text: $state.addConnValue)
                                .textFieldStyle(.plain)
                                .font(palette.monoFont(11))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: palette.pillRadius).fill(palette.inputBackground))
                                .overlay(RoundedRectangle(cornerRadius: palette.pillRadius).strokeBorder(palette.border, lineWidth: 1))
                            VeraPillButton(title: "Save", active: true, palette: palette) {
                                let trimmed = state.addConnValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty else { return }
                                actions.saveConnection(state.addConnKind, trimmed)
                                state.addConnValue = ""
                                state.showAddConnection = false
                            }
                        }
                    }
                    .veraCard(palette, highlighted: true, padding: 8)
                }
            }

            // TOOLS & MENU-BAR CONTROLS
            DisclosureGroup(isExpanded: $state.showAllTools) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                    toolButton("Memory…", icon: "brain") { actions.openMemory() }
                    toolButton("Schedule…", icon: "calendar") { actions.openSchedule() }
                    toolButton("Stations…", icon: "radio") { actions.openStations() }
                    toolButton("Reading List…", icon: "book") { actions.openReadingList() }
                    toolButton("Add Reading…", icon: "doc.badge.plus") { actions.addReadingFile() }
                    toolButton("Characters…", icon: "person.2") { actions.openCharacterSettings() }
                    toolButton("Generation…", icon: "sparkles") { actions.openGeneration() }
                    toolButton("Work Folder…", icon: "folder") { actions.setWorkingFolder() }
                    toolButton("Features…", icon: "switch.2") { actions.openFeatures() }
                    toolButton("Toggle Sprite", icon: "figure.stand") { actions.toggleSprite() }
                    toolButton("Reload Chat", icon: "arrow.clockwise") { actions.reloadChat() }
                    toolButton("Browser UI", icon: "safari") { actions.openInBrowser() }
                    toolButton("Restart App", icon: "power") { actions.restartApp() }
                    toolButton("Updates…", icon: "arrow.down.circle") { actions.checkUpdates() }
                    toolButton("Help", icon: "questionmark.circle") { actions.openHelp() }
                }
                .padding(.top, 6)
            } label: {
                VeraSectionHeader(title: "Tools & Diagnostics", palette: palette)
            }
            .tint(palette.accent)
        }
    }

    private var addConnectionPlaceholder: String {
        switch state.addConnKind {
        case "spotify": return "Spotify Developer Client ID"
        case "speech": return "http://127.0.0.1:8880"
        case "voicebox": return "http://127.0.0.1:17493"
        default: return "https://api.openai.com/v1"
        }
    }

    private func connectionStatusRow(name: String, status: VeraLEDStatus, detail: String) -> some View {
        HStack(spacing: 6) {
            VeraLEDPip(status: status, palette: palette)
            Text(name)
                .font(palette.bodyFont(11.5, weight: .medium))
                .foregroundStyle(palette.textPrimary)
            Spacer()
            Text(detail)
                .font(palette.monoFont(10))
                .foregroundStyle(palette.textMuted)
                .lineLimit(1)
        }
    }

    private func toolButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                Text(title)
                    .font(palette.bodyFont(11, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(palette.textPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: palette.pillRadius).fill(palette.cardElevated))
            .overlay(RoundedRectangle(cornerRadius: palette.pillRadius).strokeBorder(palette.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func sliderRow(_ title: String, value: Binding<Double>) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(palette.bodyFont(11))
                .foregroundStyle(palette.textSecondary)
                .frame(width: 54, alignment: .leading)
            Slider(value: value, in: 0...100)
                .tint(palette.accent)
            Text("\(Int(value.wrappedValue))%")
                .font(palette.monoFont(10))
                .foregroundStyle(palette.textMuted)
                .frame(width: 32, alignment: .trailing)
        }
    }

    // MARK: - Chat-First Main Panel

    private var chatSection: some View {
        VStack(spacing: 0) {
            // Toast + Quick chips
            VStack(alignment: .leading, spacing: 6) {
                if let toast = state.toastText, !toast.isEmpty {
                    HStack(spacing: 6) {
                        VeraLEDPip(status: .accent, palette: palette, size: 6)
                        Text(toast)
                            .font(palette.bodyFont(11, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: palette.pillRadius).fill(palette.cardElevated))
                    .overlay(RoundedRectangle(cornerRadius: palette.pillRadius).strokeBorder(palette.borderStrong.opacity(0.6), lineWidth: 1))
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(["Chat", "Radio", "Focus 20m", "Roam"], id: \.self) { chipName in
                            VeraPillButton(title: chipName, palette: palette) {
                                actions.chip(chipName)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 6)

            // Live Chat Transcript
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if state.messages.isEmpty {
                            VStack(spacing: 6) {
                                Text("Say hello to \(state.character.menuTitle)")
                                    .font(palette.titleFont(15))
                                    .foregroundStyle(palette.textSecondary)
                                Text("Type below or tap the mic to start talking.")
                                    .font(palette.bodyFont(11.5))
                                    .foregroundStyle(palette.textMuted)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                        } else {
                            ForEach(state.messages) { msg in
                                chatBubble(msg)
                                    .id(msg.id)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .onChange(of: state.messages.count) { _, _ in
                    if let last = state.messages.last {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }

            Divider()
                .overlay(palette.border)

            // Chat Input & Mic Bar
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    TextField(GardenPrompts.inputPlaceholder(state.character), text: $state.inputText)
                        .textFieldStyle(.plain)
                        .font(palette.bodyFont(13))
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                                .fill(palette.inputBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                                .strokeBorder(palette.border, lineWidth: palette.borderWidth)
                        )
                        .onChange(of: state.inputText) { _, newValue in
                            if !newValue.isEmpty {
                                actions.noteTyping()
                            }
                        }
                        .onSubmit {
                            sendCurrentText()
                        }

                    Button {
                        sendCurrentText()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(palette.accentText)
                            .frame(width: 32, height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                                    .fill(palette.accent)
                            )
                            .shadow(color: palette.glow, radius: 5)
                    }
                    .buttonStyle(.plain)
                    .help("Send Message")

                    Button {
                        actions.toggleMic()
                    } label: {
                        Image(systemName: state.voiceSnapshot.listenOn ? "mic.fill" : "mic")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(state.voiceSnapshot.listenOn ? palette.accentText : palette.textPrimary)
                            .frame(width: 32, height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                                    .fill(state.voiceSnapshot.listenOn ? palette.accentSecondary : palette.cardElevated)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                                    .strokeBorder(state.voiceSnapshot.listenOn ? palette.accentSecondary : palette.border, lineWidth: palette.borderWidth)
                            )
                            .shadow(color: state.voiceSnapshot.listenOn ? palette.glow : .clear, radius: 6)
                    }
                    .buttonStyle(.plain)
                    .help(state.voiceSnapshot.listenOn ? "Mute Mic" : "Start Listening")
                }

                // Compact Voice status footer
                HStack(spacing: 6) {
                    VeraLEDPip(
                        status: state.voiceSnapshot.speaking ? .connected : (state.voiceSnapshot.listenOn ? .accent : .offline),
                        palette: palette,
                        size: 6
                    )
                    Text(VeraCityVoiceMenu.statusText(state.voiceSnapshot))
                        .font(palette.monoFont(10))
                        .foregroundStyle(palette.textMuted)
                        .lineLimit(1)
                    Spacer()
                    Text("⌘\\ sidebar")
                        .font(palette.monoFont(9.5))
                        .foregroundStyle(palette.textMuted.opacity(0.75))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(palette.panelBackgroundSecondary.opacity(0.95))
        }
    }

    private func sendCurrentText() {
        let trimmed = state.inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        state.inputText = ""
        actions.submitText(trimmed)
    }

    @ViewBuilder
    private func chatBubble(_ msg: VeraChatMessage) -> some View {
        switch msg.role {
        case .user:
            HStack {
                Spacer(minLength: 28)
                Text(msg.text)
                    .font(palette.bodyFont(12.5))
                    .foregroundStyle(palette.textPrimary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: palette.bubbleRadius, style: .continuous)
                            .fill(palette.bubbleUser)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: palette.bubbleRadius, style: .continuous)
                            .strokeBorder(palette.accent.opacity(0.45), lineWidth: 1)
                    )
            }

        case .assistant(let sender):
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(sender.uppercased())
                        .font(palette.monoFont(9.5))
                        .foregroundStyle(palette.accent)
                    Text(msg.text)
                        .font(palette.bodyFont(12.5))
                        .foregroundStyle(palette.textPrimary)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: palette.bubbleRadius, style: .continuous)
                        .fill(palette.bubbleAssistant)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: palette.bubbleRadius, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 1)
                )
                Spacer(minLength: 20)
            }

        case .system:
            HStack {
                Spacer(minLength: 10)
                Text(msg.text)
                    .font(palette.monoFont(10.5))
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(palette.bubbleSystem)
                    )
                Spacer(minLength: 10)
            }
        }
    }
}

// MARK: - Floating 3D Viewport Expand Button (Shown When Sidebar Is Collapsed)

struct VeraCityExpandPillView: View {
    @ObservedObject var state: VeraCityUIState
    let onExpand: () -> Void

    private var palette: VeraThemePalette { state.palette }

    var body: some View {
        Button(action: onExpand) {
            HStack(spacing: 6) {
                VeraLEDPip(
                    status: state.voiceSnapshot.speaking ? .connected : (state.voiceSnapshot.listenOn ? .accent : .offline),
                    palette: palette,
                    size: 6
                )
                Image(systemName: "sidebar.right")
                    .font(.system(size: 12, weight: .semibold))
                Text("Chat")
                    .font(palette.bodyFont(11.5, weight: .semibold))
            }
            .foregroundStyle(palette.textPrimary)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                    .fill(palette.panelBackground.opacity(0.88))
            )
            .overlay(
                RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                    .strokeBorder(palette.borderStrong, lineWidth: palette.borderWidth)
            )
            .shadow(color: Color.black.opacity(0.28), radius: 8, y: 2)
        }
        .buttonStyle(.plain)
        .help("Show Sidebar (⌘\\)")
        .preferredColorScheme(palette.colorScheme)
    }
}
