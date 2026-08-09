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
final class Voice: NSObject, AVSpeechSynthesizerDelegate {
    /// A complete spoken command, wake word already stripped.
    var onCommand: ((String) -> Void)?

    private let synth = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    /// Only used when a specific output device is chosen — see `route`.
    private let output = AVAudioEngine()
    private var player: AVAudioPlayerNode?
    private var queued = 0
    private var written = false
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
            // The device is bound to the engine's input unit at start, so the
            // only way to change it is to put the engine down and pick it up.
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
        var device = device
        if let unit = output.outputNode.audioUnit {
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                 kAudioUnitScope_Global, 0, &device,
                                 UInt32(MemoryLayout<AudioDeviceID>.size))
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
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        synth.stopSpeaking(at: .immediate)
        stopOutput()
        speaking = false
    }

    private func listen() {
        guard !engine.isRunning else { return }
        let input = engine.inputNode
        // Has to happen before the format is read: the format is the device's.
        if !inputUID.isEmpty, var device = AudioDevice.id(uid: inputUID, input: true),
           let unit = input.audioUnit {
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                 kAudioUnitScope_Global, 0, &device,
                                 UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { return refuse("No microphone is available.") }

        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self, !self.speaking else { return }
            self.request?.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            return refuse(error.localizedDescription)
        }
        restartTask()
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
            guard let self, self.engine.isRunning else { return }
            self.restartTask()
        }
    }

    private func heard(_ transcript: String) {
        guard let command = Self.command(in: transcript) else {
            // Nobody is talking to her. Keep a room full of conversation from
            // growing the transcript without bound.
            if transcript.count > 400 { restartTask() }
            return
        }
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

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        speaking = true
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        doneSpeaking()
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        doneSpeaking()
    }

    private func doneSpeaking() {
        speaking = false
        // Whatever half-word was mid-flight when she started talking is stale.
        if engine.isRunning { restartTask() }
    }
}
