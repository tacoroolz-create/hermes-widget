import AppKit

/// Voice chat settings, with the microphone shown live.
///
/// Wake-word listening fails silently by nature: nothing happens, and there is
/// no way to tell a dead microphone from a mis-heard name from a pause that
/// ended the sentence too early. This panel puts all three on screen at once —
/// a level meter fed by the same buffers the recogniser gets, the transcript it
/// makes of them, and whether the wake word matched.
final class VoiceSettingsController: NSWindowController, NSWindowDelegate {
    private let voice: Voice
    private let meter = NSLevelIndicator()
    private let peak = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let transcript = NSTextField(wrappingLabelWithString: "")
    private let matched = NSTextField(labelWithString: "")
    private let onSwitch = NSButton(checkboxWithTitle: "Voice chat on", target: nil, action: nil)
    private let wakeField = NSTextField(string: "")
    private let sttField = NSTextField(string: "")
    private let ttsField = NSTextField(string: "")
    private let ttsLabel = NSTextField(wrappingLabelWithString: "")
    private let delay = NSSlider()
    private let delayLabel = NSTextField(labelWithString: "")
    private let earconsSwitch = NSButton(checkboxWithTitle: "Play ticks when listening starts and stops",
                                         target: nil, action: nil)
    private let expressionSwitch = NSButton(checkboxWithTitle: "Play mood sounds with expressions",
                                            target: nil, action: nil)
    private let duckSwitch = NSButton(checkboxWithTitle: "Pause music while listening/speaking",
                                       target: nil, action: nil)
    private let gap = NSSlider()
    private let gapLabel = NSTextField(labelWithString: "")
    private let idle = NSSlider()
    private let idleLabel = NSTextField(labelWithString: "")
    private let floor = NSSlider()
    private let floorLabel = NSTextField(labelWithString: "")
    private let sttLabel = NSTextField(wrappingLabelWithString: "")
    private let microphone = NSPopUpButton()
    /// Level decays rather than dropping to zero between buffers, so the meter
    /// reads like a meter instead of flickering.
    private var level: Float = 0
    private var tick: Timer?

    init(voice: Voice) {
        self.voice = voice
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 10),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Voice Chat"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        super.init(window: panel)
        panel.delegate = self
        panel.contentView = build()
        panel.setContentSize(panel.contentView!.fittingSize)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() -> NSView {
        onSwitch.target = self
        onSwitch.action = #selector(toggleOn)

        microphone.target = self
        microphone.action = #selector(pickMicrophone)

        wakeField.placeholderString = Voice.defaultWake
        wakeField.target = self
        wakeField.action = #selector(setWake)
        wakeField.delegate = nil

        sttField.placeholderString = "On-device (Apple)"
        sttField.target = self
        sttField.action = #selector(setSpeechURL)

        ttsField.placeholderString = "System synthesiser (Apple)"
        ttsField.target = self
        ttsField.action = #selector(setVoiceboxURL)

        meter.levelIndicatorStyle = .continuousCapacity
        meter.minValue = 0
        meter.maxValue = 1
        meter.warningValue = 0.85
        meter.criticalValue = 0.97
        meter.controlSize = .large

        // Decibels, because the ear and the meter's own readout are both in
        // them. The bottom of the travel is the gate off, not a -60 dB gate.
        floor.minValue = Self.floorOff
        floor.maxValue = -20
        floor.target = self
        floor.action = #selector(setFloor)

        delay.minValue = 0.5
        delay.maxValue = 4
        delay.target = self
        delay.action = #selector(setDelay)

        earconsSwitch.target = self
        earconsSwitch.action = #selector(toggleEarcons)

        expressionSwitch.target = self
        expressionSwitch.action = #selector(toggleExpressionSounds)

        duckSwitch.target = self
        duckSwitch.action = #selector(toggleDuckMedia)

        // 0 = off, up to 10s of thinking room before the first word.
        gap.minValue = 0
        gap.maxValue = 10
        gap.target = self
        gap.action = #selector(setGap)

        // 0 = never; 13 ticks over 0–120s give whole 10s steps, with the left
        // edge ("never") mirroring the thinking-gap knob's "off" stop.
        idle.minValue = 0
        idle.maxValue = 120
        idle.numberOfTickMarks = 13
        idle.allowsTickMarkValuesOnly = true
        idle.target = self
        idle.action = #selector(setIdle)

        transcript.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        transcript.textColor = .secondaryLabelColor
        transcript.lineBreakMode = .byTruncatingHead
        transcript.maximumNumberOfLines = 3
        for label in [sttLabel, ttsLabel] {
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
        }
        status.font = .systemFont(ofSize: 11)
        peak.font = .systemFont(ofSize: 11)
        peak.textColor = .secondaryLabelColor
        matched.font = .systemFont(ofSize: 11)

        func row(_ label: String, _ control: NSView) -> NSView {
            let name = NSTextField(labelWithString: label)
            name.alignment = .right
            name.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            name.widthAnchor.constraint(equalToConstant: 130).isActive = true
            let stack = NSStackView(views: [name, control])
            stack.orientation = .horizontal
            stack.alignment = .firstBaseline
            return stack
        }

        let hint = NSTextField(wrappingLabelWithString: """
            Speak normally: the meter should move well past a quarter and the \
            transcript should fill in. If the meter moves but the transcript \
            stays empty, the recogniser is not getting the language it needs. \
            If the transcript is right but she never answers, her name is being \
            spelled some other way — change the wake word to what you see below.
            """)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [
            onSwitch,
            row("Microphone", microphone),
            row("Wake word", wakeField),
            row("Transcribe by", sttField),
            sttLabel,
            row("Speak with", ttsField),
            ttsLabel,
            row("End of speech", delay),
            delayLabel,
            earconsSwitch,
            expressionSwitch,
            duckSwitch,
            row("Thinking gap", gap),
            gapLabel,
            row("Conversation idle timeout", idle),
            idleLabel,
            row("Noise gate", floor),
            floorLabel,
            NSBox(),
            row("Level", meter),
            peak,
            status,
            transcript,
            matched,
            hint,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        for view in [meter, delay, floor, gap, idle, microphone, wakeField, sttField, sttLabel,
                     ttsField, ttsLabel, hint, transcript] {
            view.widthAnchor.constraint(equalToConstant: 250).isActive = true
        }
        stack.widthAnchor.constraint(equalToConstant: 380).isActive = true
        return stack
    }

    // MARK: - Live

    override func showWindow(_ sender: Any?) {
        refresh()
        voice.onLevel = { [weak self] value in
            guard let self else { return }
            self.level = max(value, self.level)   // decayed by the tick
        }
        voice.onTranscript = { [weak self] text, command in
            guard let self else { return }
            self.transcript.stringValue = text.isEmpty ? "—" : text
            if let command {
                self.matched.stringValue = "Wake word heard → “\(command)”"
                self.matched.textColor = .systemGreen
            } else {
                self.matched.stringValue = "No wake word in that"
                self.matched.textColor = .secondaryLabelColor
            }
        }
        tick = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.animate()
        }
        NSApp.activate(ignoringOtherApps: true)   // an accessory app is never frontmost
        super.showWindow(sender)
        window?.orderFrontRegardless()   // activation may be refused; this is not
    }

    func windowWillClose(_ note: Notification) {
        voice.onLevel = nil
        voice.onTranscript = nil
        tick?.invalidate()
        tick = nil
    }

    private func animate() {
        // Mostly cosmetic, but the status line below is not: voice mode can
        // turn itself off (no microphone, no on-device model), and the panel
        // has to stop claiming it is listening when it does.
        level *= 0.8
        meter.floatValue = min(1, level * 4)   // speech sits near 0.1–0.25 RMS
        peak.stringValue = level > 0.001
            ? String(format: "%.0f dB", 20 * log10(Double(level)))
            : "—"
        if onSwitch.state == .on && !voice.enabled { refresh() }
        let gated = voice.noiseFloor > 0 && level < voice.noiseFloor
        status.stringValue = voice.enabled
            ? (gated ? "Below the gate — ignored."
                     : (level > 0.002 ? "Hearing you." : "Listening — silence."))
            : "Voice chat is off."
        status.textColor = voice.enabled ? .labelColor : .secondaryLabelColor
    }

    /// Everything that is read from preferences rather than pushed at us.
    private func refresh() {
        onSwitch.state = voice.enabled ? .on : .off
        wakeField.stringValue = voice.wakeWord
        sttField.stringValue = voice.speechURL
        sttLabel.stringValue = voice.speechURL.isEmpty
            ? "Apple's on-device recogniser. For another one — Voicebox, "
            + "whisper.cpp, anything with an OpenAI-shaped transcription "
            + "endpoint — paste its address, e.g. "
            + "http://127.0.0.1:8000/v1/audio/transcriptions"
            : "Sent to that address one sentence at a time. The noise gate "
            + "below is what decides where a sentence ends, so leave it on."
        ttsField.stringValue = voice.voiceboxURL
        ttsLabel.stringValue = voice.voiceboxURL.isEmpty
            ? "macOS speaks her replies. For another voice — Kokoro, Voicebox, "
            + "anything speaking either shape — paste that server's address, "
            + "e.g. http://127.0.0.1:8021, then pick the voice under the menu "
            + "bar icon ▸ Voice. Endpoints… can start the server for you."
            : (voice.voiceboxProfile == nil && voice.speechVoice == nil
               ? "Reachable, but no voice from it is chosen — pick one under "
               + "the menu bar icon ▸ Voice, or her replies stay in the system voice."
               : "Replies are generated there. The first one after that server "
               + "starts can take a while: the model has to load.")
        delay.doubleValue = voice.endOfSpeechDelay
        delayLabel.stringValue =
            String(format: "A pause of %.1fs ends a command.", voice.endOfSpeechDelay)
        earconsSwitch.state = voice.earcons ? .on : .off
        expressionSwitch.state = voice.expressionSounds ? .on : .off
        duckSwitch.state = voice.duckMedia ? .on : .off
        gap.doubleValue = voice.thinkingGap
        showGap()
        idle.doubleValue = voice.conversationIdle
        showIdle()
        floor.doubleValue = Self.decibels(voice.noiseFloor)
        showFloor()
        microphone.removeAllItems()
        microphone.addItem(withTitle: "System Default")
        microphone.lastItem?.representedObject = ""
        for device in AudioDevice.list(input: true) {
            microphone.addItem(withTitle: device.name)
            microphone.lastItem?.representedObject = device.uid
        }
        let chosen = voice.inputUID
        microphone.selectItem(at: microphone.itemArray.firstIndex {
            $0.representedObject as? String == chosen
        } ?? 0)
    }

    // MARK: - Actions

    @objc private func toggleOn() {
        voice.enabled = onSwitch.state == .on
        refresh()
    }

    @objc private func pickMicrophone() {
        voice.inputUID = microphone.selectedItem?.representedObject as? String ?? ""
        refresh()
    }

    @objc private func setWake() {
        voice.wakeWord = wakeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        refresh()
    }

    @objc private func setVoiceboxURL() {
        voice.voiceboxURL = ttsField.stringValue
        refresh()
    }

    @objc private func setSpeechURL() {
        voice.speechURL = sttField.stringValue
        refresh()
    }

    /// The slider's floor position means off. Below that the gate is a
    /// microphone that hears nothing, which is not a setting anyone wants.
    private static let floorOff = -60.0

    private static func decibels(_ rms: Float) -> Double {
        rms > 0 ? max(floorOff, 20 * log10(Double(rms))) : floorOff
    }

    private func showFloor() {
        let db = floor.doubleValue
        floorLabel.stringValue = db <= Self.floorOff
            ? "Off — everything the microphone hears is transcribed."
            : String(format: "Quieter than %.0f dB is ignored. Watch the meter: "
                     + "put this above the room, below your voice.", db)
    }

    @objc private func setFloor() {
        let db = floor.doubleValue
        voice.noiseFloor = db <= Self.floorOff ? 0 : Float(pow(10, db / 20))
        showFloor()
    }

    @objc private func setDelay() {
        voice.endOfSpeechDelay = delay.doubleValue
        delayLabel.stringValue =
            String(format: "A pause of %.1fs ends a command.", voice.endOfSpeechDelay)
    }

    @objc private func toggleEarcons() {
        voice.earcons = earconsSwitch.state == .on
    }

    @objc private func toggleExpressionSounds() {
        voice.expressionSounds = expressionSwitch.state == .on
    }

    @objc private func toggleDuckMedia() {
        voice.duckMedia = duckSwitch.state == .on
    }

    @objc private func setGap() {
        voice.thinkingGap = gap.doubleValue
        showGap()
    }

    @objc private func setIdle() {
        voice.conversationIdle = idle.doubleValue
        showIdle()
    }

    private func showIdle() {
        idleLabel.stringValue = idle.doubleValue <= 0
            ? "Never — the conversation stays open until you say \"goodbye\"."
            : String(format: "%.0fs of silence ends the conversation.", idle.doubleValue)
    }

    private func showGap() {
        gapLabel.stringValue = gap.doubleValue <= 0
            ? "Off — the wake word and the sentence run together."
            : String(format: "%.0fs of quiet after the wake word before timing starts.", gap.doubleValue)
    }
}
