import AppKit
import ServiceManagement
import UniformTypeIdentifiers

/// Menu items whose title or checkmark is recomputed on open — looked up by tag
/// rather than by title, since the title is one of the things that changes.
private enum Tag {
    static let chat = 1, sprite = 2, size = 3, login = 4, voice = 5, voices = 6
    static let backends = 7, characters = 8, inputs = 9, outputs = 10, folder = 11
    static let wake = 12, profiles = 13, background = 14
    static let reading = 15, readingList = 16, hush = 17
    static let presets = 18, stations = 19, spotify = 20, spotifyOutput = 21, generation = 22, memory = 23
    static let conversationStart = 24, conversationEnd = 25
}



final class AppDelegate: NSObject, NSApplicationDelegate {
    private var proxy: ProxyProcess?
    private var sprite: SpriteWindowController?
    private var chat: ChatWindowController?
    private var veraCity: VeraCityWindowController?
    /// Chat pose stays until this time after the last typed or spoken turn.
    private var chatHoldUntil = Date.distantPast
    private var gardenListening = false
    private var gardenHopping = false
    private var gardenIntentTimer: Timer?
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
    /// Spotify search + playback. Holds its access token between queries, so
    /// it outlives any one command.
    private let spotify = SpotifyController()
    /// Lazily created only when in-app output is chosen. Remote Spotify users
    /// pay no WebView, SDK, or token cost for this feature.
    private var spotifyPlayer: SpotifyPlayerController?
    /// Last radio search results, so "next station" can cycle through them.
    /// Kept on the AppDelegate because RadioController is stateless across
    /// searches — the list is session state, not playback state.
    private var radioResults: [RadioController.Station] = []
    /// Index into `radioResults` for "next station". -1 means "not started".
    private var radioIndex = -1
    /// A close mishearing or a weak catalog match, waiting for yes/no.
    /// Cleared by the answer, by a different command, or after 25 seconds.
    private var awaiting: Awaiting?
    private var awaitingUntil = Date.distantPast

    private enum Awaiting {
        case command(VoiceCommand)
        case spotify(name: String, track: String, context: String?, playlist: Bool)
    }
    private var voiceSettings: VoiceSettingsController?
    private var endpoints: EndpointsController?
    /// First-run wizard, and the settings pane it becomes afterwards. Kept
    /// around so reopening it does not lose what was typed.
    private var onboarding: OnboardingController?
    private var help: HelpWindow?
    /// The feature windows — character editing, feature toggles, the schedule.
    /// Lazy like the rest of the cast: nothing they cost is spent until asked.
    private var characterWindow: CharacterWindowController?
    private var featuresWindow: FeaturesWindowController?
    private var scheduleWindow: ScheduleWindowController?
    /// Native, durable memory. The proxy only extracts candidates for it; the
    /// Swift store owns review, follow-up state and opening selection.
    private var memory: MemoryEngine?
    private var memoryWindow: MemoryWindowController?
    private var memoryOpeningScheduled = false
    private var generation: GenerationController?
    private var generationWindow: GenerationWindow?
    private var statusItem: NSStatusItem?
    /// Not assigned to the status item. AppKit's automatic status menu opens
    /// on the other display when every screen has a menu bar.
    private var statusMenu: NSMenu?
    /// Right-click menu beside Vera. The status item keeps a normal NSMenu.
    private let thoughtMenu = ThoughtMenuController()
    private var hotkey: Hotkey?
    /// The panic stop, ⌥Escape. Separate from `hotkey` so one being taken by
    /// another app does not cost the other.
    private var hushKey: Hotkey?
    /// Bumped by every "stop". Anything that answers over the network captures
    /// it before it asks and checks it before it speaks, so a stop said in the
    /// second the lookup took beats it home. See `hush` and `stillWanted`.
    private var interruptEpoch = 0
    /// Alarms, timers and scheduled briefings. Created up front: pending
    /// entries load from disk at launch and must tick whether or not anything
    /// has spoken to it yet.
    private let scheduler = Scheduler()
    /// Timed focus session. No alarm tone — she speaks when it ends.
    private let focus = FocusController()
    /// Audiobook reader — created lazily on first "read me X" command.
    private var reader: Reader?
    /// The wake word paused a reading, so it resumes once she has replied.
    /// Cleared by any reader command — an explicit "stop" outranks this.
    private var pausedReadingOnWake = false
    /// Reading List management window — kept around so it survives closing.
    private var readingListController: ReadingListController?
    /// Saved stations and podcasts, added and deleted in one window.
    private var stationsController: StationsWindowController?

    func applicationDidFinishLaunching(_ note: Notification) {
        let proxy: ProxyProcess
        do {
            proxy = try ProxyProcess()
        } catch {
            fatal(error.localizedDescription)
            return
        }
        self.proxy = proxy
        radio.setVolume(Float(veraCityVolume()) / 100)

        // serve.py's provider catalog, fetched once at launch so the setup
        // pane lists what the proxy actually knows. Until it answers — and
        // on any failure forever — the builtin list stands in.
        DirectProvider.syncCatalog(proxy: proxy)

        // A local model server is no use if it has to be started by hand every
        // launch, and starting one for a backend that is not selected would be
        // 3GB of resident nothing. Failure is silent on purpose: the setup pane
        // is where you go to find out why, and a modal here would fire before
        // the sprite has even drawn.
        if Backend.saved == "direct", !DirectProvider.savedCommand.isEmpty {
            try? LocalServer.start(LocalServer.model, DirectProvider.savedCommand)
        }

        // Before the sprite exists: it draws its first frame in init, and doing
        // this afterwards would show the default character for one frame.
        Character.apply()

        let sprite = SpriteWindowController()
        let chat = ChatWindowController(url: proxy.url)
        let veraCity = VeraCityWindowController()
        veraCity.host = self
        voice.refreshKokoroHealth(force: true)
        self.sprite = sprite
        self.chat = chat
        self.veraCity = veraCity
        syncDesktopPetCharacter()

        focus.onTick = { [weak self] text in
            self?.sprite?.setFocusCountdown(text)
        }
        focus.onFinished = { [weak self] seconds in
            guard let self else { return }
            self.voice.speak("It's been \(FocusTime.spoken(seconds: seconds)). Let's get up and stretch.",
                             force: true)
            self.sprite?.endFocus()
            self.unduckForFocus()
            self.veraCity?.apply(intent: GardenIntent(focusFinished: true))
            self.refreshGarden()
        }

        // Clicking her toggles the chat. If she is mid-bubble, the click is
        // answering the bubble — dismiss it rather than leaving it hanging over
        // a conversation the user is now reading.
        sprite.onClick = { [weak self] in
            // Clicking her opens the chat, always. It used to double as "be
            // quiet" while she spoke, but that meant reading the reply killed
            // the voice reading it — and with barge-in ("hey hermes, stop
            // talking") the click no longer has to be the interrupt. ⌥Escape
            // and the menu's Hush still stop a ringing alarm.
            self?.toggleChat()
        }
        bubble.onClick = { [weak self] in self?.showChat() }

        chat.onExpression = { [weak sprite, weak self] in
            sprite?.set(expression: $0)
            self?.voice.playExpression($0)
            self?.veraCity?.playExpression($0)
        }
        // The speech timeline's own expression: the reply's dominant mood,
        // fired when audio starts (not when the text streamed in), and neutral
        // when it ends. Same action as `chat.onExpression` — a different clock.
        voice.onExpression = { [weak sprite, weak self] in
            sprite?.set(expression: $0)
            self?.voice.playExpression($0)
            self?.veraCity?.playExpression($0)
        }
        chat.onReply = { [weak self] text, mood in
            self?.veraCity?.appendVera(text)
            self?.holdChatPose()
            self?.voice.speak(text, expression: mood)
            self?.messageArrived()
        }
        chat.onUserLine = { [weak self] text in
            self?.veraCity?.appendUser(text)
            self?.holdChatPose()
        }
        chat.onSystemLine = { [weak self] text in
            self?.veraCity?.appendSystem(text)
        }
        veraCity.onHidden = { [weak self] in self?.cityDidHide() }
        veraCity.onShown = { [weak self] in self?.cityDidShow() }

        do {
            let store = try MemoryStore()
            let extractURL = URL(string: "http://127.0.0.1:\(proxy.port)/api/memory/extract")!
            let memory = MemoryEngine(store: store, extractURL: extractURL)
            self.memory = memory
            memory.onChange = { [weak self] in self?.memoryWindow?.refresh() }
            chat.onMemoryUser = { [weak self, weak memory] text in
                self?.generation?.noteNewUserTurn()
                guard let memory, let item = memory.rememberExplicit(text) else { return }
                self?.chat?.system("◆ Remembered in \(Character.current?.label ?? "Vera")'s native memory: \(item.summary)")
            }
            chat.onMemoryTurn = { [weak self, weak memory] user, assistant in
                memory?.allowsImageProposals = self?.generation?.proactiveEnabled ?? false
                memory?.capture(user: user, assistant: assistant)
            }
            chat.onMemoryNew = { [weak self] in
                self?.generation?.noteNewUserTurn()
                self?.scheduleMemoryOpening()
            }
        } catch {
            // Chat remains usable if its optional memory database cannot open.
            // The Memory menu gives the actual error rather than a blank pane.
            NSLog("%@ memory unavailable: %@", Character.current?.label ?? "Vera", error.localizedDescription)
        }

        do {
            let generation = try GenerationController()
            self.generation = generation
            generation.onMessage = { [weak chat] text in chat?.system(text) }
            generation.onSpeak = { [weak self] text in
                if self?.voice.enabled == true { self?.voice.speak(text, force: true) }
            }
            chat.onGenerateImage = { [weak generation] prompt in
                generation?.noteNewUserTurn()
                generation?.generateExplicit(prompt)
            }
            memory?.onImageProposal = { [weak generation] proposal in
                generation?.handle(proposal)
            }
        } catch {
            NSLog("Vera image generation unavailable: %@", error.localizedDescription)
            chat.onGenerateImage = { [weak chat] _ in
                chat?.system("◆ The native image ledger could not be opened: \(error.localizedDescription)")
            }
        }

        // Unprompted messages are held open here rather than in the page — see
        // PushClient for why the page cannot be trusted to be awake for them.
        push = PushClient(url: proxy.pushURL) { [weak self] text in
            self?.chat?.deliverPush(text)
            self?.voice.speak(text)
            self?.messageArrived()
        }

        voice.onCommand = { [weak self] text in
            guard let self else { return }
            self.veraCity?.appendUser(text)
            self.holdChatPose()
            // A pending "did you mean" is answered before anything else, so
            // "yes" is not sent to the model and "stop" is not taken as the book.
            if let pending = self.awaiting, Date() < self.awaitingUntil {
                if VoiceCommands.isYes(text) {
                    self.awaiting = nil
                    self.runAwaiting(pending)
                    return
                }
                if VoiceCommands.isNo(text) {
                    self.awaiting = nil
                    self.voice.speak("Okay.", force: true)
                    self.endDuck()
                    return
                }
                self.awaiting = nil
            } else {
                self.awaiting = nil
            }
            // "Stop" on its own means the book when a book is what she was
            // doing. Out of that context it is too vague to act on and goes
            // to the AI like anything else.
            let bare = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased().trimmingCharacters(in: .punctuationCharacters)
            if self.pausedReadingOnWake,
               ["stop", "stop it", "shut up", "enough", "never mind"].contains(bare) {
                self.executeVoiceCommand(.stopReading)
                return
            }
            // His matcher owns the session flag and every command. A close
            // mishearing that it does not claim asks once, then stops.
            if let cmd = VoiceCommands.match(text, conversation: self.voice.conversationOpen) {
                if cmd != .generatePendingImage { self.generation?.noteNewUserTurn() }
                self.executeVoiceCommand(cmd)
                return
            }
            if let resolution = VoiceCommands.resolve(text) {
                switch resolution.decision {
                case .act:
                    if resolution.command != .generatePendingImage { self.generation?.noteNewUserTurn() }
                    self.executeVoiceCommand(resolution.command)
                case .confirm:
                    self.ask(resolution.prompt, .command(resolution.command))
                }
                return
            }
            // Showing the chat is not politeness. WebKit suspends a page whose
            // window has never been on screen (see PushClient), and a suspended
            // page would queue the message instead of sending it.
            self.veraCity?.appendUser(text)
            self.holdChatPose()
            if self.voice.backgroundMode {
                // Background mode: don't pop the chat. But wake the page once
                // so the JS runs — a never-shown page stays suspended.
                self.chat?.wake()
            } else {
                self.showChat()
            }
            self.generation?.noteNewUserTurn()
            self.chat?.send(text)
        }
        // Opening or closing the follow-up session (by voice, menu, or the idle
        // timeout) is announced in the chat so the silent state change has a
        // breadcrumb. The menu item's checkmark is recomputed on open instead.
        voice.onConversation = { [weak self] open in
            self?.chat?.system(open
                ? "◆ Ongoing conversation — speak freely, no wake word. Say \"goodbye\" to stop."
                : "◆ Conversation ended.")
        }
        // Between the wake word and the end of the sentence is a second and a
        // half of nothing. Say she heard it, or the only way to know is to
        // finish talking and wait.
        voice.onBecameBusy = { [weak self] in
            self?.sprite?.cancelFidget()
            self?.disarmFidget()
        }
        voice.onWake = { [weak self, weak sprite] in
            // A fidget in progress has to get out of the way before the
            // surprised face. Background mode skips that face, so cancel here
            // too rather than only inside the pose change.
            self?.sprite?.cancelFidget()
            self?.disarmFidget()
            // Pause music/podcasts so she can hear the command and be heard
            // over the reply. The media key is a toggle, so it only fires
            // when ducking is on — resume happens in `onDoneSpeaking`.
            if self?.voice.duckMedia == true { self?.media.pause() }
            // Radio ducks too — pause() is a no-op if nothing is playing, so
            // it never starts a stream that was off.
            if self?.voice.duckMedia == true { self?.radio.pause() }
            // Spotify's SDK is not controlled by the system media key. Its own
            // duck state remembers why playback paused until the reply ends.
            if self?.voice.duckMedia == true { self?.spotifyPlayer?.duck() }
            // Reading ducks too, and unconditionally: she cannot be heard over
            // her own narration, and the silence is the only sign she heard.
            if self?.reader?.isReading == true {
                self?.reader?.pause()
                self?.pausedReadingOnWake = true
            }
            // Background mode: no sprite reaction — she listens without moving.
            guard self?.voice.backgroundMode != true else { return }
            sprite?.set(expression: "surprised")
            self?.gardenListening = true
            self?.refreshGarden()
        }

        // She finished speaking a reply — resume whatever was paused on wake.
        // Always call resume() — it checks its own wasPaused flag, so it
        // won't start playback if nothing was paused. Checking duckMedia here
        // instead would leave music stuck if the user toggled ducking off
        // between the pause and the resume.
        // Her name came through half-heard — drop the stream's volume so the
        // retry is not fighting it. This is the override that does not need a
        // clean match to fire.
        voice.onNearWake = { [weak self] in self?.radio.duckVolume() }

        voice.onSpeechFrame = { [weak self] level, snippet in
            MainActor.assumeIsolated {
                self?.veraCity?.garden.setSpeech(level: level, snippet: snippet)
            }
        }
        voice.onFormantFrame = { [weak self] weights in
            MainActor.assumeIsolated {
                self?.veraCity?.garden.setFormants(weights)
            }
        }
        voice.onSpeechPCM = { [weak self] buffer in
            self?.veraCity?.garden.feedSpeechPCM(buffer)
        }
        voice.onDoneSpeaking = { [weak self] in
            self?.media.resume()
            self?.spotifyPlayer?.unduck()
            self?.radio.unduckVolume()
            self?.radio.resume()
            self?.resumeWakePausedReading()
            self?.armFidget()
            self?.gardenListening = false
            self?.refreshGarden()
        }
        sprite.onPose = { [weak self] pose in
            if pose == "neutral" { self?.armFidget() }
            else { self?.disarmFidget() }
        }

        // A schedule entry came due: ring, speak, or ask the AI. The AI path
        // goes through the chat like any other message, so the reply is spoken
        // by the existing onReply handler — nothing new to wire.
        scheduler.onFire = { [weak self] entry in
            guard let self else { return }
            // A row that fired drops off the list if anyone has the window open.
            self.scheduleWindow?.refresh()
            switch entry.action {
            case .alarm:
                self.scheduler.ring()
            case .say(let text):
                self.voice.speak(text, force: true)
            case .ask(let prompt):
                self.chat?.wake()
                self.chat?.send(prompt)
            }
        }

        // Spoken only once a station has actually produced audio, and only
        // after the list is exhausted. The old path spoke "playing" before
        // the stream connected, then apologized, and the apology's end
        // restarted the dead player.
        radio.onStationStarted = { [weak self] station, index in
            guard let self else { return }
            self.radioIndex = index
            self.voice.speak("Playing \(station.name).", force: true)
        }
        radio.onGaveUp = { [weak self] tries, hadStarted in
            self?.voice.speak(RadioController.gaveUpLine(tries: tries, hadStarted: hadStarted),
                              force: true)
        }

        // Every route into an episode — "play X podcast", "next episode",
        // "play episode 5", the window's Play button — lands here, so the
        // announcement is written once.
        radio.onEpisodeChange = { [weak self] episode in
            self?.voice.speak("Episode \(episode.title).", force: true)
        }

        // Dropping a folder on her is the shortest possible way to say "work
        // here" — no panel, no path typed, which is the whole point of the app.
        sprite.onDrop = { [weak self] urls in self?.handleDrop(urls) }

        buildStatusItem(sprite: sprite)
        sprite.showWindow(nil)
        sprite.setVisible(false)
        chat.wake()
        veraCity.showGarden()
        startGardenIntentTimer()
        armFidget()

        // ponytail: fixed at ⌥Space. Making it configurable means a recorder
        // control and a preferences window, and the menu already shows what it
        // is. Nil back means another launcher owns the combination — no alert,
        // the menu bar and the sprite both still work.
        hotkey = Hotkey.optionSpace { [weak self] in self?.summon() }
        // The other half: she can be summoned from anywhere, so she has to be
        // stoppable from anywhere too.
        hushKey = Hotkey.optionEscape { [weak self] in self?.hush() }

        // No-op until Info.plist names a feed — see Updater.
        Updater.shared.start()

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        // First launch. Deliberately last: the proxy has to be up before the
        // model pane can test a connection or list models, and the sprite has
        // to exist before choosing a character can be shown to do anything.
        if !OnboardingController.completed {
            // A beat, so the window opens over a desktop that already has her
            // on it rather than racing the first frame.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.showOnboarding(page: .character, firstRun: true)
            }
        }
        scheduleMemoryOpening()
        if SpotifyController.Output.saved == .vera {
            // Persisted output means persisted intent: reconnect after relaunch
            // instead of leaving the menu checked while the SDK is absent.
            startSpotifyPlayer()
        }
    }

    /// Custom URL scheme handler — Spotify OAuth redirects here after the
    /// user logs in. The scheme (`hermes-widget://`) is registered in
    /// Info.plist under CFBundleURLTypes.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == SpotifyController.redirectScheme {
            spotify.handleURL(url)
        }
    }

    /// The first-run wizard, and afterwards the settings pane behind
    /// "Set Up Model…". One window, opened at a different page.
    private func showOnboarding(page: OnboardingController.Page, firstRun: Bool) {
        if onboarding == nil {
            onboarding = OnboardingController(proxy: proxy, voice: voice) {
                [weak self] characterChanged in
                guard let self, characterChanged else { return }
                // Same repaint the menu's character switch does: the artwork
                // behind every expression changed without the expression doing so.
                self.sprite?.refresh()
                self.chat?.setCharacter(Character.saved)
            }
        }
        onboarding?.show(page: page, firstRun: firstRun)
    }

    func applicationWillTerminate(_ note: Notification) {
        sprite?.savePosition()
        push?.stop()
        voice.stop()
        spotifyPlayer?.stop()
        proxy?.stop()
        LocalServer.stopAll()
    }

    // MARK: - Memory opening

    /// At most one deserved follow-up per conversation start. The store chooses
    /// and records the ask before WebKit delivery, so a hidden/suspended page
    /// cannot turn a missed render into the same question on every relaunch.
    private func scheduleMemoryOpening(attempt: Int = 0) {
        guard !memoryOpeningScheduled else { return }
        memoryOpeningScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self else { return }
            self.memoryOpeningScheduled = false
            guard OnboardingController.completed, let memory = self.memory, let chat = self.chat,
                  let item = memory.nextOpening(), item.followUp != nil else { return }
            chat.ifReadyForOpening { [weak self] ready in
                guard let self else { return }
                guard ready else {
                    // A cold proxy or a reply already streaming wins. Retry a
                    // few times without consuming the follow-up's cooldown.
                    if attempt < 4 { self.scheduleMemoryOpening(attempt: attempt + 1) }
                    return
                }
                guard memory.markAsked(item) else { return }
                // Selection and cooldown are already settled. Only the wording
                // is generated, using the selected character's effective prompt.
                self.memoryOpeningScheduled = true
                let character = Character.current
                memory.phrase(item: item, character: character?.label ?? "Vera",
                              persona: character?.prompt ?? "") { [weak self] text in
                    guard let self else { return }
                    self.memoryOpeningScheduled = false
                    chat.wake()
                    chat.deliverPush(text)
                    chat.system("◆ Native memory follow-up · \(item.summary) · open Memory… to resolve or snooze.")
                    self.voice.speak(text)
                    self.messageArrived()
                }
            }
        }
    }

    // MARK: - Chat

    private func toggleChat() {
        bubble.hide()
        if veraCity?.isShown == true {
            veraCity?.hideGarden()
        } else {
            showChat()
        }
    }

    private func showChat() {
        bubble.hide()
        chat?.wake()
        veraCity?.showGarden()
    }

    private func holdChatPose() {
        chatHoldUntil = Date().addingTimeInterval(25)
        refreshGarden()
    }

    private func startGardenIntentTimer() {
        gardenIntentTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshGarden()
        }
        RunLoop.main.add(timer, forMode: .common)
        gardenIntentTimer = timer
        refreshGarden()
    }

    private func refreshGarden() {
        let chatting = voice.conversationOpen || Date() < chatHoldUntil
        let music = radio.isPlaying || (spotifyPlayer?.isPlaying ?? false)
        MainActor.assumeIsolated {
            veraCity?.garden.setSpeaking(voice.speaking)
            if !voice.speaking {
                veraCity?.garden.setFormants(.zero)
                veraCity?.garden.setSpeech(level: 0, snippet: "")
            }
        }
        veraCity?.apply(intent: GardenIntent(
            chatting: chatting,
            listening: gardenListening,
            musicPlaying: music,
            focusActive: focus.isActive,
            focusFinished: false))
    }

    private func cityDidHide() {
        guard let sprite, !gardenHopping else { return }
        syncDesktopPetCharacter()
        gardenHopping = true
        DesktopHopTransition.hopOut(sprite: sprite) { [weak self] in
            self?.gardenHopping = false
        }
    }

    /// The desktop pet uses the same Vera / Mia roster entry as the City window.
    private func syncDesktopPetCharacter() {
        let gardenCharacter = MainActor.assumeIsolated {
            veraCity?.garden.character ?? GardenRoster.restore().character
        }
        let name = GardenPetSync.spriteCharacter(for: gardenCharacter)
        if Character.saved != name {
            Character.saved = name
        }
        Character.reload()
        Character.apply()
        sprite?.refresh()
        chat?.setCharacter(name)
    }

    private func cityDidShow() {
        guard let sprite else { return }
        gardenHopping = true
        DesktopHopTransition.hopIn(sprite: sprite) { [weak self] in
            self?.gardenHopping = false
        }
    }

    /// The hotkey's toggle. Deliberately not `toggleChat()`: the chat floats, so
    /// it can be visible while another app is frontmost, and hiding it there
    /// would be the opposite of what the key was pressed for.
    private func summon() {
        if veraCity?.isShown == true && NSApp.isActive {
            veraCity?.hideGarden()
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
        let dropped = urls.map { $0.path.contains(" ") ? "\"\($0.path)\"" : $0.path }
            .joined(separator: " ")
        chat?.insert(dropped)
        veraCity?.insert(dropped)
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
        guard chat != nil, veraCity?.isShown != true, let sprite, sprite.isVisible else { return }
        bubble.show(at: sprite.headAnchor)
    }

    @objc private func screensChanged() {
        sprite?.clampToScreen()
        bubble.hide()
        thoughtMenu.close()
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
        item.button?.toolTip = GardenPrompts.windowTitle(GardenRoster.restore().character)
        item.button?.target = self
        item.button?.action = #selector(openStatusMenu(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // Three groups — how she looks, who answers, how she talks — plus the
        // app's own housekeeping. Only the two toggles used every day stay at
        // the top level.
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Show Vera City", action: #selector(menuToggleChat), keyEquivalent: "").tag = Tag.chat
        menu.addItem(withTitle: "Show Sprite", action: #selector(menuToggleSprite), keyEquivalent: "").tag = Tag.sprite
        menu.addItem(.separator())

        let sizes = NSMenu()
        for (title, value) in [("Small", 0.55), ("Medium", 0.75), ("Large", 1.0)] {
            let entry = NSMenuItem(title: title, action: #selector(menuSetSize), keyEquivalent: "")
            entry.representedObject = value
            sizes.addItem(entry)
        }

        let appearance = NSMenu()
        appearance.addItem(submenu(sizes, titled: "Sprite Size", tag: Tag.size))
        appearance.addItem(submenu(characterMenu(), titled: "Character", tag: Tag.characters))
        appearance.addItem(withTitle: "Reset Position", action: #selector(menuResetPosition), keyEquivalent: "")
        menu.addItem(submenu(appearance, titled: "Appearance"))

        let backends = NSMenu()
        for (title, value) in Backend.all {
            let entry = NSMenuItem(title: title, action: #selector(menuSetBackend), keyEquivalent: "")
            entry.representedObject = value
            backends.addItem(entry)
        }

        let agent = NSMenu()
        agent.addItem(submenu(backends, titled: "Backend", tag: Tag.backends))
        // Populated on open: the roster comes from the proxy, which may not be
        // up yet when this menu is built.
        let profiles = NSMenu()
        profiles.delegate = self
        agent.addItem(submenu(profiles, titled: "Profile", tag: Tag.profiles))
        agent.addItem(withTitle: "Working Folder…", action: #selector(menuSetFolder),
                      keyEquivalent: "").tag = Tag.folder
        agent.addItem(withTitle: "Set Up Model…", action: #selector(menuSetUpModel),
                      keyEquivalent: "")
        agent.addItem(withTitle: "Memory…", action: #selector(menuMemory),
                      keyEquivalent: "").tag = Tag.memory
        agent.addItem(withTitle: "Generation…", action: #selector(menuGeneration),
                      keyEquivalent: "").tag = Tag.generation
        let presets = NSMenu()
        presets.delegate = self
        agent.addItem(submenu(presets, titled: "Model Presets", tag: Tag.presets))
        agent.addItem(withTitle: "Spotify Login…",
                      action: #selector(menuSpotifyLogin), keyEquivalent: "").tag = Tag.spotify
        let spotifyOutputs = NSMenu()
        for (title, raw) in [("Active Spotify Device", SpotifyController.Output.activeDevice.rawValue),
                             ("Vera (In-App)", SpotifyController.Output.vera.rawValue)] {
            let entry = NSMenuItem(title: title, action: #selector(menuSpotifyOutput),
                                   keyEquivalent: "")
            entry.representedObject = raw
            spotifyOutputs.addItem(entry)
        }
        agent.addItem(submenu(spotifyOutputs, titled: "Spotify Output", tag: Tag.spotifyOutput))
        menu.addItem(submenu(agent, titled: "Agent"))

        let voices = NSMenu()
        voices.addItem(withTitle: "Voice Chat",
                       action: #selector(menuToggleVoice), keyEquivalent: "").tag = Tag.voice
        voices.addItem(withTitle: "Start Conversation",
                       action: #selector(menuStartConversation), keyEquivalent: "").tag = Tag.conversationStart
        voices.addItem(withTitle: "End Conversation",
                       action: #selector(menuEndConversation), keyEquivalent: "").tag = Tag.conversationEnd
        voices.addItem(withTitle: "Voice Replies Only",
                       action: #selector(menuToggleBackground), keyEquivalent: "").tag = Tag.background
        voices.addItem(withTitle: "Stop Talking",
                       action: #selector(menuHush), keyEquivalent: "").tag = Tag.hush
        voices.addItem(.separator())
        voices.addItem(withTitle: "Voice Settings…",
                       action: #selector(menuVoiceSettings), keyEquivalent: "").tag = Tag.wake
        voices.addItem(withTitle: "Endpoints…",
                       action: #selector(menuEndpoints), keyEquivalent: "")
        voices.addItem(.separator())
        voices.addItem(submenu(voiceMenu(), titled: "Voice", tag: Tag.voices))
        voices.addItem(submenu(deviceMenu(input: true, action: #selector(menuSetInput)),
                               titled: "Microphone", tag: Tag.inputs))
        voices.addItem(submenu(deviceMenu(input: false, action: #selector(menuSetOutput)),
                               titled: "Speaker", tag: Tag.outputs))
        voices.addItem(.separator())
        voices.addItem(withTitle: "Add Reading File…",
                       action: #selector(menuAddReadingFile), keyEquivalent: "").tag = Tag.reading
        voices.addItem(withTitle: "Reading List…",
                       action: #selector(menuReadingList), keyEquivalent: "").tag = Tag.readingList
        voices.addItem(withTitle: "Stations & Podcasts…",
                       action: #selector(menuStations), keyEquivalent: "").tag = Tag.stations
        voices.addItem(withTitle: "Schedule…",
                       action: #selector(menuSchedule), keyEquivalent: "")
        menu.addItem(submenu(voices, titled: "Voice"))

        let app = NSMenu()
        app.addItem(withTitle: "Reload Chat", action: #selector(menuReload), keyEquivalent: "")
        app.addItem(withTitle: "Restart Vera Agent", action: #selector(menuRestart), keyEquivalent: "r")
        app.addItem(withTitle: "Open in Browser", action: #selector(menuOpenInBrowser), keyEquivalent: "")
        app.addItem(withTitle: "Features…", action: #selector(menuFeatures), keyEquivalent: "")
        app.addItem(withTitle: "Launch at Login",
                    action: #selector(menuToggleLogin), keyEquivalent: "").tag = Tag.login
        app.addItem(withTitle: "Check for Updates…",
                    action: #selector(menuCheckForUpdates), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(submenu(app, titled: "Vera Agent"))
        menu.addItem(withTitle: "Vera Agent Help", action: #selector(menuHelp), keyEquivalent: "?")

        for entry in menu.deepItems where entry.action != nil { entry.target = self }

        // Quit is added after the retargeting loop on purpose: `terminate:` is
        // NSApplication's, and pointing it at this delegate — which does not
        // respond to it — is enough for AppKit to grey the item out.
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Quit Vera Agent",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp

        // Leave item.menu unset. With a menu bar on every display, AppKit
        // mirrors that automatic menu onto the other screen. openStatusMenu
        // anchors it to the button that was clicked.
        statusMenu = menu
        statusItem = item
        // Same items as the status menu. Right-click draws them as a thought
        // bubble beside her, on her window's screen.
        sprite.contextMenu = menu
        sprite.onContextMenu = { [weak self, weak sprite] in
            guard let self, let sprite, let menu = sprite.contextMenu else { return }
            if self.thoughtMenu.isOpen {
                self.thoughtMenu.close()
            } else {
                self.thoughtMenu.show(menu: menu, near: sprite.headAnchor, beside: sprite.window)
            }
        }
    }

    /// The status button's window is the display that was clicked. Its frame,
    /// converted to screen coordinates, is the menu's top-left.
    @objc private func openStatusMenu(_ sender: NSStatusBarButton) {
        let button = statusItem?.button ?? sender
        guard let window = button.window, let menu = statusMenu else { return }
        let onScreen = window.convertToScreen(button.convert(button.bounds, to: nil))
        guard let screen = window.screen else { return }
        menu.update()
        let display = MenuPlacement.Display(
            frame: MenuPlacement.Rect(x: Double(screen.frame.minX), y: Double(screen.frame.minY),
                                      width: Double(screen.frame.width), height: Double(screen.frame.height)),
            visible: MenuPlacement.Rect(x: Double(screen.visibleFrame.minX), y: Double(screen.visibleFrame.minY),
                                        width: Double(screen.visibleFrame.width), height: Double(screen.visibleFrame.height)))
        let buttonRect = MenuPlacement.Rect(x: Double(onScreen.minX), y: Double(onScreen.minY),
                                            width: Double(onScreen.width), height: Double(onScreen.height))
        let menuSize = MenuPlacement.Size(width: Double(menu.size.width), height: Double(menu.size.height))
        let topLeft = MenuPlacement.statusMenuTopLeft(button: buttonRect, menu: menuSize, display: display)
        button.isHighlighted = true
        menu.popUp(positioning: nil,
                   at: NSPoint(x: CGFloat(topLeft.x), y: CGFloat(topLeft.y)),
                   in: nil)
        button.isHighlighted = false
    }

    private func submenu(_ menu: NSMenu, titled title: String, tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        item.tag = tag
        return item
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
        guard let name = sender.representedObject as? String else { return }
        setCharacter(named: name)
    }

    private func setCharacter(named name: String) {
        guard name != Character.saved else { return }
        Character.saved = name
        Character.apply()
        // The sprite holds a CGImage per expression, and the chat page holds the
        // paths in CSS variables. Both are now stale, and neither notices on its
        // own — the expression did not change, only the art behind it.
        sprite?.refresh()
        chat?.setCharacter(name)
        // Her settings travel with her art: backend, model and prompt are a
        // character's now (empty ones are "no opinion" — nothing moves).
        applyCharacterSettings(Character.current)
        // Her voice belongs to the character, so a reply already in the air is
        // the previous one still talking. Cut it rather than let the sentence
        // finish in a voice that has just left.
        voice.stopSpeaking()
        bubble.hide()
    }

    /// A character's backend, model and prompt — the half of her that is not
    /// art. Applied on switch and on a Character Settings save. Backend goes
    /// through the same path the menu uses; model and prompt fold into the
    /// page's own config keys, and the direct backend's server-side model moves
    /// with them.
    private func applyCharacterSettings(_ entry: Character.Entry?) {
        guard let entry else { return }
        if !entry.backend.isEmpty, entry.backend != Backend.saved {
            Backend.select(entry.backend, proxy: proxy) { _, _ in }
        }
        if !entry.model.isEmpty || !entry.prompt.isEmpty {
            chat?.applyCharacterSettings(model: entry.model, prompt: entry.prompt)
        }
        if !entry.model.isEmpty, Backend.saved == "direct" {
            DirectProvider.savedModel = entry.model
            DirectProvider.push(proxy: proxy)
        }
    }

    // MARK: - The feature windows

    @objc private func menuCharacterSettings() {
        if characterWindow == nil {
            characterWindow = CharacterWindowController(voice: voice) { [weak self] action in
                self?.performCharacterAction(action)
            }
        }
        characterWindow?.showWindow(nil)
    }

    /// One closure the Character Settings window reports through: the things it
    /// asks for — build, import, export, remove, switch — already live on this
    /// menu's selectors, so the window is a second front onto them, not a
    /// second implementation.
    private func performCharacterAction(_ action: CharacterWindowController.Action) {
        switch action {
        case .new: menuAddCharacter()
        case .importFolder: menuImportCharacter()
        case .export(let name): exportCharacter(named: name)
        case .remove(let name): removeCharacter(named: name)
        case .select(let name): setCharacter(named: name)
        case .changed:
            // The saved character's settings are re-read at next switch/load;
            // the one on screen gets them now.
            if characterWindow != nil { applyCharacterSettings(Character.current) }
        }
    }

    @objc private func menuMemory() {
        guard let memory else {
            let alert = NSAlert()
            alert.messageText = "Vera's memory is unavailable"
            alert.informativeText = "The native memory database could not be opened. Chat is still available; check the application's log for the SQLite error."
            alert.runModal()
            return
        }
        if memoryWindow == nil { memoryWindow = MemoryWindowController(memory: memory) }
        memoryWindow?.showWindow(nil)
    }

    @objc private func menuGeneration() {
        guard let generation else {
            let alert = NSAlert()
            alert.messageText = "Image generation is unavailable"
            alert.informativeText = "The native generation ledger could not be opened. Chat is still available; check the application log for the storage error."
            alert.runModal()
            return
        }
        memory?.allowsImageProposals = generation.proactiveEnabled
        if generationWindow == nil {
            generationWindow = GenerationWindow(controller: generation)
        }
        generationWindow?.show()
    }

    @objc private func menuFeatures() {
        if featuresWindow == nil { featuresWindow = FeaturesWindowController() }
        featuresWindow?.showWindow(nil)
    }

    @objc private func menuSchedule() {
        if scheduleWindow == nil {
            scheduleWindow = ScheduleWindowController(scheduler: scheduler)
        }
        scheduleWindow?.showWindow(nil)
    }

    // MARK: - Model presets

    @objc private func menuSetModelPreset(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              name != DirectProvider.savedPreset else { return }
        DirectProvider.savedPreset = name
        DirectProvider.push(proxy: proxy)
    }

    /// The one-text-field alert every preset verb shares.
    private func askPresetName(_ title: String, placeholder: String,
                               then done: (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { done(name) }
    }

    @objc private func menuAddModelPreset() {
        askPresetName("Name this preset", placeholder: "e.g. Grok fast") { name in
            guard DirectProvider.addPreset(named: name) else { return }
            DirectProvider.push(proxy: self.proxy)
        }
    }

    @objc private func menuDuplicateModelPreset() {
        let name = DirectProvider.savedPreset
        guard !name.isEmpty else { return }
        askPresetName("Duplicate \"\(name)\" as", placeholder: "New preset name") { other in
            _ = DirectProvider.duplicatePreset(name, as: other)
        }
    }

    @objc private func menuRenameModelPreset() {
        let name = DirectProvider.savedPreset
        guard !name.isEmpty else { return }
        askPresetName("Rename \"\(name)\" to", placeholder: "New name") { other in
            _ = DirectProvider.renamePreset(name, to: other)
        }
    }

    @objc private func menuDeleteModelPreset() {
        let name = DirectProvider.savedPreset
        guard !name.isEmpty else { return }
        let confirm = NSAlert()
        confirm.messageText = "Delete preset \"\(name)\"?"
        confirm.informativeText = "Its base URL and model go with it; the provider's key stays."
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: "Delete")
        confirm.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        DirectProvider.deletePreset(name)
        DirectProvider.push(proxy: proxy)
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

    @objc private func menuEditVeraPrompt() { editGardenPrompt(.vera) }
    @objc private func menuEditMiaPrompt() { editGardenPrompt(.mia) }

    private func editGardenPrompt(_ character: GardenRoster.Character) {
        let alert = NSAlert()
        alert.messageText = "\(character.menuTitle) Prompt"
        alert.informativeText = "Saved for \(character.menuTitle) and sent with the next chat."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
        field.stringValue = GardenPrompts.load(character)
        alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        GardenPrompts.save(field.stringValue, for: character)
        if GardenRoster.restore().character == character {
            veraCityApplyGardenPrompt(GardenPrompts.load(character))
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

    @objc private func menuStartConversation() {
        // beginConversation silently no-ops while voice is off. Starting a
        // conversation is a voice feature, so turn listening on for the user
        // rather than make the menu item a dead click.
        if !voice.enabled { voice.enabled = true }
        voice.beginConversation()
    }

    @objc private func menuEndConversation() {
        voice.endConversation()
        voice.speak("Conversation ended.", force: true)
    }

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

    /// Open the Stations & Podcasts window. Playback is handed back through
    /// `playStations` so the list behind "next station" stays the one that
    /// started it.
    @objc private func menuStations() {
        if stationsController == nil {
            stationsController = StationsWindowController(radio: radio) { [weak self] station in
                self?.playStations([station], at: 0)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        stationsController?.showWindow(nil)
    }

    // MARK: - Spoken commands

    /// Execute a voice command matched by `VoiceCommands.match` — the spoken
    /// equivalent of clicking the menu item. Each case calls the same code path
    /// the menu does, so there is one source of truth per action.
    private func executeVoiceCommand(_ cmd: VoiceCommand) {
        // Any command that means "stop" also cancels what an earlier command
        // still has in flight. Without this, "define ephemeral" followed by
        // "be quiet" still reads the definition out, and "stop the radio"
        // during a station search still starts a station a moment later.
        if cmd.isStop { interruptEpoch &+= 1 }
        let mark = interruptEpoch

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
            // Not just the synthesiser: the reply still streaming, the book
            // and a ringing alarm all count as her talking. `hush` releases
            // the duck itself, so no `endDuck()` here.
            hush()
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
        // --- Conversation mode (follow-up session) ---
        // Opened in one of two ways — a menu item, or these spoken phrases
        // (matched with the wake word still on the sentence). Once open, she
        // listens without a wake word until "goodbye", an idle timeout, or an
        // explicit stop. The carried topic is unused: it is dropped so the
        // session opens silently, ready for the speaker's first real turn.
        case .startConversation:
            voice.beginConversation()
            veraCity?.playEmote("bow")
            endDuck()
        case .endConversation:
            // No endDuck() here: the spoken confirmation ends in onDoneSpeaking,
            // which is what resumes the music — resuming it here would talk
            // over her own "Conversation ended."
            voice.endConversation()
            voice.speak("Conversation ended.", force: true)
        // --- Reader (audiobook mode) ---
        // Reader cases deliberately do NOT endDuck(): music resuming over the
        // narration would be worse than staying paused while she reads.
        // Every one of these is the user's own word on the reading, so it
        // overrides the pause the wake word took — nothing auto-resumes after.
        case .readFile(let name):
            pausedReadingOnWake = false
            // Interrupt any current TTS reply so she doesn't talk over the reading.
            voice.stopSpeaking()
            ensureReader().read(name)
        case .pauseReading:
            pausedReadingOnWake = false
            reader?.pause()
        case .resumeReading:
            pausedReadingOnWake = false
            reader?.resume()
        case .backUp:
            pausedReadingOnWake = false
            reader?.backUp()
        case .skipAhead:
            pausedReadingOnWake = false
            reader?.skipAhead()
        case .bookmark:
            reader?.bookmark()
            // Spoken, not silent: without a word back there is no way to tell
            // a saved place from a command she never heard. The reply also
            // carries the resume — onDoneSpeaking picks the reading back up.
            voice.speak("Bookmarked.", force: true)
        case .stopReading:
            pausedReadingOnWake = false
            reader?.stop()
        // --- Media control (music/podcasts) ---
        case .pauseMedia:
            // Her own stream is "the music" whenever it is on — a media key
            // would pause Music or Spotify and leave the radio playing. Test
            // `current`, not `isPlaying`: the wake-word duck clears the latter.
            //
            // A podcast pauses and keeps its place; a live stream stops, since
            // there is no place in a live stream to come back to.
            if radio.current?.kind == .podcast {
                radio.userPause()
                voice.speak("Paused.", force: true)
            } else if radio.current != nil {
                radio.stop()
                voice.speak("Radio stopped.", force: true)
            } else if SpotifyController.Output.saved == .vera,
                      let player = spotifyPlayer, player.hasPlaybackControl {
                // Deliberate pause clears a pending wake resume. No second
                // pause toggle is sent when the wake word already paused it.
                player.userPause()
                voice.speak("Spotify paused.", force: true)
            } else {
                // Then whatever she started on Spotify — that plays on the
                // account's active device, which may well be a phone the
                // media key cannot reach. No-op unless she started it, and
                // the key is still the answer when it was not.
                spotify.pause { [weak self] stopped in
                    guard !stopped else { return }
                    self?.media.userPause()
                }
            }
        case .resumeMedia:
            if SpotifyController.Output.saved == .vera,
               let player = spotifyPlayer, player.hasPlaybackControl {
                endDuck(spotify: false)   // other media only; no double SDK resume
                player.userResume()
                return
            }
            // Release the wake duck first: this command speaks no reply, so
            // nothing else would, and the music paused on wake would stay
            // paused. Her own resume is a no-op inside it while userPaused
            // is still set, which is why it runs before the line below.
            endDuck()
            // Her own paused episode wins over the media key, which would
            // resume Spotify and leave the episode sitting where it stopped.
            // No spoken confirmation: the episode itself is the confirmation,
            // and a reply here would talk over the first seconds of it.
            if !radio.userResume() { media.userResume() }
        case .nextTrack:
            if SpotifyController.Output.saved == .vera,
               let player = spotifyPlayer, player.hasPlaybackControl {
                endDuck(spotify: false)
                player.next()   // the SDK queue skips, then resumes if needed
                return
            }
            endDuck()
            if SpotifyController.isAuthorized {
                spotify.nextTrack { [weak self] ok in
                    if !ok { self?.media.nextTrack() }
                }
            } else {
                media.nextTrack()
            }
        case .previousTrack:
            if SpotifyController.Output.saved == .vera,
               let player = spotifyPlayer, player.hasPlaybackControl {
                endDuck(spotify: false)
                player.previous()
                return
            }
            endDuck()
            if SpotifyController.isAuthorized {
                spotify.previousTrack { [weak self] ok in
                    if !ok { self?.media.previousTrack() }
                }
            } else {
                media.previousTrack()
            }
        case .whatPlaying:
            if SpotifyController.Output.saved == .vera,
               let track = spotifyPlayer?.displayTrack {
                voice.speak("This is \(track).", force: true)
                break
            }
            if SpotifyController.isAuthorized {
                spotify.currentlyPlaying { [weak self] track in
                    guard let self, self.stillWanted(mark) else { return }
                    if let track {
                        self.voice.speak("This is \(track).", force: true)
                    } else {
                        let name = self.media.currentTrack() ?? "Nothing"
                        self.voice.speak(name == "Nothing" ? "Nothing is playing." : "This is \(name).",
                                         force: true)
                    }
                }
                break
            }
            let name = media.currentTrack() ?? "Nothing"
            voice.speak(name == "Nothing" ? "Nothing is playing." : "This is \(name).",
                        force: true)
        // --- Image generation ---
        case .generateImage(let prompt):
            endDuck()
            if let generation { generation.generateExplicit(prompt) }
            else { voice.speak("Image generation is not available.", force: true) }
        case .generatePendingImage:
            endDuck()
            if let generation { generation.acceptPendingOffer() }
            else { voice.speak("Image generation is not available.", force: true) }
        // --- Spotify ---
        case .setSpotifyVolume(let percent):
            guard SpotifyController.Output.saved == .vera,
                  let player = spotifyPlayer, player.deviceID != nil else {
                voice.speak("Spotify volume control needs Vera's in-app player to be connected.",
                            force: true)
                return
            }
            endDuck()
            let actual = player.setVolume(percent: percent)
            voice.speak("Spotify volume \(actual) percent.", force: true)
        case .playSpotify(let query):
            // Release the duck: the Web API play starts audio on the user's
            // active Spotify device, and a pending auto-resume would toggle
            // the media key on top of it and pause what she just started.
            endDuck(spotify: SpotifyController.Output.saved != .vera)
            let deviceID = SpotifyController.Output.saved == .vera ? spotifyPlayer?.deviceID : nil
            spotify.play(query, deviceID: deviceID) { [weak self] result in
                guard let self, self.stillWanted(mark) else { return }
                switch result {
                case .started(let hit):
                    self.announceSpotify(hit)
                case .suggest(let name, let uri, let context, let playlist, let kind):
                    let prompt: String
                    switch kind {
                    case .playlist: prompt = "Did you mean the playlist \(name)?"
                    case .album: prompt = "Did you mean the album \(name)?"
                    case .artist: prompt = "Did you mean the artist \(name)?"
                    case .track: prompt = "Did you mean \(name)?"
                    }
                    self.ask(prompt, .spotify(name: name, track: uri,
                                             context: context, playlist: playlist))
                case .failed(let failure):
                    self.speakSpotifyFailure(failure, query: query)
                }
            }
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
            // so "next station" has somewhere to go from here too. His
            // substring hit plays; a sound-alike asks first.
            if let hit = radio.bestFavorite(genre) {
                let favs = favoriteStations
                let at = favs.firstIndex { $0.url == hit.station.url } ?? 0
                if hit.score >= 0.86 {
                    playStations(favs, at: at)
                } else {
                    ask("Did you mean \(hit.station.name)?", .command(.playRadio(hit.station.name)))
                }
                return
            }
            // Otherwise search radio-browser by tag, take the first result.
            // No tag hits: try it as a station name instead ("plaza one" is a
            // station, not a genre), and only then give up.
            radio.searchByTag(tag: genre) { [weak self] stations in
                guard let self, self.stillWanted(mark) else { return }
                if !stations.isEmpty {
                    self.playStations(stations, at: 0)
                    return
                }
                self.radio.searchByName(name: genre) { [weak self] named in
                    guard let self, self.stillWanted(mark) else { return }
                    guard !named.isEmpty else {
                        self.voice.speak("No stations found for \(genre).", force: true)
                        return
                    }
                    if let offer = RadioController.confirmable(named, matching: genre) {
                        self.ask("Did you mean \(offer.name)?", .command(.playRadio(offer.name)))
                        return
                    }
                    self.playStations(named, at: 0)
                }
            }
        case .stopRadio:
            radio.stop()
            voice.speak("Radio stopped.", force: true)
        // --- Podcast episodes ---
        case .nextEpisode, .previousEpisode:
            guard radio.current?.kind == .podcast else {
                voice.speak("No podcast is playing.", force: true)
                return
            }
            // Newest first, so "next" walks back through the archive and runs
            // out at the oldest; "previous" runs out at the newest.
            let moved = cmd == .nextEpisode ? radio.nextEpisode() : radio.previousEpisode()
            if !moved {
                voice.speak(cmd == .nextEpisode ? "That's the oldest episode I have."
                                                : "That's the newest episode.",
                            force: true)
            }
        case .playEpisode(let number):
            guard let station = radio.current, station.kind == .podcast else {
                voice.speak("Play a podcast first, then ask for an episode.", force: true)
                return
            }
            // Spoken numbers count from one; the list counts from zero.
            let index = number - 1
            if radio.playEpisode(at: index) { return }
            // The whole feed is already loaded, so a miss means there is no
            // such episode — say the count rather than quietly playing the
            // oldest one instead.
            if !radio.episodes.isEmpty {
                voice.speak("\(station.name) only has \(radio.episodes.count) episodes.",
                            force: true)
                return
            }
            radio.play(station: station, episode: index)
        case .whatEpisode:
            guard let episode = radio.currentEpisode else {
                voice.speak("No podcast is playing.", force: true)
                return
            }
            voice.speak("Episode \(radio.episodeIndex + 1), \(episode.title).", force: true)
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
        // --- Scheduler ---
        case .setAlarm(let when):
            schedule(when, action: .alarm)
            endDuck()
        case .setReminder(let when, let what):
            schedule(when, action: .say(what))
            endDuck()
        case .setBriefing(let when):
            schedule(when, action: .ask(Scheduler.briefingPrompt))
            endDuck()
        case .cancelAlarms:
            // A ringing alarm is what "stop" means while it is ringing; the
            // pending list only comes into it once the room is quiet.
            if scheduler.isRinging {
                scheduler.stopRinging()
            } else {
                scheduler.cancelAll()
                voice.speak("Cancelled.", force: true)
            }
            endDuck()
        case .listAlarms:
            voice.speak(scheduler.summary(), force: true)
        // --- Focus ---
        // Music and radio come back. The audiobook stays paused: a focus
        // session is her going quiet, not her narrating over it. The wake
        // word's duck must not outlive the sentence that started the session.
        case .startFocus(let seconds, let activity):
            focus.start(seconds: seconds, activity: activity)
            sprite?.beginFocus()
            disarmFidget()
            voice.speak("Nice. Let's do it.", force: true)
            unduckForFocus()
        case .stopFocus:
            if focus.isActive {
                focus.cancel()
                sprite?.endFocus()
                voice.speak("Okay. We'll stop.", force: true)
            } else {
                voice.speak("You're not in a focus session.", force: true)
            }
            unduckForFocus()
        case .pauseFocus:
            if focus.pause() {
                sprite?.pauseFocusAnimation()
                voice.speak("Paused.", force: true)
            } else if focus.isActive {
                voice.speak("It's already paused.", force: true)
            } else {
                voice.speak("You're not in a focus session.", force: true)
            }
            unduckForFocus()
        case .resumeFocus:
            if focus.resume() {
                sprite?.resumeFocusAnimation()
                voice.speak("Back to it.", force: true)
            } else if focus.isActive {
                voice.speak("You're already in it.", force: true)
            } else {
                voice.speak("You're not in a focus session.", force: true)
            }
            unduckForFocus()
        case .focusLeft:
            voice.speak(focus.statusLine(), force: true)
            unduckForFocus()
        // --- Dictionary ---
        case .define(let word):
            Define.look(up: word) { [weak self] definition in
                guard let self, self.stillWanted(mark) else { return }
                guard let definition else {
                    // No entry, or no network. The AI knows more words than the
                    // dictionary does, so the question goes on to it rather than
                    // dead-ending in an apology.
                    self.chat?.wake()
                    self.chat?.send("What does \(word) mean?")
                    return
                }
                self.voice.speak(definition, force: true)
            }
        // --- Quotes ---
        case .inspireMe:
            Quotes.kanye { [weak self] quote in
                // No AI fallback here, unlike a definition: a model asked for
                // a Kanye line will happily invent one, and an invented quote
                // attributed to a real person is worse than a miss.
                guard let self, self.stillWanted(mark) else { return }
                self.voice.speak(quote ?? "Kanye isn't answering. Try again in a moment.",
                                 force: true)
            }
        case .relaxMe:
            Quotes.zen { [weak self] quote in
                guard let self, self.stillWanted(mark) else { return }
                self.voice.speak(quote ?? "The quote service isn't answering. Try again in a moment.",
                                 force: true)
            }
        // --- Answered on this machine ---
        case .answer(let text):
            // Already worked out by `Calc` while the phrase was being matched
            // — nothing was asked of anyone, so there is nothing to wait for.
            voice.speak(text, force: true)
        // --- Wikipedia ---
        case .lookUp(let subject):
            Wiki.look(up: subject) { [weak self] summary in
                guard let self, self.stillWanted(mark) else { return }
                guard let summary else {
                    // No article, or an ambiguous one. The AI knows about more
                    // things than an encyclopedia has articles, so the question
                    // goes on to it rather than dead-ending in an apology —
                    // the same bargain a missed definition makes.
                    self.chat?.wake()
                    self.chat?.send("Who or what is \(subject)?")
                    return
                }
                self.voice.speak(summary, force: true)
            }
        case .onThisDay:
            Wiki.onThisDay { [weak self] event in
                guard let self, self.stillWanted(mark) else { return }
                // No AI fallback, for the reason the Kanye line has none: a
                // model asked what happened on a date will answer confidently
                // whether or not anything did.
                self.voice.speak(event ?? "Wikipedia isn't answering. Try again in a moment.",
                                 force: true)
            }
        // --- Weather ---
        case .weather(let named):
            guard !named.isEmpty || !Weather.city.isEmpty else {
                voice.speak("Where are you? Say 'what's the weather in Portland' once "
                            + "and I'll remember it.", force: true)
                return
            }
            Weather.report(for: named) { [weak self] report in
                guard let self, self.stillWanted(mark) else { return }
                self.voice.speak(report ?? "I couldn't get the forecast. Check the place name, "
                                 + "or try again in a moment.", force: true)
            }
        }
    }

    /// What a scheduled briefing asks — lives on Scheduler, whose window adds
    /// the same preset by the same words.
    /// Parse a spoken time phrase and add the entry, or say it wasn't
    /// understood — a silent failure here means an alarm that never rings.
    private func schedule(_ when: String, action: Scheduler.Action) {
        guard let (fire, daily) = ScheduleTime.parse(when) else {
            voice.speak("I didn't catch when. Try 'set an alarm for 7 a.m.' or 'in ten minutes'.",
                        force: true)
            return
        }
        scheduler.add(fire: fire, repeats: daily ? .daily : .once, action: action)
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        let day = Calendar.current.isDateInToday(fire) ? ""
            : Calendar.current.isDateInTomorrow(fire) ? " tomorrow"
            : " on " + DateFormatter.localizedString(from: fire, dateStyle: .medium, timeStyle: .none)
        voice.speak("Set for \(f.string(from: fire))\(daily ? ", every day" : day).", force: true)
    }

    /// Saved stations as `Station`s. Favorites keep only a name and a URL —
    /// the directory's tags and country are not worth persisting.
    private var favoriteStations: [RadioController.Station] { radio.favorites() }

    /// The one way playback starts, so the playlist behind "next station" is
    /// always the list that started it — a search or the favorites. Setting
    /// `current` without `radioResults` is what used to dead-end cycling.
    ///
    /// She speaks when audio actually starts (`onStationStarted`), not here:
    /// the controller may have to open a playlist and skip dead stations.
    private func playStations(_ stations: [RadioController.Station], at index: Int) {
        guard stations.indices.contains(index) else { return }
        radioResults = stations
        radioIndex = index
        radio.playAttempt(stations, from: index)
    }

    /// Remember a yes/no question. The wake word already ducked playback;
    /// the spoken question unducks itself when it finishes.
    private func ask(_ prompt: String, _ pending: Awaiting) {
        awaiting = pending
        awaitingUntil = Date().addingTimeInterval(25)
        voice.speak(prompt, force: true)
    }

    private func runAwaiting(_ pending: Awaiting) {
        switch pending {
        case .command(let command):
            executeVoiceCommand(command)
        case .spotify(let name, let track, let context, let playlist):
            let deviceID = SpotifyController.Output.saved == .vera ? spotifyPlayer?.deviceID : nil
            spotify.playConfirmed(name: name, trackURI: track, context: context,
                                  playlist: playlist, deviceID: deviceID) { [weak self] result in
                guard let self else { return }
                switch result {
                case .started(let hit):
                    self.announceSpotify(hit)
                case .suggest:
                    break
                case .failed(let failure):
                    self.speakSpotifyFailure(failure, query: nil)
                }
            }
        }
    }

    private func announceSpotify(_ hit: SpotifyController.Result) {
        if SpotifyController.Output.saved == .vera {
            spotifyPlayer?.notePlaybackStarted(track: hit.name)
        }
        let suffix = SpotifyController.Output.saved == .vera ? "in Vera" : "on Spotify"
        voice.speak("Playing \(hit.name) \(suffix).", force: true)
    }

    private func speakSpotifyFailure(_ failure: SpotifyController.Failure, query: String?) {
        switch failure {
        case .notConfigured:
            voice.speak("Spotify isn't set up yet. Use Spotify Login "
                        + "from the menu bar, under Agent.", force: true)
        case .notAuthorized:
            voice.speak("Spotify needs you to log in first. "
                        + "Use Spotify Login from the menu bar.", force: true)
        case .playerNotReady:
            voice.speak("Vera's Spotify player isn't ready. Choose Vera under "
                        + "Spotify Output, connect and enable audio, then try again.",
                        force: true)
        case .noActiveDevice:
            voice.speak("Spotify isn't running. Open it on your phone "
                        + "or computer, start any track, then try again.",
                        force: true)
        case .noMatch:
            if let query {
                voice.speak("I couldn't find \(query) on Spotify.", force: true)
            } else {
                voice.speak("I couldn't find that on Spotify.", force: true)
            }
        case .network:
            voice.speak("Spotify didn't answer. Check the connection.", force: true)
        case .premiumRequired:
            voice.speak("Spotify playback needs a Premium account.", force: true)
        }
    }

    /// The one place a Reader is made, so its speech always gates the mic —
    /// without this the open microphone transcribes the book being read aloud.
    private func ensureReader() -> Reader {
        if let reader { return reader }
        let r = Reader()
        r.onSpeaking = { [weak self] on in
            self?.voice.externallySpeaking = on
            if on {
                self?.sprite?.cancelFidget()
                self?.disarmFidget()
            } else {
                self?.armFidget()
            }
        }
        reader = r
        return r
    }

    /// Release the wake-word duck for commands that produce no spoken reply.
    /// Those never reach `onDoneSpeaking`, so without this the music paused on
    /// wake would stay paused forever. Both resumes are wasPaused-guarded
    /// no-ops when nothing was ducked.
    private func endDuck(spotify: Bool = true) {
        media.resume()
        if spotify { spotifyPlayer?.unduck() }
        radio.resume()
        resumeWakePausedReading()
    }

    /// How long she stands before a fidget. `fidget.gap.min` and
    /// `fidget.gap.max` in the defaults database override these, in seconds.
    private var fidgetGapMin: Double {
        let saved = UserDefaults.standard.double(forKey: "fidget.gap.min")
        return saved > 0 ? saved : IdleFidgets.defaultGapMin
    }
    private var fidgetGapMax: Double {
        let saved = UserDefaults.standard.double(forKey: "fidget.gap.max")
        return saved > 0 ? saved : IdleFidgets.defaultGapMax
    }
    private var fidgetTimer: Timer?
    private var lastFidget: String?

    private var allowsFidget: Bool {
        if Sprite.reduceMotion { return false }
        guard let sprite, sprite.isVisible, !sprite.isFocusing, !sprite.isFidgeting else { return false }
        if sprite.currentExpression != "neutral" { return false }
        if voice.isOccupied || voice.externallySpeaking { return false }
        if reader?.isReading == true { return false }
        return true
    }

    /// Wait, then play one clip if she is still just standing there.
    private func armFidget() {
        disarmFidget()
        guard allowsFidget else { return }
        let wait = IdleFidgets.delay(min: fidgetGapMin, max: fidgetGapMax,
                                     unit: Double.random(in: 0...1))
        fidgetTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            self?.playIdleFidget()
        }
    }

    private func disarmFidget() {
        fidgetTimer?.invalidate()
        fidgetTimer = nil
    }

    private func playIdleFidget() {
        fidgetTimer = nil
        guard allowsFidget, let artwork = Sprite.directory else {
            // She was busy when the timer fired. Look again shortly, unless a
            // clip is already on screen — that one reschedules when it ends.
            guard sprite?.isFidgeting != true else { return }
            fidgetTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                self?.playIdleFidget()
            }
            return
        }
        // Only on the rest cell. Cutting in mid weight-shift, then restarting
        // the strip at time zero, is what made that loop look broken.
        if sprite?.isIdleResting() != true {
            let wait = max(0.05, sprite?.timeUntilIdleRest() ?? 0.25)
            fidgetTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
                self?.playIdleFidget()
            }
            return
        }
        let ready = IdleFidgets.load(artwork: artwork)
        guard let name = IdleFidgets.pick(from: ready.map(\.name), avoiding: lastFidget,
                                          random: { Int.random(in: 0..<$0) }),
              let clip = ready.first(where: { $0.name == name }) else { return }
        lastFidget = name
        sprite?.playFidget(urls: clip.urls, fps: clip.fps)
    }

    /// Music and radio only. A focus session does not pick the book back up.
    private func unduckForFocus() {
        media.resume()
        radio.resume()
        pausedReadingOnWake = false
    }

    /// Stop everything she is doing out loud, at once.
    ///
    /// One function, because "stop" has to mean whichever of them is running,
    /// and the user does not know which that is: the spoken reply, the reply
    /// still arriving over the network behind it, the book, the alarm bell.
    /// Silencing only the synthesiser was the old behaviour and it barely
    /// interrupted anything — the stream finished regardless and was read out
    /// a second later, over the silence that had just been asked for.
    ///
    /// Reached three ways: "stop talking", a click on the sprite while she is
    /// speaking, and ⌥Escape from anywhere.
    private func hush() {
        interruptEpoch &+= 1
        voice.stopSpeaking()
        chat?.stopStream()
        scheduler.stopRinging()
        // The book pauses rather than stops — "be quiet" is not "forget my
        // place". Clearing the wake flag first is what stops the duck release
        // below picking it straight back up, which is what used to happen.
        pausedReadingOnWake = false
        reader?.pause()
        // Music was never hers to interrupt; whatever the wake word ducked
        // comes back. Both are no-ops when nothing was ducked.
        media.resume()
        radio.resume()
    }

    /// Whether a command that started when `mark` was taken is still wanted.
    /// Every lookup here answers over the network, and the answer must not
    /// arrive after a stop and speak anyway.
    private func stillWanted(_ mark: Int) -> Bool { interruptEpoch == mark }

    /// Pick the book back up after a wake word that didn't turn out to be
    /// about the book. No-op unless the wake word is what paused it.
    private func resumeWakePausedReading() {
        guard pausedReadingOnWake else { return }
        pausedReadingOnWake = false
        reader?.resume()
    }

    /// The menu's half of ⌥Escape. Always enabled: working out whether there
    /// is anything to stop is what the button is for.
    @objc private func menuHush() { hush() }

    @objc private func menuHelp() {
        let window = help ?? HelpWindow()
        help = window
        window.showWindow(nil)   // activates and orders front regardless
    }

    @objc private func menuEndpoints() {
        let panel = endpoints ?? EndpointsController(voice: voice) { [weak self] in
            // Same push the setup pane makes: serve.py owns the live value once
            // it is running, so a model changed here has to be told to it.
            DirectProvider.push(proxy: self?.proxy)
        }
        endpoints = panel
        panel.showWindow(nil)
    }

    @objc private func menuVoiceSettings() {
        let panel = voiceSettings ?? VoiceSettingsController(voice: voice)
        voiceSettings = panel
        panel.showWindow(nil)
    }

    /// The model pane on its own — not the whole wizard, which somebody who has
    /// already picked a character does not need to walk through again.
    @objc private func menuCheckForUpdates() {
        Updater.shared.checkForUpdates()
    }

    @objc private func menuSetUpModel() {
        showOnboarding(page: .model, firstRun: false)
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
    /// The roster, plus the ways in and out of it. Rebuilt on every open rather
    /// than ticked, because adding or removing a character changes the rows and
    /// not just the checkmark.
    private func characterMenu() -> NSMenu {
        let menu = NSMenu()
        for entry in Character.all {
            let item = NSMenuItem(title: entry.label, action: #selector(menuSetCharacter),
                                  keyEquivalent: "")
            item.representedObject = entry.name
            item.state = entry.name == Character.saved ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Character Settings…",
                     action: #selector(menuCharacterSettings), keyEquivalent: "")
        menu.addItem(withTitle: "New Character from Image…",
                     action: #selector(menuAddCharacter), keyEquivalent: "")
        menu.addItem(withTitle: "Import Character Folder…",
                     action: #selector(menuImportCharacter), keyEquivalent: "")

        // Export and remove only apply to what the user added; the bundled four
        // live inside the app and are not theirs to delete.
        if let current = Character.current, current.removable {
            menu.addItem(withTitle: "Export \"\(current.label)\"…",
                         action: #selector(menuExportCharacter), keyEquivalent: "")
            menu.addItem(withTitle: "Remove \"\(current.label)\"…",
                         action: #selector(menuRemoveCharacter), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Reveal Characters Folder",
                     action: #selector(menuRevealCharacters), keyEquivalent: "")

        for entry in menu.items where entry.action != nil { entry.target = self }
        return menu
    }

    @objc private func menuSpotifyOutput(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let output = SpotifyController.Output(rawValue: raw) else { return }
        SpotifyController.Output.saved = output
        switch output {
        case .activeDevice:
            spotifyPlayer?.stop()
        case .vera:
            startSpotifyPlayer()
            if !SpotifyController.isAuthorized { menuSpotifyLogin() }
        }
    }

    /// Build the player only on explicit selection. State is visible in its
    /// window and in chat; no silent fallback to a remote device is allowed.
    private func startSpotifyPlayer() {
        guard let proxy else { return }
        if spotifyPlayer == nil {
            let url = URL(string: "http://127.0.0.1:\(proxy.port)/spotify_player.html")!
            spotifyPlayer = SpotifyPlayerController(playerURL: url) { [weak self] done in
                guard let self else { done(nil); return }
                self.spotify.withToken(done)
            }
            spotifyPlayer?.onChange = { [weak self] state in
                guard let self else { return }
                switch state.status {
                case .ready:
                    self.chat?.system("◆ Vera Spotify player ready · \(state.detail)")
                case .failed:
                    self.chat?.system("◆ Spotify player error: \(state.detail)")
                default:
                    break
                }
            }
        }
        spotifyPlayer?.show()
    }

    /// Set up Spotify: enter the developer app's Client ID, then log in via
    /// the browser (PKCE OAuth). One field for the client ID — the secret is
    /// no longer needed with PKCE, which is why this is "Login" not "Keys".
    @objc private func menuSpotifyLogin() {
        let alert = NSAlert()
        alert.messageText = "Spotify Setup"
        alert.informativeText = """
            Spotify needs a free developer app for search and in-app playback: \
            developer.spotify.com/dashboard → Create app (any name). \
            Enable Web API and Web Playback SDK, and set the Redirect URI to \
            \(SpotifyController.redirectURI). \
            Paste the Client ID below, then click Login to authorize \
            with your Spotify account.

            This uses PKCE OAuth — no client secret needed. In-app playback \
            needs Premium and the new streaming permission, so reconnect once \
            if you logged in before this feature was added.
            """
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "Client ID"
        field.stringValue = SpotifyController.clientID ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Login")
        alert.addButton(withTitle: "Save Client ID")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()

        if response == .alertThirdButtonReturn { return }

        // Save the client ID regardless of which button was clicked.
        let clientID = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        SpotifyController.saveClientID(clientID)

        if response == .alertFirstButtonReturn {
            // "Login" — start the OAuth flow.
            if SpotifyController.isAuthorized {
                // Already logged in — confirm re-login.
                let confirm = NSAlert()
                confirm.messageText = "Already logged in"
                confirm.informativeText = """
                    You're already connected to Spotify. Reconnect to approve the \
                    streaming permission for Vera's player, or use a different account?
                    """
                confirm.addButton(withTitle: "Reconnect")
                confirm.addButton(withTitle: "Cancel")
                if confirm.runModal() != .alertFirstButtonReturn { return }
            }
            spotify.onLogin = { [weak self] success in
                guard let self else { return }
                self.spotify.onLogin = nil
                let result = NSAlert()
                result.messageText = success ? "Spotify connected" : "Login failed"
                if success, SpotifyController.Output.saved == .vera {
                    self.startSpotifyPlayer()
                }
                if !success {
                    result.informativeText = self.spotify.lastLoginError ?? """
                        Check your client ID and redirect URI \
                        in the Spotify developer dashboard, then try again.
                        """
                }
                result.addButton(withTitle: "OK")
                NSApp.activate(ignoringOtherApps: true)
                result.runModal()
            }
            spotify.startLogin()
        }
    }

    @objc private func menuAddCharacter() {
        let panel = NSOpenPanel()
        panel.message = "Choose one image of the character, on a plain backdrop "
            + "they are not wearing — magenta is usually safe."
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let image = panel.url else { return }

        let ask = NSAlert()
        ask.messageText = "What is their name?"
        ask.informativeText = "This is what appears in the menu."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = image.deletingPathExtension().lastPathComponent
        ask.accessoryView = field
        ask.addButton(withTitle: "Build")
        ask.addButton(withTitle: "Cancel")
        // Without this the text field is not first responder and the name has
        // to be clicked into before it can be typed.
        ask.window.initialFirstResponder = field
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue

        // A minute of registering frames with no indication is indistinguishable
        // from nothing happening, and the menu has already closed.
        let progress = NSAlert()
        progress.messageText = "Building \(name)…"
        progress.informativeText = "Keying the backdrop, registering eight expressions "
            + "and cropping the portrait sheet. This takes a minute."
        let spinner = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 240, height: 20))
        spinner.style = .bar
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)
        progress.accessoryView = spinner
        progress.addButton(withTitle: "Cancel")

        // Cancel used to only hide the sheet: the builder ran to the end and
        // adopted a character the user had just said no to. The two ways out
        // are told apart by what ends the modal — the button returns its own
        // code, the completion below ends it with `stopModal`.
        var cancelled = false
        let build = CharacterPipeline.build(image: image, name: name, glow: false) {
            [weak self] result in
            guard !cancelled else { return }
            NSApp.stopModal()
            switch result {
            case .success(let slug):
                self?.adoptCharacter(slug)
            case .failure(let error):
                self?.report(error)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        if progress.runModal() == .alertFirstButtonReturn {
            cancelled = true
            build.cancel()
        }
    }

    @objc private func menuImportCharacter() {
        let panel = NSOpenPanel()
        panel.message = "Choose a character folder — the one holding idle_strip.png."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            adoptCharacter(try CharacterPipeline.importPack(folder))
        } catch {
            report(error)
        }
    }

    @objc private func menuExportCharacter() {
        if let name = Character.current?.name { exportCharacter(named: name) }
    }

    private func exportCharacter(named name: String) {
        guard let current = Character.all.first(where: { $0.name == name }),
              current.removable else { return }
        let panel = NSOpenPanel()
        panel.message = "Where should \"\(current.label)\" be saved?"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            try CharacterPipeline.exportPack(current.name, to: folder)
            NSWorkspace.shared.activateFileViewerSelecting(
                [folder.appendingPathComponent(current.name)])
        } catch {
            report(error)
        }
    }

    @objc private func menuRemoveCharacter() {
        if let name = Character.current?.name { removeCharacter(named: name) }
    }

    private func removeCharacter(named name: String) {
        guard let current = Character.all.first(where: { $0.name == name }),
              current.removable else { return }
        let confirm = NSAlert()
        confirm.messageText = "Remove \"\(current.label)\"?"
        confirm.informativeText = "The artwork is deleted from your characters folder. "
            + "This cannot be undone."
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: "Remove")
        confirm.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        do {
            try CharacterPipeline.remove(current.name)
            Character.reload()
            // `saved` still names the folder that just went; `current` resolves
            // it against the roster and falls back, so applying it is enough.
            Character.saved = Character.current?.name ?? "hermes"
            Character.apply()
            sprite?.refresh()
            chat?.setCharacter(Character.saved)
        } catch {
            report(error)
        }
    }

    @objc private func menuRevealCharacters() {
        NSWorkspace.shared.activateFileViewerSelecting([Support.characters])
    }

    /// A character just arrived: pick it up, and switch to it — building one and
    /// then having to go and find it in the menu is a step nobody wants.
    private func adoptCharacter(_ slug: String) {
        Character.reload()
        Character.saved = slug
        Character.apply()
        sprite?.refresh()
        chat?.setCharacter(slug)
        voice.stopSpeaking()
        // serve.py builds the page's roster by scanning the same directory, so
        // the chat portrait only picks the new character up after a reload.
        chat?.reload()
    }

    private func report(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Hermes"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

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
        // Whichever of the two shapes the address in Endpoints answers — both,
        // if something on it answers both. The section only exists when there is
        // a server behind it, so a stale address quietly lists nothing.
        if !SpeechService.voices.isEmpty {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "Speech Server", action: nil, keyEquivalent: ""))
            for entry in SpeechService.voices {
                let item = NSMenuItem(title: entry.label, action: #selector(menuSetVoice),
                                      keyEquivalent: "")
                item.representedObject = Voice.kokoroPrefix + entry.id
                menu.addItem(item)
            }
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
                    alert.messageText = "Could not restart Vera Agent"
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
        alert.messageText = "Vera City could not start"
        alert.informativeText = message
        alert.runModal()
        NSApp.terminate(nil)
    }
}

extension AppDelegate: VeraCityHost {
    func veraCitySubmit(_ text: String) {
        veraCity?.appendUser(text)
        holdChatPose()
        if let pending = awaiting, Date() < awaitingUntil {
            if VoiceCommands.isYes(text) {
                awaiting = nil
                runAwaiting(pending)
                return
            }
            if VoiceCommands.isNo(text) {
                awaiting = nil
                voice.speak("Okay.", force: true)
                return
            }
            awaiting = nil
        }
        if let cmd = VoiceCommands.match(text, conversation: voice.conversationOpen) {
            if cmd != .generatePendingImage { generation?.noteNewUserTurn() }
            executeVoiceCommand(cmd)
            return
        }
        if let resolution = VoiceCommands.resolve(text) {
            switch resolution.decision {
            case .act:
                if resolution.command != .generatePendingImage { generation?.noteNewUserTurn() }
                executeVoiceCommand(resolution.command)
            case .confirm:
                ask(resolution.prompt, .command(resolution.command))
            }
            return
        }
        chat?.wake()
        generation?.noteNewUserTurn()
        chat?.send(text)
    }

    func veraCityMic() {
        if voice.enabled {
            voice.enabled = false
        } else {
            voice.enabled = true
        }
        veraCity?.appendSystem(voice.enabled ? "◆ Voice chat on" : "◆ Voice chat off")
    }

    func veraCityChip(_ name: String) {
        switch name {
        case "chat":
            showChat()
            holdChatPose()
            executeVoiceCommand(.startConversation(""))
        case "radio":
            executeVoiceCommand(.playRadio(""))
        case "focus":
            executeVoiceCommand(.startFocus(20 * 60, "focus"))
        case "roam":
            chatHoldUntil = .distantPast
            gardenListening = false
            MainActor.assumeIsolated {
                veraCity?.garden.requestRoam()
            }
            refreshGarden()
        default:
            break
        }
    }

    func veraCityNowPlayingPause() { executeVoiceCommand(.pauseMedia) }
    func veraCityNowPlayingStop() { executeVoiceCommand(.stopRadio) }
    func veraCityNowPlayingSkip() { executeVoiceCommand(.nextTrack) }
    func veraCityNowPlayingPrevious() { executeVoiceCommand(.previousTrack) }

    func veraCityNowPlayingPlayPause() {
        if radio.isPlaying {
            executeVoiceCommand(.pauseMedia)
            return
        }
        if radio.userPaused {
            executeVoiceCommand(.resumeMedia)
            return
        }
        if let player = spotifyPlayer, player.hasPlaybackControl {
            if player.isPlaying { player.userPause() } else { player.userResume() }
            return
        }
        if veraCityMusicSource() == .spotify {
            executeVoiceCommand(.resumeMedia)
            return
        }
        executeVoiceCommand(.playRadio(""))
    }

    func veraCitySetVolume(_ percent: Int) {
        let clamped = GardenMusicPanel.clampVolume(percent)
        UserDefaults.standard.set(clamped, forKey: GardenMusicPanel.volumeKey)
        radio.setVolume(Float(clamped) / 100)
        if SpotifyController.Output.saved == .vera {
            _ = spotifyPlayer?.setVolume(percent: clamped)
        }
    }

    func veraCityVolume() -> Int {
        if UserDefaults.standard.object(forKey: GardenMusicPanel.volumeKey) != nil {
            return GardenMusicPanel.clampVolume(UserDefaults.standard.integer(forKey: GardenMusicPanel.volumeKey))
        }
        return 80
    }

    func veraCityStations() -> [(id: String, name: String)] {
        radio.favorites().map { ($0.url.absoluteString, $0.name) }
    }

    func veraCityPlayStation(_ id: String) {
        guard let station = radio.favorites().first(where: { $0.url.absoluteString == id }) else { return }
        playStations([station], at: 0)
        veraCitySetMusicSource(.radio)
    }

    func veraCityMusicSource() -> GardenMusicPanel.Source {
        GardenMusicPanel.Source(rawValue: UserDefaults.standard.string(forKey: GardenMusicPanel.sourceKey) ?? "")
            ?? .radio
    }

    func veraCitySetMusicSource(_ source: GardenMusicPanel.Source) {
        UserDefaults.standard.set(source.rawValue, forKey: GardenMusicPanel.sourceKey)
        if source == .spotify {
            let status = SpotifyController.connectionStatus
            if status != "Spotify connected" {
                chat?.system("◆ \(status)")
                veraCity?.appendSystem("◆ \(status)")
            }
            if SpotifyController.Output.saved == .vera {
                spotifyPlayer?.show()
            }
        }
    }

    func veraCityMusicPlaying() -> Bool {
        radio.isPlaying || (spotifyPlayer?.isPlaying ?? false)
    }

    func veraCitySetBackend(_ id: String) {
        Backend.select(id, proxy: proxy) { [weak self] ok, changed in
            guard ok, changed else { return }
            self?.chat?.reload()
        }
    }

    func veraCityOpenSchedule() { menuSchedule() }
    func veraCityOpenMemory() { menuMemory() }
    func veraCityOpenModelSetup() { menuSetUpModel() }
    func veraCityOpenSettings() { menuFeatures() }
    func veraCityOpenStations() { menuStations() }
    func veraCitySetLighting(_ mode: GardenLighting.Mode) {
        veraCity?.setLighting(mode)
    }

    func veraCitySetEvenLight(_ on: Bool) {
        veraCity?.setEvenLight(on)
    }

    func veraCityPlayEmote(_ name: String) {
        veraCity?.playEmote(name)
    }

    func veraCityNowPlaying() -> (title: String, active: Bool) {
        if radio.isPlaying, let station = radio.current {
            if station.kind == .podcast, let episode = radio.currentEpisode {
                return (episode.title, true)
            }
            return (station.name, true)
        }
        if let player = spotifyPlayer, player.isPlaying {
            return (player.displayTrack ?? "Spotify", true)
        }
        return ("Nothing playing", false)
    }

    func veraCityFocusText() -> String? {
        guard focus.isActive else { return nil }
        return focus.statusLine()
    }

    func veraCityVoiceEnabled() -> Bool { voice.enabled }
    func veraCityBackendTitle() -> String { Backend.saved }

    func veraCityVoiceSnapshot() -> VeraCityVoiceSnapshot {
        VeraCityVoiceSnapshot(
            listenOn: voice.enabled,
            conversationOpen: voice.conversationOpen,
            speaking: voice.speaking,
            backgroundMode: voice.backgroundMode,
            voiceID: voice.voiceIdentifier,
            voiceName: currentVoiceName(),
            voices: voiceChoices(),
            inputID: voice.inputUID,
            inputs: deviceChoices(input: true),
            outputID: voice.outputUID,
            outputs: deviceChoices(input: false),
            speechFallback: voice.kokoroStatusLabel)
    }

    func veraCityRefreshSpeechHealth() {
        voice.refreshKokoroHealth()
    }

    func veraCityPrepareVoiceMenu() {
        Voicebox.refresh(voice.voiceboxURL)
        SpeechService.refreshVoices(voice.resolvedSpeechURL)
        voice.refreshKokoroHealth(force: true)
    }

    func veraCitySelectPersona(_ id: String) {
        let name = id == "mia" ? "mia" : "vera"
        if Character.saved != name {
            setCharacter(named: name)
        } else {
            applyCharacterSettings(Character.current)
        }
        syncDesktopPetCharacter()
        let gardenPrompt = GardenPrompts.load(GardenRoster.character(raw: name))
        if !gardenPrompt.isEmpty {
            chat?.applyCharacterSettings(model: Character.current?.model ?? "", prompt: gardenPrompt)
        }
    }

    func veraCityApplyGardenPrompt(_ prompt: String) {
        Character.reload()
        if prompt.isEmpty {
            applyCharacterSettings(Character.current)
        } else {
            chat?.applyCharacterSettings(model: Character.current?.model ?? "", prompt: prompt)
        }
    }

    func veraCityVoiceAction(_ action: VeraCityVoiceAction) {
        switch action {
        case .toggleListen:
            menuToggleVoice()
            veraCity?.appendSystem(voice.enabled ? "◆ Voice chat on" : "◆ Voice chat off")
        case .listenNow:
            menuStartConversation()
        case .endConversation:
            menuEndConversation()
        case .stopOutput:
            hush()
        case .toggleBackground:
            menuToggleBackground()
        case .selectVoice(let id):
            voice.voiceIdentifier = id
            voice.speak("Hey. This is how I sound.", force: true)
        case .selectInput(let id):
            voice.inputUID = id
        case .selectOutput(let id):
            voice.outputUID = id
            voice.speak("Hey. You should be hearing me here.", force: true)
        case .openSettings:
            menuVoiceSettings()
        }
    }

    private func currentVoiceName() -> String {
        let id = voice.voiceIdentifier
        if id.isEmpty { return "System Default" }
        return voiceChoices().first { $0.id == id }?.name ?? id
    }

    private func voiceChoices() -> [VeraCityVoiceChoice] {
        var choices = [VeraCityVoiceChoice(id: "", name: "System Default")]
        choices.append(contentsOf: Voice.voices.map {
            VeraCityVoiceChoice(id: $0.identifier, name: $0.name)
        })
        choices.append(contentsOf: SpeechService.voices.map {
            VeraCityVoiceChoice(id: Voice.kokoroPrefix + $0.id, name: $0.label)
        })
        choices.append(contentsOf: Voicebox.profiles.map {
            VeraCityVoiceChoice(id: Voice.voiceboxPrefix + $0.id, name: $0.name)
        })
        return choices
    }

    private func deviceChoices(input: Bool) -> [VeraCityVoiceChoice] {
        var choices = [VeraCityVoiceChoice(id: "", name: "System Default")]
        choices.append(contentsOf: AudioDevice.list(input: input).map {
            VeraCityVoiceChoice(id: $0.uid, name: $0.name)
        })
        return choices
    }

    // MARK: - In-Window Voice & Tech Controls

    func veraCityTechSnapshot() -> VeraCityTechSnapshot {
        VeraCityTechSnapshot(
            backendID: Backend.saved,
            directKind: DirectProvider.savedKind,
            directModel: DirectProvider.savedModel,
            directBaseURL: DirectProvider.savedBase,
            spotifyConfigured: SpotifyController.isConfigured,
            spotifyAuthorized: SpotifyController.isAuthorized,
            spotifyOutput: SpotifyController.Output.saved,
            spotifyPlayerReady: spotifyPlayer?.deviceID != nil,
            sttURL: voice.speechURL,
            ttsURL: voice.resolvedSpeechURL,
            voiceboxURL: voice.voiceboxURL,
            kokoroVoicesCount: SpeechService.voices.count,
            voiceboxProfilesCount: Voicebox.profiles.count,
            kokoroStatus: voice.kokoroStatusLabel
        )
    }

    func veraCitySelectDirectProvider(_ kindID: String) {
        DirectProvider.savedKind = kindID
        DirectProvider.push(proxy: proxy)
    }

    func veraCitySaveDirectConfig(model: String, baseURL: String) {
        DirectProvider.savedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        DirectProvider.savedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        DirectProvider.push(proxy: proxy)
    }

    func veraCitySpotifyLogin() {
        menuSpotifyLogin()
    }

    func veraCitySpotifyDisconnect() {
        _ = SpotifyTokenFile.clearTokens()
        spotifyPlayer?.stop()
    }

    func veraCitySetSpotifyOutput(_ output: SpotifyController.Output) {
        SpotifyController.Output.saved = output
        switch output {
        case .activeDevice:
            spotifyPlayer?.stop()
        case .vera:
            startSpotifyPlayer()
            if !SpotifyController.isAuthorized { menuSpotifyLogin() }
        }
    }

    func veraCitySaveConnection(kind: String, value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch kind {
        case "spotify":
            SpotifyController.saveClientID(trimmed)
        case "speech":
            voice.speechURL = trimmed
            SpeechService.refreshVoices(voice.resolvedSpeechURL)
        case "voicebox":
            voice.voiceboxURL = trimmed
            Voicebox.refresh(trimmed)
        case "llm":
            DirectProvider.savedBase = trimmed
            DirectProvider.push(proxy: proxy)
        default:
            break
        }
    }

    func veraCityOpenEndpoints() { menuEndpoints() }
    func veraCityOpenCharacterSettings() { menuCharacterSettings() }
    func veraCityOpenReadingList() { menuReadingList() }
    func veraCityAddReadingFile() { menuAddReadingFile() }
    func veraCityOpenGeneration() { menuGeneration() }
    func veraCitySetWorkingFolder() { menuSetFolder() }
    func veraCityToggleSprite() { menuToggleSprite() }
    func veraCityReloadChat() { menuReload() }
    func veraCityOpenInBrowser() { menuOpenInBrowser() }
    func veraCityRestartApp() { menuRestart() }
    func veraCityCheckForUpdates() { menuCheckForUpdates() }
    func veraCityOpenHelp() { menuHelp() }
}

// The menu nests, but the state refreshed on open still lives under one flat
// set of tags — so both the tag lookup and the retargeting walk it whole.
extension NSMenu {
    var deepItems: [NSMenuItem] { items.flatMap { [$0] + ($0.submenu?.deepItems ?? []) } }

    func deepItem(withTag tag: Int) -> NSMenuItem? {
        deepItems.first { $0.tag == tag }
    }
}

// Menu titles and checkmarks are computed when the menu opens — they track
// state that changes from three different places.
extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        // The status item is about to show the real NSMenu. Put the bubble away
        // so the two are not on screen together. Ignored while the bubble
        // itself is refreshing that menu.
        guard !thoughtMenu.isUpdating else { return }
        thoughtMenu.close()
    }

    func menuNeedsUpdate(_ opened: NSMenu) {
        // Profile and Model Presets are submenus with their own delegate.
        // Their tags live on the root menu, so refresh that whole tree.
        let menu = statusMenu ?? opened
        if let item = menu.deepItem(withTag: Tag.chat) {
            item.title = (veraCity?.isShown ?? false) ? "Hide Vera City" : "Show Vera City"
            // Advertised only when it registered — another launcher may own
            // ⌥Space, and a menu promising a key that does nothing is worse
            // than one that promises nothing.
            item.keyEquivalent = hotkey == nil ? "" : " "
            item.keyEquivalentModifierMask = .option
        }
        menu.deepItem(withTag: Tag.sprite)?.title = (sprite?.isVisible ?? false) ? "Hide Sprite" : "Show Sprite"
        if let item = menu.deepItem(withTag: Tag.hush) {
            // Same rule as ⌥Space: advertised only when it registered.
            item.keyEquivalent = hushKey == nil ? "" : "\u{1b}"
            item.keyEquivalentModifierMask = .option
        }
        // The folder is the agent's blast radius; showing only its last
        // component keeps the menu narrow, and the full path is one /cwd away.
        menu.deepItem(withTag: Tag.folder)?.title = WorkingFolder.saved.isEmpty
            ? "Working Folder: Home…"
            : "Working Folder: \((WorkingFolder.saved as NSString).lastPathComponent)…"
        menu.deepItem(withTag: Tag.login)?.state =
            SMAppService.mainApp.status == .enabled ? .on : .off

        if let backends = menu.deepItem(withTag: Tag.backends)?.submenu {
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

        if let profiles = menu.deepItem(withTag: Tag.profiles)?.submenu {
            // Rebuilt rather than ticked: a profile directory can appear or go
            // away between two openings of this menu.
            let draw = { (live: String, all: [String]) in
                profiles.removeAllItems()
                let names = all.isEmpty ? ["default"] : all
                for name in names {
                    let entry = NSMenuItem(title: name, action: #selector(self.menuSetProfile),
                                           keyEquivalent: "")
                    entry.representedObject = name
                    entry.state = name == live ? .on : .off
                    profiles.addItem(entry)
                }
                profiles.addItem(.separator())
                profiles.addItem(withTitle: "Vera Prompt…", action: #selector(self.menuEditVeraPrompt),
                                 keyEquivalent: "")
                profiles.addItem(withTitle: "Mia Prompt…", action: #selector(self.menuEditMiaPrompt),
                                 keyEquivalent: "")
                profiles.addItem(withTitle: "Character Settings…",
                                 action: #selector(self.menuCharacterSettings), keyEquivalent: "")
            }
            draw(Profile.saved, Profile.roster)
            Profile.refreshLive(proxy: proxy) { draw($0, $1) }
        }

        menu.deepItem(withTag: Tag.voice)?.state = voice.enabled ? .on : .off
        menu.deepItem(withTag: Tag.background)?.state = voice.backgroundMode ? .on : .off
        // Conversation mode: start is only meaningful while it is closed, and
        // end only while it is open. Grey out the one that would do nothing.
        menu.deepItem(withTag: Tag.conversationStart)?.isEnabled = !voice.conversationOpen
        menu.deepItem(withTag: Tag.conversationEnd)?.isEnabled = voice.conversationOpen
        // Drawn from the profiles we already have, then again once Voicebox
        // answers — menuNeedsUpdate cannot wait on the network.
        //
        // Named for whoever is on screen, because the voice is hers and not the
        // app's: a bare "Voice" submenu made picking one look global, and the
        // next character switch then looked like a bug.
        menu.deepItem(withTag: Tag.voices)?.title =
            Character.current.map { "Voice (\($0.label))" } ?? "Voice"
        menu.deepItem(withTag: Tag.voices)?.submenu = voiceMenu()
        Voicebox.refresh(voice.voiceboxURL) { [weak self] in
            guard let self else { return }
            menu.deepItem(withTag: Tag.voices)?.submenu = self.voiceMenu()
        }
        SpeechService.refreshVoices(voice.resolvedSpeechURL) { [weak self] in
            guard let self else { return }
            menu.deepItem(withTag: Tag.voices)?.submenu = self.voiceMenu()
        }

        // Rebuilt rather than ticked: headphones come and go.
        menu.deepItem(withTag: Tag.inputs)?.submenu =
            deviceMenu(input: true, action: #selector(menuSetInput))
        menu.deepItem(withTag: Tag.outputs)?.submenu =
            deviceMenu(input: false, action: #selector(menuSetOutput))

        // Rebuilt rather than ticked, unlike before: the roster itself changes
        // now that characters can be added and removed, and so do the export and
        // remove rows, which only exist for a character the user added.
        menu.deepItem(withTag: Tag.characters)?.submenu = characterMenu()

        if let outputs = menu.deepItem(withTag: Tag.spotifyOutput)?.submenu {
            for entry in outputs.items {
                entry.state = (entry.representedObject as? String)
                    == SpotifyController.Output.saved.rawValue ? .on : .off
            }
        }

        // Feature toggles hide their menu surface. The capability itself stays
        // — "play the radio" by voice still works with the menu row hidden —
        // because hiding is a declutter, not a removal.
        menu.deepItem(withTag: Tag.stations)?.isHidden = !Features.on(.radio)
        menu.deepItem(withTag: Tag.reading)?.isHidden = !Features.on(.reading)
        menu.deepItem(withTag: Tag.readingList)?.isHidden = !Features.on(.reading)
        menu.deepItem(withTag: Tag.spotify)?.isHidden = !Features.on(.spotify)
        menu.deepItem(withTag: Tag.spotifyOutput)?.isHidden = !Features.on(.spotify)

        // Named direct-model setups, rebuilt on open like the profiles roster —
        // a preset added in another run shows up without a relaunch. Selector
        // items carry no target: the menu's responder chain ends at this
        // delegate, which is how the rebuilt profile rows resolve too.
        if let presets = menu.deepItem(withTag: Tag.presets)?.submenu {
            presets.removeAllItems()
            let def = NSMenuItem(title: "Default", action: #selector(menuSetModelPreset),
                                 keyEquivalent: "")
            def.representedObject = ""
            def.state = DirectProvider.savedPreset.isEmpty ? .on : .off
            presets.addItem(def)
            for name in DirectProvider.presets {
                let entry = NSMenuItem(title: name, action: #selector(menuSetModelPreset),
                                       keyEquivalent: "")
                entry.representedObject = name
                entry.state = name == DirectProvider.savedPreset ? .on : .off
                presets.addItem(entry)
            }
            presets.addItem(.separator())
            presets.addItem(withTitle: "Set Up Model…", action: #selector(menuSetUpModel),
                            keyEquivalent: "")
            presets.addItem(withTitle: "New Preset…", action: #selector(menuAddModelPreset),
                            keyEquivalent: "")
            if !DirectProvider.savedPreset.isEmpty {
                let name = DirectProvider.savedPreset
                presets.addItem(withTitle: "Duplicate \"\(name)\"…",
                                action: #selector(menuDuplicateModelPreset), keyEquivalent: "")
                presets.addItem(withTitle: "Rename \"\(name)\"…",
                                action: #selector(menuRenameModelPreset), keyEquivalent: "")
                presets.addItem(withTitle: "Delete \"\(name)\"",
                                action: #selector(menuDeleteModelPreset), keyEquivalent: "")
            }
        }

        if let sizes = menu.deepItem(withTag: Tag.size)?.submenu {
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
