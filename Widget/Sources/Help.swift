import AppKit

/// The Help window.
///
/// Everything the app can do is behind one menu bar icon, and none of it
/// announces itself — a wake word, a hotkey and a working folder are all
/// invisible until someone is told they exist. The text lives here rather than
/// in a bundled file so there is nothing to keep in sync in build.sh; it is a
/// page long, and README.md remains the place for anything longer.
final class HelpWindow: NSWindowController {
    static let text = """
        **Hermes**

        She lives in the menu bar. Everything below is in that menu, or in \
        her right-click menu — they are the same menu.

        **Chatting**

        **Show Chat** opens the conversation window; **Show Sprite** puts her \
        on the desktop, where she reacts to what is being said. Drag her \
        anywhere; **Reset Position** brings her back if she ends up on a \
        monitor that no longer exists. **Open in Browser** is the same chat in \
        a normal tab.

        **Who is answering**

        **Backend** picks the agent — the Hermes API, or Claude Code running \
        locally. **Profile** picks which Hermes install answers. **Working \
        Folder** is the directory Claude Code is allowed to read and write in; \
        it starts at your home folder, which is usually not what you want.

        Switching either one reloads the page, and the transcript lives only \
        in memory, so it is lost. Say what matters before you switch.

        **Voice**

        **Voice Chat** turns listening on. Say *"Hey Hermes"* and whatever \
        follows is sent as a message; her reply is spoken back. **Voice \
        Settings…** is where to go when that does not work — it shows the \
        microphone level, the transcript, and whether the wake word matched, \
        which is the only way to tell those three failures apart.

        In that panel:

        • **Microphone** and the **Speaker** submenu pick the devices. A \
        Bluetooth speaker often advertises a microphone it does not have.
        • **Wake word** is whatever the recogniser hears reliably. If the \
        transcript is right but she never answers, your name for her is being \
        spelled some other way — copy what you see and paste it here.
        • **Transcribe by** is empty for Apple's on-device recogniser. To use \
        another one, paste its address: any service with an OpenAI-shaped \
        transcription endpoint works, such as \
        `http://127.0.0.1:8000/v1/audio/transcriptions`. Audio then leaves \
        this app for that address — nowhere else, and nothing leaves at all \
        while this is empty.
        • **Speak with** is empty for the system synthesiser. Point it at a \
        Voicebox server and its cloned voices join the **Voice** submenu \
        alongside the system ones. A cold model can take a minute for the \
        first line; if the server does not answer, she falls back to the \
        system voice rather than going quiet.
        • **End of speech** is how long a pause finishes a command. Sentences \
        being cut in half means raise it.
        • **Thinking gap** is extra grace between the wake word and your first \
        word, for when you summon her before knowing what to ask.
        • **Noise gate** ignores anything quieter than the line you set. Watch \
        the meter and put it above the room but below your voice. It is off by \
        default, except when a speech service is transcribing, where it is \
        what marks the end of a sentence.
        • The checkboxes: ticks when listening starts and stops, mood sounds \
        in place of her reading emoji names aloud, and pausing music while she \
        listens and speaks.

        **Talking to her**

        Say *"hold on"* and she waits instead of sending — the pause to think \
        stops being the end of your sentence. Finish with *"over"* or *"go \
        ahead"* and it sends at once, without waiting out the delay.

        **Voice Replies Only** keeps her voice and takes away the windows: \
        commands are heard and answered aloud, but no chat, no bubble, no \
        sprite reaction. The replies are still in the chat log to read later.

        **Spoken commands**

        Some phrases are menu actions and never reach the AI: *"go quiet"*, \
        *"come back"*, *"stop talking"*, *"open settings"*, *"open help"*, \
        *"reload chat"*, *"restart hermes"*, *"stop listening"*, *"voice \
        replies only"*, *"show windows"*, and *"switch to hermes"* / *"use \
        claude"*. Everything else is a message.

        **Reading**

        **Add Reading File…** copies text and Markdown files into \
        *~/HermesReading*; **Reading List…** shows what is in there and how far \
        in you are. Then *"read me widget notes"* starts her reading it aloud, \
        a paragraph at a time, matching the name loosely enough that you do not \
        have to say the extension.

        While she reads: *"pause"*, *"resume"*, *"back up"*, *"skip ahead"*, \
        *"bookmark"*, *"stop reading"*. Your place is saved per file, so \
        starting the same one again picks up where you left off.

        **Music and radio**

        *"pause the music"*, *"next track"*, *"what's playing"* — these drive \
        Music or Spotify, whichever is open. The first one triggers a one-time \
        permission prompt, which is normal.

        *"play jazz radio"* searches a directory of internet stations and plays \
        the most popular match; *"next station"* walks the rest of the results. \
        *"save this station"* keeps it, after which *"play radio"* starts from \
        your saved ones and *"what station is this"* names the current one.

        **Odds and ends**

        **Character** swaps who she is, art and all. **Sprite Size** scales \
        her. **Launch at Login** starts her with the machine. **Reload Chat** \
        rebuilds the page when it gets stuck; **Restart Hermes** relaunches the \
        whole app, proxy and all, for when it is stuck deeper than that.
        """

    convenience init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Hermes Help"
        self.init(window: window)

        let text = NSTextView()
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 20, height: 20)
        // Inline markdown only. The block-level parser turns headings into
        // presentation *intents* and leaves the drawing to whoever asks — which
        // here would be us, writing a stylesheet for one window. Bold headings
        // and bulleted dashes read fine and cost nothing.
        if let parsed = try? NSAttributedString(
            markdown: Self.text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                           failurePolicy: .returnPartiallyParsedIfPossible)) {
            let styled = NSMutableAttributedString(attributedString: parsed)
            styled.addAttribute(.foregroundColor, value: NSColor.labelColor,
                                range: NSRange(location: 0, length: styled.length))
            text.textStorage?.setAttributedString(styled)
        } else {
            text.string = Self.text
        }

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        text.autoresizingMask = [.width]
        window.contentView = scroll
        window.center()
    }
}
