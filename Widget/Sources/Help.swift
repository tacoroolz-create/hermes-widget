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

        **⌥Space** summons her from anywhere — it shows the chat and puts the \
        cursor in it without a trip to the menu bar. If another launcher \
        already owns that combination, nothing happens; the menu still works.

        Clicking the sprite opens the chat. When she has something to say on \
        her own, it arrives as a speech bubble beside her; clicking the bubble \
        opens the chat at that message.

        **Who is answering**

        **Backend** picks the agent, **Profile** picks which Hermes install \
        answers, **Set Up Model…** is where you paste an API key or point her \
        at a local Ollama, and **Working Folder…** bounds what Claude Code may \
        touch. \
        Switching any of them reloads the page, and the transcript lives only \
        in memory, so it is lost. Say what matters before you switch. \
        *"Switch to Hermes"* / *"use Claude"* does the same thing by voice.

        *Hermes API.* The default. She talks to your own Hermes gateway on \
        localhost — nothing goes to a cloud service that your gateway does not \
        send itself. There is nothing to configure if Hermes is installed the \
        usual way: the first message starts `hermes gateway run` for the \
        active profile if nothing is already listening, and waits up to thirty \
        seconds for it. The key comes from `API_SERVER_KEY` in that profile's \
        `.env`, the port and model from its `config.yaml`.

        If the first message hangs or comes back empty, it is one of three \
        things: `hermes` is not on the path (it is looked for in \
        *~/.local/bin*, Homebrew, then `PATH` — set `HERMES_BIN` to point at \
        it), the profile has no `API_SERVER_KEY`, or a gateway for a *different* \
        profile is already holding the port. To aim her at a gateway somewhere \
        else entirely — another machine, a tunnel, a shared box — set \
        `HERMES_API_URL` before launching. That pins the upstream: no gateway \
        is started for you and the **Profile** menu no longer decides anything.

        *Profiles.* **Profile** lists *default* — your *~/.hermes* — plus every \
        directory under *~/.hermes/profiles*. Each has its own home, key, port, \
        model and memory, so switching profiles switches everything about who \
        she is upstream. Make a new one with Hermes itself; the menu picks it \
        up without a restart.

        *Claude Code.* Choosing **Claude** hands the conversation to the \
        `claude` CLI running on this machine — your Claude subscription, your \
        tools, your files. Install Claude Code and make sure `claude` is in \
        *~/.local/bin*, Homebrew, or `PATH`; if it is missing, the first \
        message says so instead of failing silently. The CLI is started on the \
        first message and kept alive, so the session and its context survive \
        between messages.

        Set **Working Folder…** before you use it. That directory is where \
        Claude Code runs and what it reads and writes, and it starts at your \
        home folder, which is almost never what you want — point it at one \
        project. It runs with permission prompts bypassed, which is what makes \
        a spoken request work at all, and is exactly why the folder matters.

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
        voice server — Kokoro or anything else with an OpenAI-shaped \
        `/v1/audio/speech`, or Voicebox — and the voices it offers join the \
        **Voice** submenu alongside the system ones. A cold model can take a \
        minute for the first line; if the server does not answer, she falls \
        back to the system voice rather than going quiet.
        • **Endpoints…** is where those two addresses live alongside the \
        command that starts each server, and the model server's as well. A \
        command typed there is run when she needs it and stopped when Hermes \
        quits, so nothing has to be started in a terminal first — and one \
        already listening on the address is left alone rather than started \
        twice.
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

        Some phrases are menu actions and never reach the AI. They are matched \
        after the wake word is stripped, so it is *"Hey Hermes, go quiet"*. \
        Everything not listed here or below is sent as a message.

        • Windows: *"go quiet"* / *"hide"* / *"hide yourself"* puts the sprite \
        away, *"come back"* / *"show yourself"* brings her back.
        • *"stop talking"* / *"be quiet"* cuts off the reply she is speaking \
        now, without turning anything off.
        • *"open settings"* / *"voice settings"*, *"open help"* / *"help"*.
        • *"reload chat"* / *"reload"* rebuilds the page; *"restart hermes"* \
        relaunches the app. Plain *"restart"* is left for the AI, since it is \
        just as likely to be part of a question.
        • *"stop listening"* / *"turn voice off"*, and *"start listening"* / \
        *"turn voice on"*.
        • *"voice replies only"* / *"voice only"* / *"background mode on"*, and \
        *"show windows"* / *"background mode off"*.
        • *"switch to hermes"* / *"use claude"* changes backend. It has to be \
        exactly that shape — *"use the hermes api key"* is a question, and is \
        treated as one.

        **Reading**

        **Add Reading File…** copies text and Markdown files into \
        *~/HermesReading*; **Reading List…** shows what is in there and how far \
        in you are. Then *"read me widget notes"* starts her reading it aloud, \
        a paragraph at a time, matching the name loosely enough that you do not \
        have to say the extension. *"Read widget notes"* works the same way; \
        *"read"* on its own goes to the AI.

        While she reads: *"pause"* / *"pause reading"*, *"resume"* / *"continue \
        reading"*, *"back up"* / *"go back"*, *"skip ahead"* / *"next \
        paragraph"*, *"bookmark"* / *"save my place"*, *"stop reading"*. These \
        want the whole phrase and nothing else — a pause in the middle of a \
        sentence about pausing is not a command. Your place is saved per file, \
        so starting the same one again picks up where you left off.

        **Music and radio**

        *"pause the music"* (or the podcast), *"play music"* to resume, *"next \
        track"* / *"skip song"*, *"previous track"*, *"what's playing"* / *"what \
        song is this"* — these drive Music or Spotify, whichever is open. The \
        first one triggers a one-time automation permission prompt, which is \
        normal; deny it and they quietly do nothing until you allow it in \
        System Settings → Privacy & Security → Automation.

        *"play rainy day jazz on spotify"* — anything of the form *play X on \
        spotify*, plus *"play the X playlist"* — searches Spotify and starts \
        the best match in the desktop app, playlists included. Needs keys \
        first: menu bar → *Spotify Keys…*, which explains where to get the \
        free pair. It searches the public catalog, so editorial and public \
        playlists are fair game but your own saved ones are not — those belong \
        to your account, and nothing here logs into it.

        *"play jazz radio"* — anything of the form *play X radio*, with an \
        optional *some* — searches the public radio-browser.info directory for \
        that tag and plays the most popular match. If nothing matches the tag \
        it searches station names instead, so *"play plaza one radio"* finds \
        the station by name. That search leaves your \
        machine; nothing else about the station commands does. *"next station"* \
        walks the rest of the results, *"stop the radio"* ends it, *"save this \
        station"* keeps it, after which *"play radio"* on its own starts from \
        your saved ones and *"what station is this"* names the current one.

        **Alarms, timers and briefings**

        *"set an alarm for 7 a.m."*, *"set a timer for ten minutes"*, *"wake me \
        at 6:30"*. Times can be a clock time, *in N minutes/hours*, *tomorrow \
        at 7*, a weekday (*friday at 9*), or *every day at 7* for one that \
        repeats. A clock time already past today means tomorrow.

        *"remind me at 5 to call mom"* speaks the reminder back to you at the \
        time — the errand can also come first: *"remind me to call mom at 5"*. \
        *"brief me every day at 7"* asks the AI for a morning briefing and \
        speaks the answer.

        *"what alarms are set"* lists them. *"stop the alarm"* silences a \
        ringing one; said when nothing is ringing, it cancels everything \
        pending. She has to be running and the Mac awake to ring — a schedule \
        missed while asleep fires as soon as the machine is back.

        **Odds and ends**

        **Character** swaps who she is, art and all — and each character keeps \
        her own voice, so the **Voice** submenu is named for whoever is on \
        screen. **New Character from Image…** builds a whole character from one \
        picture of them on a plain backdrop: eight expressions, an idle \
        animation and a portrait, in about a minute. It needs Pillow \
        (`python3 -m pip install --user Pillow`) and a backdrop colour they are \
        not wearing — magenta is usually safe. **Import** and **Export \
        Character Folder** move one between Macs; a character is just a folder, \
        and **Reveal Characters Folder** opens where yours live.

        **Sprite Size** scales her. **Launch at Login** starts her with the \
        machine. **Check for Updates…** does what it says, when this build was \
        made with an update feed. **Reload Chat** rebuilds the page when it \
        gets stuck; **Restart Hermes** relaunches the whole app, proxy and all, \
        for when it is stuck deeper than that.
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
