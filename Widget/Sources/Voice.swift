import AppKit
import AVFoundation
import Speech

/// Voice mode: say "Hey Hermes", whatever follows becomes a message, and her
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

    private let synth = AVSpeechSynthesizer()
    /// Only used when a specific output device is chosen — see `route`.
    private let output = AVAudioEngine()
    private var player: AVAudioPlayerNode?
    private var queued = 0
    private var written = false
    private var watchdog: Timer?
    private let session = AVCaptureSession()
    private let audio = AVCaptureAudioDataOutput()
    private let captureQueue = DispatchQueue(label: "hermes.voice.capture")
    /// Proof the microphone is live: silence still arrives as buffers.
    private var heardAudio = false
    private let recognizer = SFSpeechRecognizer(locale: Locale.current)
        ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Fires when she has stopped hearing new words — that is what ends a command.
    private var endOfSpeech: Timer?
    private var pending: String?
    /// Her own voice comes back through the microphone. Nothing is transcribed
    /// while she is talking.
    private var speaking = false

    override init() {
        super.init()
        synth.delegate = self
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

    /// Empty means the system default voice.
    var voiceIdentifier: String {
        get { UserDefaults.standard.string(forKey: "voice.id") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "voice.id") }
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
    func speak(_ text: String, force: Bool = false) {
        guard enabled || force else { return }
        let clean = Self.plain(text)
        guard !clean.isEmpty else { return }
        synth.stopSpeaking(at: .immediate)
        // ponytail: a hard cap, not a summariser. A reply that pastes a log file
        // is a ten minute monologue otherwise, and stopping is manual.
        let utterance = AVSpeechUtterance(string: String(clean.prefix(1200)))
        utterance.voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier)
        guard !outputUID.isEmpty, let device = AudioDevice.id(uid: outputUID, input: false) else {
            synth.speak(utterance)   // system default output
            return
        }
        route(utterance, to: device)
    }

    /// Speak into a named device.
    ///
    /// The synthesiser plays to the system default and offers no way to change
    /// that, so the speech is rendered to buffers instead and played through an
    /// engine whose output unit is pinned to the device. Nothing about the
    /// system's own default output is touched.
    private func route(_ utterance: AVSpeechUtterance, to device: AudioDeviceID) {
        stopOutput()
        speaking = true

        let player = AVAudioPlayerNode()
        self.player = player
        output.attach(player)
        do {
            try output.outputNode.auAudioUnit.setDeviceID(device)
        } catch {
            NSLog("voice: speaker could not be opened — \(error.localizedDescription)")
            return finishOutput()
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

        synth.write(utterance) { [weak self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            // The callback is not promised a queue, and everything it touches
            // here — the engine, the counters — is main-thread state.
            DispatchQueue.main.async { self?.play(pcm, on: player) }
        }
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
            output.connect(player, to: output.mainMixerNode, format: pcm.format)
            do {
                try output.start()
            } catch {
                return finishOutput()   // device gone or busy; say nothing
            }
            player.play()
        }
        queued += 1
        player.scheduleBuffer(pcm) { [weak self] in
            DispatchQueue.main.async {
                guard let self, player === self.player else { return }
                self.queued -= 1
                if self.queued == 0 && self.written { self.finishOutput() }
            }
        }
    }

    private func finishOutput() {
        stopOutput()
        doneSpeaking()
    }

    private func stopOutput() {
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
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Listening

    private func start() {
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
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        if session.isRunning { session.stopRunning() }
        synth.stopSpeaking(at: .immediate)
        stopOutput()
        speaking = false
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
        restartTask()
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
    private func restartTask() {
        endOfSpeech?.invalidate()
        pending = nil
        task?.cancel()
        request?.endAudio()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        self.request = request
        task = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async { self?.handle(result, error) }
        }
    }

    private func handle(_ result: SFSpeechRecognitionResult?, _ error: Error?) {
        if let text = result?.bestTranscription.formattedString { heard(text) }
        guard error != nil || result?.isFinal == true else { return }
        // A task ends on its own after enough silence. Rebuild it — but on a
        // delay, so a recogniser that fails immediately does not spin.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.restartTask()
        }
    }

    private func heard(_ transcript: String) {
        // Proof the microphone is live, without putting the room in the log.
        NSLog("voice: transcript, \(transcript.count) characters")
        guard let command = Self.command(in: transcript) else {
            // Nobody is talking to her. Keep a room full of conversation from
            // growing the transcript without bound.
            if transcript.count > 400 { restartTask() }
            return
        }
        if pending == nil { onWake?() }   // first partial of this command
        pending = command
        endOfSpeech?.invalidate()
        endOfSpeech = Timer.scheduledTimer(withTimeInterval: 1.4, repeats: false) { [weak self] _ in
            guard let self else { return }
            let command = self.pending ?? ""
            self.restartTask()          // clears `pending`, so read it first
            if !command.isEmpty { self.onCommand?(command) }
        }
    }

    /// Everything said after "hey hermes", or nil if she was not addressed.
    ///
    /// The recogniser spells her a dozen ways — Hermes, Hermès, Herme's, Hermez
    /// — so the second word is matched on its first four letters rather than
    /// spelled out. The *last* wake word in a transcript wins: a false start
    /// ("hey hermes — hey hermes, what time is it") should not be sent.
    static func command(in transcript: String) -> String? {
        let words = transcript.split(whereSeparator: { $0 == " " || $0.isNewline }).map(String.init)
        func bare(_ word: String) -> String {
            word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .filter { $0.isLetter }
        }
        var wake: Int?
        for i in words.indices.dropLast()
        where bare(words[i]) == "hey" && bare(words[i + 1]).hasPrefix("herm") {
            wake = i + 2
        }
        guard let start = wake else { return nil }
        return words[start...].joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
    }

    // MARK: - AVCaptureAudioDataOutputSampleBufferDelegate

    func captureOutput(_ out: AVCaptureOutput, didOutput sample: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        heardAudio = true
        // Her own voice comes back through the microphone; nothing she says is
        // transcribed. `speaking` and `request` belong to the main thread and
        // are read here without one — same looseness the audio tap had, and the
        // worst case is one buffer appended to a request that is being replaced.
        guard !speaking else { return }
        request?.appendAudioSampleBuffer(sample)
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
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        if player == nil { doneSpeaking() }
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        if player == nil { doneSpeaking() }
    }

    private func doneSpeaking() {
        speaking = false
        // Whatever half-word was mid-flight when she started talking is stale.
        if session.isRunning { restartTask() }
    }
}
