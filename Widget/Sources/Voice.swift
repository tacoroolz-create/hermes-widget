import AppKit
import AVFoundation
import Speech

/// Voice mode: say "Hey Mia" (the wake word follows the character), whatever follows becomes a message, and her
/// reply is spoken back.
///
/// Both halves are the system's own — `Speech` for recognition, AVFoundation's
/// synthesiser for playback — so there is no service to sign up for, no key, and
/// nothing on the network. Recognition is pinned to **on-device**: a wake word
/// means a microphone that is open all day, and the server recogniser would mean
/// streaming the room to Apple all day (it also caps a task at about a minute).
/// If the on-device model is not installed for the user's language, voice mode
/// says so and stays off rather than quietly falling back.
final class Voice: NSObject, AVSpeechSynthesizerDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    /// A complete spoken command, wake word already stripped.
    var onCommand: ((String) -> Void)?
    /// The wake word landed and she is now collecting the rest of the sentence.
    /// Fires once per command, not per partial result.
    var onWake: (() -> Void)?
    /// Set by the settings panel while it is open: input level, 0…1, and every
    /// transcript with whatever the wake-word match made of it. Nil the rest of
    /// the time, which is also what turns the level maths off.
    var onLevel: ((Float) -> Void)?
    var onTranscript: ((String, String?) -> Void)?
    /// Fires when she finishes speaking a reply — used to resume media that
    /// was paused on the wake word.
    var onDoneSpeaking: (() -> Void)?
    /// Live speech envelope and the word currently being spoken, for garden
    /// visemes. Level is 0…1 and falls to 0 as soon as playback stops.
    var onSpeechFrame: ((Float, String) -> Void)?
    var onFormantFrame: ((FormantWeights) -> Void)?
    var onSpeechPCM: ((AVAudioPCMBuffer) -> Void)?
    private(set) var speechLevel: Float = 0
    private var speechSnippet = ""
    private var speechTapInstalled = false
    private let formantLipSync = FormantLipSync()
    /// The speech timeline's own expression: fired with the reply's dominant
    /// mood when audio actually starts, and with "neutral" when it ends. This
    /// is the voice-mode counterpart to the text-stream `onExpression` — the
    /// face and sound follow the spoken words, not the words as they streamed
    /// in. Nil for replies that carry no mood (push, alarms, radio).
    var onExpression: ((String) -> Void)?
    /// She started a reply. Fidgets stop so they do not play over her talking.
    var onBecameBusy: (() -> Void)?
    /// True while a reply is in flight or a wake-word command is still being
    /// collected. Read on the main queue.
    var isOccupied: Bool { speaking || pending != nil }

    private let synth = AVSpeechSynthesizer()
    /// Only used when a specific output device is chosen — see `route`.
    private let output = AVAudioEngine()
    private var player: AVAudioPlayerNode?
    // ponytail: diagnostics for the reported cut-off — remove once the cause is
    // pinned down. Everything that can end a reply early logs against these, so
    // one run says whether the audio was stopped short or was played in full
    // and eaten by the speaker.
    private var speechStart: Date?
    private var speechLength: Double = 0
    private var queued = 0
    private var written = false
    private var watchdog: Timer?
    private let session = AVCaptureSession()
    private let audio = AVCaptureAudioDataOutput()
    private let captureQueue = DispatchQueue(label: "hermes.voice.capture")
    /// Proof the microphone is live: silence still arrives as buffers.
    private var heardAudio = false
    /// Capture-queue only, and only when a speech service is doing the
    /// listening: the current utterance, and whether one is already in flight.
    private var utterance = Data()
    private var uploading = false
    /// Capture-queue only. When the level was last above `noiseFloor`.
    private var lastLoud: CFTimeInterval = 0
    private let recognizer = SFSpeechRecognizer(locale: Locale.current)
        ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Bumped for every task. A cancelled task still delivers its error, and
    /// acting on that would restart the task that just replaced it — which is
    /// how a single reply used to turn into a permanent restart loop.
    private var generation = 0
    /// Fires when she has stopped hearing new words — that is what ends a command.
    private var endOfSpeech: Timer?
    private var pending: String?
    /// "hold on" was heard: the end-of-speech timer stays frozen until new words
    /// arrive, so a pause to think mid-command is not read as the end of it.
    private var holding = false
    /// Character count at which "hold on" was spoken, so the freeze fires
    /// once and resumes only when the command grows past it. Without this,
    /// the rolling partial transcript re-triggers the hold on every word.
    private var heldAt: Int?
    /// True between the wake word and the first real word — the window where the
    /// thinking gap (if any) applies instead of the normal end-of-speech delay.
    private var wakeLanded = false
    /// Follow-up session: utterances are commands without a wake word.
    /// Not saved — a launch always starts on the wake word.
    private(set) var conversationOpen = false
    /// She is quiet and the session is collecting the next utterance.
    private var followUpArmed = false
    /// `speak` was asked for and the audio has not finished. `speaking` stays
    /// false until the first buffer, which is long enough to hear her own
    /// reply as the next turn if the window armed in that gap.
    private var expectingSpeech = false
    /// Bumped to cancel a follow-up arm that a newer reply has superseded.
    private var followUpGen = 0
    private var conversationIdleTimer: Timer?
    /// How long silence after she finishes — with nothing said — keeps the
    /// follow-up session open before it ends on its own. Zero means never: the
    /// session stays open until "goodbye" or an explicit stop, so a long,
    /// unhurried hangout does not get cut short. The default is 20 seconds.
    var conversationIdle: Double {
        get {
            let saved = UserDefaults.standard.double(forKey: "voice.convIdle")
            return saved > 0 ? saved : 20
        }
        set { UserDefaults.standard.set(newValue, forKey: "voice.convIdle") }
    }
    /// Fires when the session opens or closes, including the idle timeout.
    var onConversation: ((Bool) -> Void)?
    /// Her own voice comes back through the microphone. Nothing is transcribed
    /// while she is talking — which is also why she cannot be told to stop by
    /// voice mid-reply, and why the host offers a click and a key instead.
    private(set) var speaking = false
    /// Speech from outside Voice — the Reader's own synthesiser. Gates the
    /// microphone only in the speech-service path, where every second of
    /// narration would be uploaded and paid for. On-device recognition stays
    /// open so the wake word can interrupt a reading.
    var externallySpeaking = false
    /// Bumped per reply. A Voicebox generation outlives the reply that asked
    /// for it often enough to matter.
    private var spoken = 0
    /// True while `speak` cancels the previous utterance to start a new one.
    /// That cancel must not count as "done speaking" — it would un-duck the
    /// music right over the reply that is about to play.
    private var replacingUtterance = false
    /// The mood to show when this reply's audio starts. Set by `speak`, fired
    /// once at the first real audio (Apple's `didStart`, or `play` for a
    /// server voice), then cleared so a later reply's mood is its own.
    private var pendingExpression: String?
    /// Chunks of the current reply still to be spoken, in order. Non-empty only
    /// between the pieces of one reply — a new reply replaces the whole list.
    private var remaining: [String] = []
    /// The utterance currently handed to the synthesiser. Cleared before a
    /// replacement `stopSpeaking`, so a late `didCancel` for the old one
    /// cannot resume music or reopen the microphone over the new reply.
    /// The flag above only covers the next runloop turn.
    private var liveUtterance: AVSpeechUtterance?
    /// The wav `play(_:)` is reading. Unique per reply so a second reply
    /// cannot overwrite the file the first player is still streaming.
    private var playbackFile: URL?

    override init() {
        super.init()
        synth.delegate = self
        // The voice menu is built before anyone opens it, and the voices it
        // lists live in another process that may have gained one since last
        // launch. Which of the two shapes answers is what decides the sections.
        Voicebox.refresh(voiceboxURL)
        SpeechService.refreshVoices(resolvedSpeechURL)
        refreshKokoroHealth(force: true)
        // The engine outlives every reply, and CoreAudio reconfiguring under it
        // — a speaker appearing, the system default changing, Bluetooth waking —
        // silently returns it to the default device. This is the only warning.
        NotificationCenter.default.addObserver(
            self, selector: #selector(audioConfigurationChanged),
            name: .AVAudioEngineConfigurationChange, object: output)
        if enabled { start() }
    }

    // MARK: - Preferences

    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "voice.enabled") }
        set {
            UserDefaults.standard.set(newValue, forKey: "voice.enabled")
            newValue ? start() : stop()
        }
    }

    /// Out of the box she answers to her own name, computed from the roster's
    /// current default rather than stored: renaming the default character in
    /// Character Settings renames the wake word with her, and an explicit
    /// choice in Voice Settings still wins — voice.wake is only written there.
    static var defaultWake: String {
        let label = (Character.current?.label ?? "Vera").lowercased()
        return "hey " + (label.split(separator: " ").first.map(String.init) ?? "vera")
    }

    /// What she answers to. Nothing outside this app knows the phrase — it is
    /// only the gate on an always-open microphone — so it is free to be
    /// anything the recogniser hears reliably. Blank falls back to the default
    /// rather than making every sentence a command.
    var wakeWord: String {
        get {
            let saved = UserDefaults.standard.string(forKey: "voice.wake") ?? ""
            return saved.isEmpty ? Self.defaultWake : saved
        }
        set { UserDefaults.standard.set(newValue, forKey: "voice.wake") }
    }

    /// How long a pause ends a command. The whole of voice mode's feel lives
    /// here: too short cuts a sentence in half at the first breath, too long
    /// makes every command feel hung. Hardware and how fast someone talks both
    /// move it, so it is a knob rather than a constant.
    var endOfSpeechDelay: Double {
        get {
            let saved = UserDefaults.standard.double(forKey: "voice.endDelay")
            return saved > 0 ? saved : 2.5
        }
        set { UserDefaults.standard.set(newValue, forKey: "voice.endDelay") }
    }

    /// Background mode: voice commands are sent without showing the chat
    /// window, replies don't show the bubble, and the wake word doesn't
    /// animate the sprite. The reply is still in the chat log for later
    /// reading. Off by default — the sprite and bubble are the point.
    var backgroundMode: Bool {
        get { UserDefaults.standard.bool(forKey: "voice.backgroundMode") }
        set { UserDefaults.standard.set(newValue, forKey: "voice.backgroundMode") }
    }

    /// Soft ticks that mark "she heard you" and "she stopped listening". Off is
    /// silence; the default is on, because a microphone that gives no sign of
    /// life is easy to talk past.
    var earcons: Bool {
        get { UserDefaults.standard.object(forKey: "voice.earcons") == nil
            ? true : UserDefaults.standard.bool(forKey: "voice.earcons") }
        set { UserDefaults.standard.set(newValue, forKey: "voice.earcons") }
    }

    /// Short mood sounds (Glass, Hero, …) played before a reply that carries an
    /// expression, instead of the synthesiser reading emoji names out loud. Off
    /// only silences the sound — emoji are still stripped from spoken text.
    var expressionSounds: Bool {
        get { UserDefaults.standard.object(forKey: "voice.expressionSounds") == nil
            ? true : UserDefaults.standard.bool(forKey: "voice.expressionSounds") }
        set { UserDefaults.standard.set(newValue, forKey: "voice.expressionSounds") }
    }

    /// Pause music/podcasts when the wake word fires, resume when she finishes
    /// speaking. The pause is the system media key — every player honors it.
    /// Off leaves the music running through her listening and her reply.
    var duckMedia: Bool {
        get { UserDefaults.standard.object(forKey: "voice.duckMedia") == nil
            ? true : UserDefaults.standard.bool(forKey: "voice.duckMedia") }
        set { UserDefaults.standard.set(newValue, forKey: "voice.duckMedia") }
    }

    /// Extra grace before the first real word: after the wake word fires, the
    /// end-of-speech timer uses this delay instead of `endOfSpeechDelay` until
    /// words arrive. Zero is off — the wake word and the sentence run together.
    var thinkingGap: Double {
        get { UserDefaults.standard.double(forKey: "voice.thinkingGap") }
        set { UserDefaults.standard.set(newValue, forKey: "voice.thinkingGap") }
    }

    /// Anything quieter than this never reaches the recogniser. A fan, a
    /// road outside, a room of other people — the recogniser will happily
    /// transcribe all of it, which keeps the transcript growing and makes the
    /// end of a sentence hard to find. Stored as linear RMS; zero is off, which
    /// is the default, since a floor set blind is a microphone that hears
    /// nothing. The settings panel sets it against a live meter.
    var noiseFloor: Float {
        get { UserDefaults.standard.float(forKey: "voice.floor") }
        set { UserDefaults.standard.set(newValue, forKey: "voice.floor") }
    }

    /// Where speech is transcribed. Empty is Apple's on-device recogniser;
    /// anything else is the address of a service speaking the OpenAI
    /// transcription shape — see `SpeechService`.
    var speechURL: String {
        get { UserDefaults.standard.string(forKey: "voice.stt") ?? "" }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                      forKey: "voice.stt")
            // Which recogniser is used decides the capture format, so the
            // session has to come back up on the other one.
            if enabled { stop(); start() }
        }
    }

    /// Empty means the system default voice. A Voicebox profile is stored here
    /// too, under the `voicebox:` prefix — the choice is one list to the person
    /// making it, so it is one setting.
    ///
    /// Stored per character. Four characters sharing one voice made the roster
    /// a costume change rather than a cast: switching to Pip and hearing the
    /// voice you picked for Hermes is the whole illusion coming apart. Reading
    /// and writing still look like one setting from every caller — which
    /// character it belongs to is decided here.
    var voiceIdentifier: String {
        get { Self.storedVoice() }
        set { UserDefaults.standard.set(newValue, forKey: Self.voiceKey()) }
    }

    static let voiceboxPrefix = "voicebox:"
    /// The other custom-voice prefix: a voice on an OpenAI-shaped speech server.
    /// Named for the one everybody runs, the way `voicebox:` is — the wire shape
    /// is `/v1/audio/speech` and anything speaking it will answer.
    static let kokoroPrefix = "kokoro:"

    /// `voice.id.<character>`. The bare `voice.id` is the pre-roster key and is
    /// still read as a fallback, so an existing install keeps the voice it was
    /// set to instead of silently reverting to the system default.
    static func voiceKey(_ character: String? = nil) -> String {
        "voice.id.\(character ?? Character.saved)"
    }

    static func storedVoice(_ character: String? = nil) -> String {
        let name = character ?? Character.saved
        return resolveVoice(
            perCharacter: UserDefaults.standard.string(forKey: voiceKey(name)),
            legacy: UserDefaults.standard.string(forKey: "voice.id"),
            characterDefault: Character.all.first { $0.name == name }?.voice ?? "")
    }

    /// Everything she can speak with, in pick-list form: id nil marks a
    /// section separator. The same three sources voiceMenu() draws from —
    /// Apple voices, then an OpenAI-shaped speech server when one answers,
    /// then Voicebox profiles — so a picker built from this and the menu
    /// cannot list different choices. Used by the Character Settings window,
    /// where the choice is stored per character.
    static func pickable() -> [(id: String?, label: String)] {
        var list: [(id: String?, label: String)] = [(id: "", label: "System Default")]
        list += voices.map { (id: Optional($0.identifier), label: $0.name) }
        if !SpeechService.voices.isEmpty {
            list.append((id: nil, label: "Speech Server"))
            list += SpeechService.voices.map { (id: Optional(kokoroPrefix + $0.id), label: $0.label) }
        }
        if !Voicebox.profiles.isEmpty {
            list.append((id: nil, label: "Voicebox"))
            list += Voicebox.profiles.map { (id: Optional(voiceboxPrefix + $0.id), label: $0.name) }
        }
        return list
    }

    /// The three rungs of the fallback, kept separate from where the values come
    /// from so the order can be checked without a bundle or a defaults database.
    ///
    /// In order: the voice chosen *for this character*; the voice chosen back
    /// when there was only one, so an existing install does not silently revert
    /// to the system default on upgrade; then whatever the character ships with.
    ///
    /// `perCharacter` is nil-vs-empty sensitive on purpose. Empty is a real
    /// choice — "System Default" is the first item in the voice menu — and has
    /// to win over both the legacy value and the character's own, or picking it
    /// would appear to do nothing.
    static func resolveVoice(perCharacter: String?, legacy: String?,
                             characterDefault: String) -> String {
        if let perCharacter { return perCharacter }
        if let legacy, !legacy.isEmpty { return legacy }
        return characterDefault
    }

    /// The Apple voice for the current character, or nil for the system default.
    /// A Voicebox selection ("voicebox:<id>") has no Apple counterpart, so
    /// callers that can only use AVSpeechSynthesizer (the Reader) get the
    /// default deliberately instead of a silently failed identifier lookup.
    static func appleVoice() -> AVSpeechSynthesisVoice? {
        let id = storedVoice()
        guard !id.isEmpty, !id.hasPrefix(voiceboxPrefix), !id.hasPrefix(kokoroPrefix)
        else { return nil }
        return AVSpeechSynthesisVoice(identifier: id)
    }

    /// The chosen Voicebox profile id, or nil when she speaks with Apple's
    /// synthesiser.
    var voiceboxProfile: String? {
        guard !voiceboxURL.isEmpty, voiceIdentifier.hasPrefix(Self.voiceboxPrefix)
        else { return nil }
        return String(voiceIdentifier.dropFirst(Self.voiceboxPrefix.count))
    }

    /// The chosen speech-server voice ("kokoro:bf_isabella"), or nil when she
    /// speaks with Apple's synthesiser or with Voicebox. Same field, same
    /// server address, different shape on the wire — which one is decided by
    /// the prefix on the voice, because that is what the person picked.
    var speechVoice: String? {
        guard voiceIdentifier.hasPrefix(Self.kokoroPrefix), !resolvedSpeechURL.isEmpty
        else { return nil }
        return String(voiceIdentifier.dropFirst(Self.kokoroPrefix.count))
    }

    /// Kokoro's usual local address. Used when a character is set to a
    /// `kokoro:` voice and the Endpoints field is still empty, so she does
    /// not silently fall back to the Mac system voice.
    static let defaultKokoroURL = "http://127.0.0.1:8021"

    var resolvedSpeechURL: String {
        let saved = voiceboxURL
        if !saved.isEmpty { return saved }
        if voiceIdentifier.hasPrefix(Self.kokoroPrefix) { return Self.defaultKokoroURL }
        return ""
    }

    /// Where speech is generated. Empty is `AVSpeechSynthesizer`; anything else
    /// is the address of a voice server — Voicebox, or anything OpenAI-shaped
    /// (Kokoro). See `Voicebox` and `SpeechService`.
    var voiceboxURL: String {
        get { UserDefaults.standard.string(forKey: "voice.tts") ?? "" }
        set {
            let clean = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(clean, forKey: "voice.tts")
            Voicebox.refresh(clean)
            SpeechService.refreshVoices(clean)
        }
    }

    /// Shell commands that start the two voice servers, so neither has to be
    /// started by hand before she can talk or listen. Empty is the normal case:
    /// Apple's own synthesiser and recogniser need nothing launched, and so does
    /// a server someone prefers to run themselves.
    var speakingCommand: String {
        get { UserDefaults.standard.string(forKey: "voice.tts.command") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "voice.tts.command") }
    }

    var listeningCommand: String {
        get { UserDefaults.standard.string(forKey: "voice.stt.command") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "voice.stt.command") }
    }

    /// True when a `kokoro:` voice is selected and the speech server answered.
    private(set) var kokoroReachable = false
    private var kokoroProbeAt = Date.distantPast

    /// Probe the Kokoro / speech server and start it when a local launcher exists.
    func refreshKokoroHealth(force: Bool = false) {
        guard voiceIdentifier.hasPrefix(Self.kokoroPrefix) else {
            kokoroReachable = false
            return
        }
        if !force, Date().timeIntervalSince(kokoroProbeAt) < 4 { return }
        kokoroProbeAt = Date()
        ensureSpeechServers()
        guard let url = SpeechService.endpoint(resolvedSpeechURL, "v1/audio/voices")
                ?? SpeechService.endpoint(resolvedSpeechURL, "")
        else {
            kokoroReachable = false
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.6
        URLSession.shared.dataTask(with: request) { [weak self] _, response, _ in
            DispatchQueue.main.async {
                self?.kokoroReachable = response != nil
            }
        }.resume()
    }

    var kokoroStatusLabel: String {
        guard voiceIdentifier.hasPrefix(Self.kokoroPrefix) else { return "" }
        if kokoroReachable { return "" }
        return "Kokoro offline (macOS voice)"
    }

    /// Common local launchers. Empty when the user starts Kokoro themselves.
    static func discoveredKokoroCommand() -> String {
        let home = NSHomeDirectory()
        let scripts = [
            "\(home)/kokoro_server.py",
            "\(home)/kokoro-fastapi/kokoro_server.py",
            "\(home)/.local/bin/kokoro-server",
        ]
        for path in scripts where FileManager.default.isExecutableFile(atPath: path)
            || FileManager.default.fileExists(atPath: path) {
            if path.hasSuffix(".py") { return "python3 \(path)" }
            return path
        }
        return ""
    }

    /// Start whichever voice servers have a command and are not already up.
    ///
    /// Called when voice mode starts and again before every line she speaks: a
    /// model server that has been killed, crashed, or was never started is the
    /// difference between her voice and the system one, and noticing that at the
    /// moment she needs it is cheap — `isRunning` is a field read, and the probe
    /// only happens when we have no process of our own.
    func ensureSpeechServers() {
        var command = speakingCommand
        if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           voiceIdentifier.hasPrefix(Self.kokoroPrefix) {
            command = Self.discoveredKokoroCommand()
        }
        LocalServer.ensure(LocalServer.speaking, command: command,
                           probe: SpeechService.endpoint(resolvedSpeechURL, ""))
        LocalServer.ensure(LocalServer.listening, command: listeningCommand,
                           probe: SpeechService.endpoint(speechURL, ""))
    }

    /// Microphone. Empty means whatever the system default is.
    var inputUID: String {
        get { UserDefaults.standard.string(forKey: "voice.input") ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: "voice.input")
            // The device is bound to the capture session at start, so changing
            // it means putting the session down and picking it up again.
            if enabled { stop(); start() }
        }
    }

    /// Speaker. Empty means the system default, which is also the plain
    /// `AVSpeechSynthesizer` path — it has no device of its own to set.
    var outputUID: String {
        get { UserDefaults.standard.string(forKey: "voice.output") ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: "voice.output")
            stopOutput()
        }
    }

    /// Installed voices for the user's locale. The unfiltered list is ~150
    /// entries across every language macOS ships and is unusable as a menu.
    /// Region first, then language: "Sandy" exists in both en-US and en-GB, and
    /// two menu items reading "Sandy" are a coin toss.
    static var voices: [AVSpeechSynthesisVoice] {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let region = Locale.current.identifier(.bcp47)
        let language = Locale.current.language.languageCode?.identifier ?? "en"
        let mine = all.filter { $0.language == region }
        let fallback = all.filter { $0.language.hasPrefix(language) }
        return (mine.isEmpty ? (fallback.isEmpty ? all : fallback) : mine)
            .sorted { $0.name < $1.name }
    }

    // MARK: - Speaking

    /// `force` is for the menu's voice preview: picking a voice by name from a
    /// list of 30 is guesswork, and it has to be audible before voice mode is on.
    func speak(_ text: String, force: Bool = false, expression: String? = nil) {
        guard enabled || force else { return }
        let clean = Self.plain(text)
        guard !clean.isEmpty else { return }
        // Before the stop below: a re-entrant didFinish must not arm a
        // follow-up window over the reply that is about to start.
        expectingSpeech = true
        followUpArmed = false
        followUpGen += 1
        conversationIdleTimer?.invalidate()
        pendingExpression = expression
        onBecameBusy?()
        liveUtterance = nil
        replacingUtterance = true
        synth.stopSpeaking(at: .immediate)
        // didCancel may land later in this runloop turn; clear on the next one.
        DispatchQueue.main.async { [weak self] in self?.replacingUtterance = false }
        ensureSpeechServers()
        // Chunked, not truncated. Everything downstream — AVSpeechUtterance and
        // the speech servers alike — gives up somewhere past a thousand
        // characters, which is how a long reply used to stop mid-word. Each
        // piece is spoken in turn; `doneSpeaking` starts the next one.
        remaining = Self.splitSentences(clean, max: 1200)
        guard !remaining.isEmpty else { return }
        say(remaining.removeFirst())
    }

    /// Speak one chunk with whichever voice is configured. The chunk is already
    /// short enough to survive the trip, so nothing here caps it again.
    private func say(_ clean: String) {
        if let named = speechVoice {
            // Same newest-reply-wins bookkeeping as the Voicebox path below: a
            // CPU-only model reads a long reply in about the time it takes to
            // say it, which is long enough for a second reply to arrive.
            spoken += 1
            let mine = spoken
            SpeechService.speak(clean, to: resolvedSpeechURL, voice: named) {
                [weak self] audio in
                guard let self, mine == self.spoken else { return }
                guard let audio else {
                    self.kokoroReachable = false
                    return self.speakWithApple(clean)
                }
                self.kokoroReachable = true
                self.speechSnippet = clean
                self.play(audio)
            }
            return
        }
        if let profile = voiceboxProfile {
            // Generation is slow enough that a second reply can start before the
            // first is spoken; only the newest one is still worth hearing.
            spoken += 1
            let mine = spoken
            let url = voiceboxURL
            Voicebox.speak(clean, base: url, profile: profile) {
                [weak self] audio in
                guard let self, mine == self.spoken else { return }
                guard let audio else { return self.speakWithApple(clean) }
                self.speechSnippet = clean
                self.play(audio)
            }
            return
        }
        speakWithApple(clean)
    }

    /// Everything Voicebox is not: the system synthesiser, which is also the
    /// fallback when the server is down — silence would look like a hang.
    private func speakWithApple(_ clean: String) {
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier)
        liveUtterance = utterance
        speechSnippet = clean
        guard !outputUID.isEmpty else {
            synth.speak(utterance)   // the system default, chosen on purpose
            return
        }
        // Whether the device can be opened is decided inside `route`, at the
        // moment the engine starts. Deciding it here meant one unlucky lookup
        // sent the reply to the system default with nothing said about it.
        route(utterance)
    }

    /// Point the engine's output at the chosen speaker. Called before every
    /// start rather than once: the engine is long-lived, and it comes back from
    /// a CoreAudio reconfiguration pointed at the system default.
    ///
    /// False means a speaker was chosen and could not be opened — the caller
    /// decides whether that is worth falling back to the default for. The
    /// choice itself is never cleared, so she returns to it when it comes back.
    @discardableResult
    private func pinOutput() -> Bool {
        guard !outputUID.isEmpty else { return true }
        guard let device = AudioDevice.id(uid: outputUID, input: false) else {
            NSLog("voice: the chosen speaker is not connected")
            return false
        }
        do {
            try output.outputNode.auAudioUnit.setDeviceID(device)
            return true
        } catch {
            NSLog("voice: speaker could not be opened — \(error.localizedDescription)")
            return false
        }
    }

    /// CoreAudio reconfigured under the engine: its connections are torn down
    /// and its output is back on the system default. Whatever was mid-reply is
    /// already dead, so end it — otherwise `speaking` stays true and the
    /// microphone never opens again. The next reply re-pins on its way up.
    @objc private func audioConfigurationChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.player != nil || self.output.isRunning else { return }
            self.logAudio("audio devices changed mid-reply")
            self.finishOutput()
        }
    }

    /// Speak into a named device.
    ///
    /// The synthesiser plays to the system default and offers no way to change
    /// that, so the speech is rendered to buffers instead and played through an
    /// engine whose output unit is pinned to the device. Nothing about the
    /// system's own default output is touched.
    private func route(_ utterance: AVSpeechUtterance) {
        stopOutput()
        speaking = true

        let player = AVAudioPlayerNode()
        self.player = player
        output.attach(player)
        guard pinOutput() else {
            // The chosen speaker is not there. Say it out of the default rather
            // than not at all — silence reads as a hang, and the choice is kept
            // so the next reply goes back to it the moment it reappears.
            stopOutput()
            synth.speak(utterance)
            return
        }

        // `speaking` gates the microphone, so a render that never produces a
        // buffer would leave her deaf. Nothing has arrived in ten seconds means
        // nothing is coming.
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            guard let self, self.player === player else { return }
            NSLog("voice: no audio from the synthesiser; giving up on this reply")
            self.finishOutput()
        }

        speechSnippet = utterance.speechString
        synth.write(utterance) { [weak self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            // The callback is not promised a queue, and everything it touches
            // here — the engine, the counters — is main-thread state.
            DispatchQueue.main.async { self?.play(pcm, on: player) }
        }
    }

    /// Play a finished audio file — what Voicebox hands back. The same engine
    /// as `route`, so the chosen speaker and the microphone gate both still
    /// apply; the file replaces the render callback.
    private func play(_ audio: Data) {
        fireExpression()   // server voice: audio is here, so the mood can land
        let file = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("hermes-voice-\(UUID().uuidString).wav")
        guard (try? audio.write(to: file, options: .atomic)) != nil,
              let sound = try? AVAudioFile(forReading: file)
        else {
            try? FileManager.default.removeItem(at: file)
            NSLog("voice: voicebox returned something that is not playable audio")
            return doneSpeaking()
        }
        stopOutput()
        playbackFile = file
        speaking = true

        let player = AVAudioPlayerNode()
        self.player = player
        output.attach(player)
        if !pinOutput() { NSLog("voice: chosen speaker unavailable — playing out of the default") }
        output.connect(player, to: output.mainMixerNode, format: sound.processingFormat)
        do {
            try output.start()
        } catch {
            return finishOutput()   // device gone or busy; say nothing
        }
        // `.dataPlayedBack`, not the default `.dataConsumed`: the plain
        // completion handler fires when the render queue has taken the audio,
        // which is well before the speakers have finished with it. Stopping the
        // engine on that callback cut the tail off every reply — a syllable or
        // a word, depending on how deep the queue happened to be.
        player.scheduleFile(sound, at: nil, completionCallbackType: .dataPlayedBack) {
            [weak self] _ in
            DispatchQueue.main.async {
                guard let self, player === self.player else { return }
                self.logAudio("playback finished")
                self.finishOutput()
            }
        }
        speechLength = Double(sound.length) / sound.processingFormat.sampleRate
        speechStart = Date()
        installSpeechTap()
        NSLog(String(format: "voice: playing %.2fs @ %.0f Hz out of %@ (hardware %.0f Hz)",
                     speechLength, sound.processingFormat.sampleRate,
                     outputUID.isEmpty ? "the system default" : outputUID,
                     output.outputNode.outputFormat(forBus: 0).sampleRate))
        player.play()
    }

    private func play(_ pcm: AVAudioPCMBuffer, on player: AVAudioPlayerNode) {
        guard player === self.player else { return }   // a later utterance took over
        watchdog?.invalidate()                         // audio is arriving; it did its job
        watchdog = nil
        // A zero-length buffer is how `write` says that was the last of it.
        guard pcm.frameLength > 0 else {
            written = true
            if queued == 0 { finishOutput() }
            return
        }
        if !output.isRunning {
            // Re-pin rather than trust what `route` set: the devices can have
            // been reshuffled in the time the first buffer took to render.
            pinOutput()
            output.connect(player, to: output.mainMixerNode, format: pcm.format)
            do {
                try output.start()
            } catch {
                return finishOutput()   // device gone or busy; say nothing
            }
            player.play()
            installSpeechTap()
        }
        publishSpeech(level: Self.envelope(pcm))
        queued += 1
        player.scheduleBuffer(pcm, at: nil, options: [],
                              completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, player === self.player else { return }
                self.queued -= 1
                if self.queued == 0 && self.written { self.finishOutput() }
            }
        }
    }

    /// ponytail: diagnostic. "at 1.20s of 2.67s" is the whole point — a reply
    /// that ends early was stopped by something here, and one that runs the
    /// full length but still sounds clipped was lost after we handed it over.
    private func logAudio(_ what: String) {
        guard let start = speechStart else { return NSLog("voice: \(what)") }
        NSLog(String(format: "voice: %@ at %.2fs of %.2fs%@", what,
                     Date().timeIntervalSince(start), speechLength,
                     Date().timeIntervalSince(start) < speechLength - 0.15 ? "  << EARLY" : ""))
    }

    private func finishOutput() {
        stopOutput()
        doneSpeaking()
    }

    private func stopOutput() {
        if speechStart != nil { logAudio("output stopped") }
        speechStart = nil
        watchdog?.invalidate()
        watchdog = nil
        written = false
        queued = 0
        if output.isRunning { output.stop() }
        if let player {
            player.stop()
            output.detach(player)
            self.player = nil
        }
        if let playbackFile {
            try? FileManager.default.removeItem(at: playbackFile)
            self.playbackFile = nil
        }
        removeSpeechTap()
        publishSpeech(level: 0, text: "")
        publishFormants(.zero)
    }

    private func installSpeechTap() {
        guard !speechTapInstalled else { return }
        formantLipSync.reset()
        let mixer = output.mainMixerNode
        mixer.installTap(onBus: 0, bufferSize: 1024, format: mixer.outputFormat(forBus: 0)) {
            [weak self] buffer, _ in
            let level = Self.envelope(buffer)
            let formants = self?.formantLipSync.process(buffer: buffer)
            self?.onSpeechPCM?(buffer)
            DispatchQueue.main.async {
                guard let self else { return }
                self.publishSpeech(level: level)
                if let formants {
                    self.publishFormants(formants)
                }
            }
        }
        speechTapInstalled = true
    }

    private func removeSpeechTap() {
        guard speechTapInstalled else { return }
        output.mainMixerNode.removeTap(onBus: 0)
        speechTapInstalled = false
        formantLipSync.reset()
    }

    private func publishSpeech(level: Float, text: String? = nil) {
        if let text { speechSnippet = text }
        speechLevel = speaking ? max(0, min(1, level)) : 0
        onSpeechFrame?(speechLevel, speechSnippet)
    }

    private func publishFormants(_ weights: FormantWeights) {
        onFormantFrame?(speaking ? weights : .zero)
    }

    private static func envelope(_ buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        if let channels = buffer.floatChannelData {
            var sum: Float = 0
            let data = channels[0]
            for index in 0..<frames { sum += data[index] * data[index] }
            return min(1, sqrt(sum / Float(frames)) * 4.2)
        }
        if let channels = buffer.int16ChannelData {
            var sum: Float = 0
            let data = channels[0]
            for index in 0..<frames {
                let sample = Float(data[index]) / 32768
                sum += sample * sample
            }
            return min(1, sqrt(sum / Float(frames)) * 4.2)
        }
        return 0
    }

    /// Break a paragraph into ≤max-char pieces at sentence boundaries (. ! ?),
    /// falling back to word boundaries when no sentence end is in range.
    /// Short paragraphs return a single piece.
    static func splitSentences(_ text: String, max: Int) -> [String] {
        guard text.count > `max` else { return [text] }
        var out: [String] = []
        var rest = text[...]
        while !rest.isEmpty {
            if rest.count <= `max` { out.append(String(rest)); break }
            // Find the last sentence end within the cap.
            let chunk = rest.prefix(`max`)
            let cut = chunk.lastIndex(where: { ".!?".contains($0) }) ?? chunk.lastIndex(of: " ")
            if let cut {
                out.append(String(rest[...cut]).trimmingCharacters(in: .whitespaces))
                rest = rest[rest.index(after: cut)...]
            } else {
                out.append(String(chunk))
                rest = rest[chunk.endIndex...]
            }
        }
        return out.filter { !$0.isEmpty }
    }

    /// Markdown reads badly out loud, fenced code worst of all.
    static func plain(_ text: String) -> String {
        var s = text.replacingOccurrences(
            of: "```[\\s\\S]*?```", with: " (code) ", options: .regularExpression)
        s = s.replacingOccurrences(of: "`([^`]*)`", with: "$1", options: .regularExpression)
        // Links and images speak as their label.
        s = s.replacingOccurrences(
            of: "!?\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(
            of: "(?m)^\\s{0,3}([#>]+|[*\\-+]\\s)\\s*", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "[*_~]", with: "", options: .regularExpression)
        // Strip pictographic emoji so the synthesiser doesn't read out "smiley
        // face" or "thumbs up". Replaced with a space, then spaces collapse.
        // Check marks and dingbats go too — "check mark" spoken aloud is
        // no more useful than "smiley face".
        s = s.replacingOccurrences(
            of: "[\\u{1F600}-\\u{1F64F}\\u{1F300}-\\u{1F5FF}\\u{1F680}-\\u{1F6FF}"
                + "\\u{1F1E0}-\\u{1F1FF}\\u{2600}-\\u{26FF}\\u{2700}-\\u{27BF}"
                + "\\u{1F900}-\\u{1F9FF}\\u{1FA00}-\\u{1FA6F}]",
            with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Earcons

    /// Soft cue sounds, loaded once from the system's sound folder. "Tink"
    /// is a short high ping for the wake word; "Pop" is a low click for the
    /// end of a command. Both are quiet enough to sit under speech.
    static let wakeSound: NSSound? = NSSound(contentsOfFile: "/System/Library/Sounds/Tink.aiff", byReference: true)
    static let endSound: NSSound? = NSSound(contentsOfFile: "/System/Library/Sounds/Pop.aiff", byReference: true)

    /// One short sound per expression, played before the spoken reply so the
    /// mood lands without the synthesiser reading emoji names. Neutral has no
    /// sound. Loaded once, same pattern as wakeSound/endSound — optionals, not
    /// force-unwrapped, so a missing file is silence rather than a crash.
    static let expressionSounds: [String: NSSound] = {
        var d: [String: NSSound] = [:]
        for (key, file) in [
            ("happy", "Glass.aiff"), ("excited", "Hero.aiff"), ("sad", "Bottle.aiff"),
            ("surprised", "Ping.aiff"), ("thinking", "Morse.aiff"), ("blush", "Purr.aiff"),
            ("annoyed", "Basso.aiff"),
        ] {
            if let s = NSSound(contentsOfFile: "/System/Library/Sounds/\(file)", byReference: true) {
                d[key] = s
            }
        }
        return d
    }()

    /// Play the mood sound for an expression (happy, sad, …). No-op for neutral
    /// or unknown expressions, and silent when the preference is off.
    func playExpression(_ expression: String) {
        guard expressionSounds, let sound = Self.expressionSounds[expression] else { return }
        sound.play()
    }

    // MARK: - Listening

    private func start() {
        // Whatever she listens and speaks with, up front: the transcription
        // server is needed as soon as the microphone opens, and the voice one
        // takes long enough to load that starting it at the first reply would
        // spend that reply in the system voice.
        ensureSpeechServers()
        // A speech service replaces the recogniser outright, so none of what
        // Apple's needs — a language pack, an on-device model — applies.
        if !speechURL.isEmpty {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    granted ? self?.listen() : self?.refuse("Microphone access was not allowed.")
                }
            }
            return
        }
        guard let recognizer else { return refuse("No speech recogniser for this language.") }
        guard recognizer.supportsOnDeviceRecognition else {
            return refuse("""
                On-device speech recognition is not installed for \
                \(Locale.current.identifier). Voice mode will not send a \
                permanently open microphone to Apple's servers instead — add the \
                language under System Settings ▸ Keyboard ▸ Dictation, then turn \
                Voice Chat on again.
                """)
        }
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            guard status == .authorized else {
                DispatchQueue.main.async { self?.refuse("Speech recognition was not allowed.") }
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    granted ? self?.listen() : self?.refuse("Microphone access was not allowed.")
                }
            }
        }
    }

    func stop() {
        endOfSpeech?.invalidate()
        pending = nil
        holding = false
        heldAt = nil
        wakeLanded = false
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        if session.isRunning { session.stopRunning() }
        captureQueue.async { [weak self] in self?.utterance.removeAll() }
        let wasConversation = conversationOpen
        conversationOpen = false
        followUpArmed = false
        followUpGen += 1
        conversationIdleTimer?.invalidate()
        conversationIdleTimer = nil
        synth.stopSpeaking(at: .immediate)
        spoken += 1        // a generation still in flight is no longer wanted
        remaining.removeAll()
        stopOutput()
        speaking = false
        formantLipSync.reset()
        publishSpeech(level: 0, text: "")
        publishFormants(.zero)
        if wasConversation { onConversation?(false) }
    }

    /// Stop the current reply without touching recognition — "stop talking"
    /// silences her voice, not the microphone. `stop()` tears the whole
    /// pipeline down; this only kills the synthesiser and any routed output.
    func stopSpeaking() {
        synth.stopSpeaking(at: .immediate)
        remaining.removeAll()
        stopOutput()
        speaking = false
        spoken += 1
        expectingSpeech = false
        formantLipSync.reset()
        publishSpeech(level: 0, text: "")
        publishFormants(.zero)
        // A server voice has no `didCancel` to reach `doneSpeaking`, so the
        // mood would linger on the sprite after an interrupt. Clear it here.
        pendingExpression = nil
        onExpression?("neutral")
        // "Stop talking" ends the reply, not the session. She is quiet now,
        // so the next sentence is still for her.
        if conversationOpen { armFollowUpSoon() }
    }

    /// Capture, rather than `AVAudioEngine`'s input tap.
    ///
    /// The engine can be pointed at a named device, but the change lands
    /// asynchronously and a tap installed before it does is silently discarded
    /// — "Failed to create tap, config change pending" — leaving an engine that
    /// runs on the right microphone and hears nothing. `AVCaptureSession` takes
    /// the device up front, and the recogniser eats its sample buffers whole.
    private func listen() {
        guard !session.isRunning else { return }
        let device = inputUID.isEmpty
            ? AVCaptureDevice.default(for: .audio)
            : AVCaptureDevice(uniqueID: inputUID)     // the CoreAudio UID, same string
        guard let device else {
            return refuse(inputUID.isEmpty
                ? "No microphone is available."
                : "The microphone that was chosen is not connected.")
        }
        guard let input = try? AVCaptureDeviceInput(device: device) else {
            return refuse("That microphone could not be opened.")
        }

        session.beginConfiguration()
        for old in session.inputs { session.removeInput(old) }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return refuse("That microphone could not be opened.")
        }
        session.addInput(input)
        // A service is sent WAV, so capture is asked for WAV's own format;
        // Apple's recogniser takes the device's native buffers as they come.
        audio.audioSettings = speechURL.isEmpty ? [:] : SpeechService.captureSettings
        if session.outputs.isEmpty {
            audio.setSampleBufferDelegate(self, queue: captureQueue)
            guard session.canAddOutput(audio) else {
                session.commitConfiguration()
                return refuse("The microphone could not be read.")
            }
            session.addOutput(audio)
        }
        session.commitConfiguration()

        heardAudio = false
        if speechURL.isEmpty { restartTask() }
        if conversationOpen && !speaking && !expectingSpeech && !followUpArmed {
            armFollowUpSoon()
        }
        // startRunning blocks until the device is up — seconds, for Bluetooth.
        captureQueue.async { [session] in session.startRunning() }

        // Silence still arrives as sample buffers, so none at all means nothing
        // is coming: most often a Bluetooth speaker with no usable microphone
        // behind the input it advertises.
        Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
            guard let self, self.session.isRunning, !self.heardAudio else { return }
            self.refuse("""
                No audio is arriving from \(device.localizedName). If it is a \
                Bluetooth speaker it may not have a usable microphone — pick \
                another one under Microphone, then turn Voice Chat back on.
                """)
        }
    }

    /// One recognition task per command. Restarting is also how the transcript
    /// gets cleared — a task run for hours accumulates every word said near the
    /// machine, and the wake word has to be findable in what it returns.
    ///
    /// It deliberately does *not* touch `pending`: a restart that lands in the
    /// second and a half between the wake word and the end of the sentence used
    /// to throw the command away, which looked exactly like a sprite that hears
    /// its name and then does nothing.
    private func restartTask() {
        task?.cancel()
        request?.endAudio()

        generation += 1
        let gen = generation
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        self.request = request
        task = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async { self?.handle(result, error, gen) }
        }
    }

    private func handle(_ result: SFSpeechRecognitionResult?, _ error: Error?, _ gen: Int) {
        guard gen == generation else { return }   // a task we already replaced
        if let text = result?.bestTranscription.formattedString { heard(text) }
        guard error != nil || result?.isFinal == true else { return }
        // A task ends on its own after enough silence. Rebuild it — but on a
        // delay, so a recogniser that fails immediately does not spin, and not
        // while a command is being collected: that one restarts itself once it
        // has been sent.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.session.isRunning, gen == self.generation else { return }
            if self.pending == nil { self.restartTask(); return }
            // The task died mid-command. Normally the end-of-speech timer will
            // send it and restart — but a "hold on" froze the timer, and a dead
            // task hears no fresh words to unfreeze it, so pending would be
            // stuck forever and the guard above would block every rebuild.
            // Resume normal timing so the held command sends.
            if self.holding, self.endOfSpeech?.isValid != true {
                self.holding = false
                self.heldAt = nil
                self.endOfSpeech = Timer.scheduledTimer(
                    withTimeInterval: self.endOfSpeechDelay, repeats: false
                ) { [weak self] _ in self?.sendCommand() }
            }
        }
    }

    /// Open a follow-up session. Listening without a wake word starts once she
    /// is quiet — a reply already in flight must not be heard as the next turn.
    /// Not saved.
    func beginConversation() {
        guard enabled else { return }
        let was = conversationOpen
        conversationOpen = true
        if !was {
            if earcons { Self.wakeSound?.play() }
            onConversation?(true)
        }
        if !speaking && !expectingSpeech { armFollowUpSoon() }
    }

    /// A reply is about to be spoken, but not from `speak` yet — an AI turn
    /// just went out. The follow-up window waits until that reply finishes.
    /// If nothing is ever spoken, the hold gives up so the session cannot
    /// stick shut.
    func holdForReply() {
        expectingSpeech = true
        followUpArmed = false
        followUpGen += 1
        conversationIdleTimer?.invalidate()
        let gen = followUpGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            guard let self, gen == self.followUpGen, self.expectingSpeech, !self.speaking else { return }
            self.expectingSpeech = false
            if self.conversationOpen { self.armFollowUpSoon() }
        }
    }

    /// Close the session. Drops a half-heard follow-up so closing does not
    /// send it. The idle timeout uses this too.
    func endConversation() {
        let was = conversationOpen || followUpArmed
        conversationOpen = false
        followUpArmed = false
        followUpGen += 1
        conversationIdleTimer?.invalidate()
        conversationIdleTimer = nil
        pending = nil
        endOfSpeech?.invalidate()
        wakeLanded = false
        holding = false
        heldAt = nil
        guard was else { return }
        if earcons { Self.endSound?.play() }
        onConversation?(false)
    }

    /// After she is quiet, give the speaker a beat so the tail of her own
    /// voice is not the next command, then accept utterances with no wake word.
    /// The idle clock starts only once the microphone is actually up — a
    /// permission dialog must not eat the session.
    private func armFollowUpSoon() {
        guard conversationOpen else { return }
        followUpGen += 1
        let gen = followUpGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, gen == self.followUpGen, self.conversationOpen,
                  !self.speaking, !self.expectingSpeech, !self.externallySpeaking else { return }
            guard self.session.isRunning else { return }
            self.followUpArmed = true
            self.pending = nil
            self.wakeLanded = false
            self.holding = false
            self.heldAt = nil
            self.endOfSpeech?.invalidate()
            if self.speechURL.isEmpty { self.restartTask() }
            if self.earcons { Self.wakeSound?.play() }
            self.scheduleConversationIdle()
        }
    }

    /// (Re)start the idle clock. A timeout of zero means never — the session
    /// simply stays open, so nothing is scheduled and any clock already running
    /// is torn down. Otherwise the timer is set to `conversationIdle` seconds.
    private func scheduleConversationIdle() {
        conversationIdleTimer?.invalidate()
        conversationIdleTimer = nil
        guard conversationIdle > 0 else { return }
        conversationIdleTimer = Timer.scheduledTimer(
            withTimeInterval: conversationIdle, repeats: false
        ) { [weak self] _ in self?.endConversation() }
    }

    /// Restart the idle clock in place. Called when a follow-up produced an
    /// utterance too short to use, or a transcript that matched no command —
    /// neither ends the session, so the silence it has already collected should
    /// not count against the remaining time. Kept as its own name so the call
    /// sites read as intent rather than as timer bookkeeping.
    private func startConversationIdle() {
        guard conversationOpen else { return }
        scheduleConversationIdle()
    }

    private func heard(_ transcript: String) {
        // Proof the microphone is live, without putting the room in the log.
        NSLog("voice: transcript, \(transcript.count) characters")
        let match = Self.command(in: transcript, wake: wakeWord)
        // While she is speaking, only the wake word acts. Her own voice is in
        // the room, and a follow-up window must not send it back to her.
        // Once she is quiet and the session is open, the utterance itself is
        // the command — a wake word, said out of habit, is still stripped.
        let followUp = followUpArmed && !speaking && !externallySpeaking
        let uttered = followUp ? Self.followUp(in: transcript, wake: wakeWord) : nil
        let command: String? = followUp ? (uttered?.isEmpty == false ? uttered : nil) : match
        onTranscript?(transcript, command)
        guard let command else {
            if followUp { return }
            // Her name came through half-heard — the usual sign that something
            // is playing over her. Duck it now, before the retry, or the retry
            // is drowned out too.
            if Self.nearWake(transcript, wake: wakeWord) { onNearWake?() }
            // Nobody is talking to her. Keep a room full of conversation from
            // growing the transcript without bound — but only in a gap: a
            // restart drops the audio in flight, and a restart while someone is
            // speaking eats the wake word itself. That is what made her deaf
            // with the radio on: the stream kept the transcript over the cap,
            // so the task was torn down again and again.
            // Not during a follow-up: that transcript *is* the command, and
            // restarting it would cut a long sentence in half.
            if !followUp, transcript.count > 400, pending == nil,
               CACurrentMediaTime() - lastLoud > 0.5 { restartTask() }
            return
        }
        if pending == nil {                       // first partial of this command
            onWake?()
            if earcons { Self.wakeSound?.play() }
            wakeLanded = true
            holding = false
            heldAt = nil
            // They started talking. The idle clock is for silence, not for a
            // sentence that takes its time.
            conversationIdleTimer?.invalidate()
        }
        pending = command
        endOfSpeech?.invalidate()

        // "hold on" at the end of the command freezes the timer — she is
        // thinking, not finished. Tracked with `heldAt` so the freeze only
        // fires once per hold: without it, "hold on" stays in the rolling
        // partial transcript and re-triggers on every new word, trapping the
        // speaker in a permanent hold.
        if command.lowercased().hasSuffix("hold on") && heldAt == nil {
            holding = true
            heldAt = command.count
            return
        }
        // New words after a hold: the command grew past where "hold on" was,
        // so resume normal timing.
        if holding, let at = heldAt, command.count > at {
            holding = false
            heldAt = nil
        } else if holding {
            return   // still holding — no timer until fresh words arrive
        }

        // Thinking gap: before any real words arrive, give the speaker time to
        // gather their thoughts. Once the command has content, switch to the
        // normal end-of-speech delay.
        // Nothing behind the wake word yet, so there is nothing this timer
        // could usefully send: firing it restarts the task and throws away the
        // sentence being spoken into it. Hold on well past any end-of-speech
        // delay and let real words reset it.
        // ponytail: 4s floor rather than waiting forever — a stray wake word
        // has to un-duck the music eventually.
        let inGap = wakeLanded && command.isEmpty
        let delay = inGap ? max(thinkingGap, 4) : endOfSpeechDelay
        if !command.isEmpty { wakeLanded = false }

        // Explicit end phrases send at once — no waiting for the timer.
        let stripped = Self.stripEndPhrase(command)
        if stripped != command {
            sendCommand(stripped)
            return
        }

        endOfSpeech = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.sendCommand()
        }
    }

    /// Send the pending command (or the one handed in), play the end earcon,
    /// and reset the collection state.
    private func sendCommand(_ explicit: String? = nil) {
        let command = explicit ?? (pending ?? "")
        pending = nil
        wakeLanded = false
        holding = false
        heldAt = nil
        endOfSpeech?.invalidate()
        restartTask()                              // fresh transcript for the next one
        if earcons, !command.isEmpty { Self.endSound?.play() }
        if command.isEmpty {
            // A wake word with nothing behind it. Everything the wake ducked —
            // music, radio, a reading — has to come back, and only the
            // done-speaking hook does that; no reply is coming to trigger it.
            // A follow-up session stays open: the silence was a false start,
            // not "we're done".
            onDoneSpeaking?()
            if conversationOpen { armFollowUpSoon() }
        } else {
            onCommand?(command)
            if conversationOpen && !expectingSpeech && !speaking { armFollowUpSoon() }
        }
    }

    /// Strip trailing "over" / "go ahead" — explicit end phrases. Returns the
    /// command unchanged if no phrase matched. Word-boundary checked so
    /// "clover" is not "cl" + "over" and "recover" is not "rec" + "over".
    static func stripEndPhrase(_ command: String) -> String {
        // The recogniser punctuates: "Play the radio, over." has to end the
        // command just like "over" bare does.
        let trailing = CharacterSet(charactersIn: " ,.!?;:")
        let trimmed = String(command.reversed().drop { trailing.contains($0.unicodeScalars.first!) }.reversed())
        let lower = trimmed.lowercased()
        for phrase in ["go ahead", "over"] {
            if lower == phrase || lower.hasSuffix(" " + phrase) {
                return String(trimmed.dropLast(phrase.count))
                    .trimmingCharacters(in: trailing)
            }
        }
        return command
    }

    /// The wake word nearly landed: her name (or the cue's first word) is in
    /// the tail of the transcript without a full match. Whatever is playing
    /// should get out of the microphone's way so the next try is heard.
    var onNearWake: (() -> Void)?

    /// True when the last few words contain a piece of the wake phrase but
    /// `command(in:)` found no full match.
    static func nearWake(_ transcript: String, wake phrase: String = defaultWake) -> Bool {
        guard command(in: transcript, wake: phrase) == nil else { return false }
        let cue = phrase.split(separator: " ").map { part in
            String(part.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                locale: nil).filter { $0.isLetter })
        }.filter { !$0.isEmpty }
        guard let stem = cue.last.map({ String($0.prefix(4)) }) else { return false }
        let tail = transcript.split(whereSeparator: { $0 == " " || $0.isNewline }).suffix(6)
        return tail.contains { word in
            let bare = String(word.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                           locale: nil).filter { $0.isLetter })
            return bare.hasPrefix(stem) || (cue.count > 1 && bare == cue[0])
        }
    }

    /// Everything said after the wake word, or nil if she was not addressed.
    ///
    /// The recogniser spells a name a dozen ways — Hermes, Hermès, Herme's,
    /// Hermez — so the *last* word of the phrase is matched on its first four
    /// letters rather than spelled out. Earlier words ("hey") are short and
    /// common enough that the recogniser gets them right, so they match whole.
    /// The last occurrence in a transcript wins: a false start ("hey hermes —
    /// hey hermes, what time is it") should not be sent.
    static func command(in transcript: String, wake phrase: String = defaultWake) -> String? {
        let words = transcript.split(whereSeparator: { $0 == " " || $0.isNewline }).map(String.init)
        func bare(_ word: String) -> String {
            word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .filter { $0.isLetter }
        }
        let cue = phrase.split(whereSeparator: { $0 == " " }).map { bare(String($0)) }
            .filter { !$0.isEmpty }
        guard let last = cue.last else { return nil }   // no phrase, never addressed
        let stem = String(last.prefix(4))

        var wake: Int?
        for i in words.indices where i + cue.count <= words.count {
            let heard = words[i..<(i + cue.count)].map(bare)
            guard heard.dropLast() == cue.dropLast(), heard[cue.count - 1].hasPrefix(stem)
            else { continue }
            wake = i + cue.count
        }
        guard let start = wake else { return nil }
        return words[start...].joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
    }

    /// The command a follow-up window heard. A wake word, said out of habit,
    /// is stripped; otherwise the whole utterance since the task restarted is
    /// the command. Empty means nothing worth sending.
    static func followUp(in transcript: String, wake phrase: String = defaultWake) -> String {
        if let stripped = command(in: transcript, wake: phrase) {
            return stripped
        }
        return transcript.trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
    }

    // MARK: - AVCaptureAudioDataOutputSampleBufferDelegate

    func captureOutput(_ out: AVCaptureOutput, didOutput sample: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        heardAudio = true
        let endpoint = speechURL
        guard endpoint.isEmpty else { return collect(sample, for: endpoint) }
        let floor = noiseFloor
        // Level is measured on every buffer, floor or no floor: `lastLoud` is
        // also how the overflow restart knows nobody is mid-sentence.
        let level = Self.level(of: sample)
        if level >= max(floor, 0.02) { lastLoud = CACurrentMediaTime() }
        if onLevel != nil {
            DispatchQueue.main.async { [weak self] in self?.onLevel?(level) }
        }
        // A gate that shuts the instant the level dips eats the quiet end of
        // a word, so it stays open a moment after the last loud buffer.
        guard floor <= 0 || CACurrentMediaTime() - lastLoud < 0.4 else { return }
        // Her own voice comes back through the microphone. On the speech-service
        // path (`collect`) that is gated — every second of narration would be
        // uploaded and paid for. Here, on-device, it is deliberately NOT gated:
        // deafening her for the length of a reply means "hey hermes, stop
        // talking" never lands, and the whole point of that command is to
        // interrupt. Recognition is on-device and costs nothing, and only the
        // wake phrase acts, so her own voice transcribing into the void is
        // harmless — and a fan, a road, or a room of people contains no wake
        // word, so none of it can stop her stream.
        // ponytail: a reply that says the wake phrase out loud will wake her.
        // Change the wake word if that ever happens.
        request?.appendAudioSampleBuffer(sample)
    }

    /// Gather one utterance for a speech service, and send it when the talking
    /// stops.
    ///
    /// Apple's recogniser is handed audio continuously and decides for itself
    /// where a sentence ends; a service is sent one file and has no idea what
    /// came before it, so the silence has to do the cutting here. That is the
    /// noise gate, which therefore cannot be off in this mode — hence a floor
    /// of its own when none has been set.
    private func collect(_ sample: CMSampleBuffer, for endpoint: String) {
        let level = Self.level(of: sample)
        if onLevel != nil {
            DispatchQueue.main.async { [weak self] in self?.onLevel?(level) }
        }
        // Her own voice comes back through the microphone.
        guard !speaking, !externallySpeaking else {
            utterance.removeAll(keepingCapacity: true)
            return
        }
        let floor = noiseFloor > 0 ? noiseFloor : 0.01
        let now = CACurrentMediaTime()
        if level >= floor {
            lastLoud = now
            if utterance.isEmpty {
                // A long sentence must not lose the session at the idle mark.
                // A blip too short to send puts the clock back.
                DispatchQueue.main.async { [weak self] in
                    guard self?.followUpArmed == true else { return }
                    self?.conversationIdleTimer?.invalidate()
                }
            }
            // ponytail: a hard cap rather than chunking. Half a minute of
            // unbroken speech into a wake-word box is a stuck gate, not a
            // sentence, and sending it would only make the service time out.
            if utterance.count < Int(SpeechService.sampleRate) * 2 * 30 {
                utterance.append(Self.bytes(of: sample))
            }
            return
        }
        // Trailing silence is kept: a word's quiet tail is inside it, and every
        // recogniser reads better with a little room at the end.
        if !utterance.isEmpty { utterance.append(Self.bytes(of: sample)) }
        guard !utterance.isEmpty, now - lastLoud >= endOfSpeechDelay else { return }
        let speech = utterance
        utterance.removeAll(keepingCapacity: true)
        // One request at a time. The reply to the last one is still being
        // spoken half the time, and the second transcript would arrive out of
        // order behind it.
        guard !uploading, speech.count > Int(SpeechService.sampleRate) else {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.followUpArmed, self.conversationOpen else { return }
                self.startConversationIdle()
            }
            return
        }
        uploading = true
        SpeechService.transcribe(speech, to: endpoint) { [weak self] text in
            guard let self else { return }
            self.captureQueue.async { self.uploading = false }
            // The completion lands on URLSession's queue, and every one of these
            // callbacks ends up in AppKit or WebKit.
            DispatchQueue.main.async {
                guard let text else {
                    self.onTranscript?("", nil)
                    return
                }
                let raw: String?
                if self.followUpArmed && !self.speaking {
                    let uttered = Self.followUp(in: text, wake: self.wakeWord)
                    raw = uttered.isEmpty ? nil : uttered
                } else {
                    raw = Self.command(in: text, wake: self.wakeWord)
                }
                guard var command = raw else {
                    self.onTranscript?(text, nil)
                    if self.followUpArmed { self.startConversationIdle() }
                    return
                }
                // The on-device path strips "over" / "go ahead" and drops a
                // bare wake word. This path hands the service one whole
                // utterance, so it has to do both or a wake with nothing
                // after it is sent to the model and the music stays ducked.
                command = Self.stripEndPhrase(command)
                let spoken = command.trimmingCharacters(in: .whitespacesAndNewlines)
                self.onTranscript?(text, spoken)
                self.followUpArmed = false
                self.conversationIdleTimer?.invalidate()
                if self.earcons { Self.wakeSound?.play() }
                self.onWake?()
                if spoken.isEmpty {
                    self.onDoneSpeaking?()
                } else {
                    if self.earcons { Self.endSound?.play() }
                    self.onCommand?(spoken)
                    if self.conversationOpen && !self.expectingSpeech && !self.speaking {
                        self.armFollowUpSoon()
                    }
                }
            }
        }
    }

    /// The raw samples of one capture buffer. Only used in the service path,
    /// where `captureSettings` has already fixed the format.
    static func bytes(of sample: CMSampleBuffer) -> Data {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return Data() }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                          totalLengthOut: &length,
                                          dataPointerOut: &pointer) == noErr,
              let pointer else { return Data() }
        return Data(bytes: pointer, count: length)
    }

    /// RMS of one capture buffer, 0…1. Only the first buffer of the list is
    /// measured — that is one channel of a non-interleaved device, which is
    /// plenty for "is this microphone hearing me".
    static func level(of sample: CMSampleBuffer) -> Float {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
        else { return 0 }
        // A non-interleaved stereo buffer is larger than one AudioBufferList.
        // Asking for the one-buffer size fails, the level stays 0, and the
        // speech-service gate then treats the microphone as silence.
        let flags = kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment
        var needed = 0
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sample, bufferListSizeNeededOut: &needed, bufferListOut: nil,
            bufferListSize: 0, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: flags, blockBufferOut: nil) == noErr, needed > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: needed, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        var block: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sample, bufferListSizeNeededOut: nil,
            bufferListOut: raw.assumingMemoryBound(to: AudioBufferList.self),
            bufferListSize: needed, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: flags, blockBufferOut: &block) == noErr
        else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(
            raw.assumingMemoryBound(to: AudioBufferList.self))
        guard let first = buffers.first, let data = first.mData else { return 0 }
        let bytes = Int(first.mDataByteSize)
        var sum = 0.0
        var count = 0
        if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 {
            count = bytes / MemoryLayout<Float>.size
            let samples = data.bindMemory(to: Float.self, capacity: count)
            for i in 0..<count { sum += Double(samples[i]) * Double(samples[i]) }
        } else if asbd.mBitsPerChannel == 16 {
            count = bytes / MemoryLayout<Int16>.size
            let samples = data.bindMemory(to: Int16.self, capacity: count)
            for i in 0..<count {
                let value = Double(samples[i]) / 32768
                sum += value * value
            }
        }
        guard count > 0 else { return 0 }
        return Float((sum / Double(count)).squareRoot())
    }

    // MARK: - Failure

    /// Voice mode could not start. Turn the preference back off so the menu
    /// checkmark tells the truth, and say why once.
    private func refuse(_ reason: String) {
        UserDefaults.standard.set(false, forKey: "voice.enabled")
        stop()
        let alert = NSAlert()
        alert.messageText = "Voice chat is off"
        alert.informativeText = reason
        alert.runModal()
    }

    // MARK: - AVSpeechSynthesizerDelegate

    /// These fire for `write` as well as for `speak` — and for `write` they mean
    /// *rendering* finished, which happens long before the sound comes out of
    /// the speaker. Playback owns the flag on that path, so the delegate keeps
    /// its hands off it.
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        speaking = true
        speechSnippet = u.speechString
        publishSpeech(level: max(speechLevel, 0.35), text: u.speechString)
        fireExpression()   // Apple voice: the first word is about to be spoken
    }

    func speechSynthesizer(
        _ s: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        let text = utterance.speechString as NSString
        guard characterRange.location != NSNotFound,
              NSMaxRange(characterRange) <= text.length
        else { return }
        let word = text.substring(with: characterRange)
        let pause = word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || word.rangeOfCharacter(from: CharacterSet(charactersIn: ".,!?;:")) != nil
        publishSpeech(level: pause ? 0.04 : 0.72, text: word)
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        guard player == nil, u === liveUtterance else { return }
        liveUtterance = nil
        doneSpeaking()
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        guard player == nil, u === liveUtterance, !replacingUtterance else { return }
        liveUtterance = nil
        doneSpeaking()
    }

    private func doneSpeaking() {
        // Still mid-reply: `speaking` stays true across the seam so the
        // microphone stays shut and the music stays ducked between chunks.
        if !remaining.isEmpty { return say(remaining.removeFirst()) }
        speaking = false
        pendingExpression = nil
        expectingSpeech = false
        formantLipSync.reset()
        publishSpeech(level: 0, text: "")
        publishFormants(.zero)
        onExpression?("neutral")
        // Whatever half-word was mid-flight when she started talking is stale.
        if session.isRunning && speechURL.isEmpty { restartTask() }
        onDoneSpeaking?()
        if conversationOpen { armFollowUpSoon() }
    }

    /// Fire the reply's mood once, at the first real audio. Cleared so a
    /// second reply's mood is its own, and so the Apple `didStart` that also
    /// fires for the routed `write` path does not double-fire.
    private func fireExpression() {
        guard let expr = pendingExpression else { return }
        pendingExpression = nil
        onExpression?(expr)
    }
}
