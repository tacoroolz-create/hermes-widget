import Foundation

/// Spoken commands that map to menu actions before reaching the AI.
///
/// The recogniser is good enough for short phrases, so matching is simple:
/// normalize (lowercase, trim, collapse spaces), then exact-first, contains
/// second. No Levenshtein, no phonetic fuzz — just a phrase table.
enum VoiceCommand: Equatable {
    case switchBackend(String)    // "hermes" or "claude"
    case hideSprite
    case showSprite
    case stopTalking
    case openSettings
    case openHelp
    case reloadChat
    case restart
    case voiceOff
    case voiceOn
    case backgroundOn
    case backgroundOff
    /// Open a follow-up session. The string is whatever was said after the
    /// trigger ("let's talk about the weather" → "about the weather"); empty
    /// means just start listening.
    case startConversation(String)
    /// Close that session. Only matched while one is open — "goodbye" on its
    /// own is still a message.
    case endConversation
    // Reader (audiobook mode)
    case readFile(String)         // "read me X" / "read X"
    case pauseReading
    case resumeReading
    case backUp
    case skipAhead
    case bookmark
    case stopReading
    // Media control (music/podcasts)
    case pauseMedia
    case resumeMedia
    case nextTrack
    case previousTrack
    case whatPlaying
    // Spotify (search + play through the desktop app)
    case playSpotify(String)      // "play X on spotify" → search query
    case setSpotifyVolume(Int)    // "spotify volume 50" → 0…100
    // Image generation (explicit request, or accepting Vera's pending offer)
    case generateImage(String)
    case generatePendingImage
    // Web radio
    case playRadio(String)    // "play jazz radio" → genre/name; "" = play from favorites
    case stopRadio
    // Podcasts — the saved list holds them alongside stations, so these only
    // apply while one is playing.
    case nextEpisode
    case previousEpisode
    case playEpisode(Int)     // "play episode 5" → 5, counting from the newest
    case whatEpisode
    case nextStation
    case saveStation
    case whatStation
    // Scheduler (alarms, timers, briefings)
    case setAlarm(String)             // time phrase: "7 am", "in 10 minutes"
    case setReminder(String, String)  // time phrase, what to say
    case setBriefing(String)          // time phrase; asks the AI and speaks the reply
    case cancelAlarms
    case listAlarms
    // Dictionary
    case define(String)           // "what does ephemeral mean" → the word
    // Quotes
    case inspireMe                // "i need inspiration" → a Kanye line
    case relaxMe                  // "i need to relax" → a zen quote
    // Wikipedia
    case lookUp(String)           // "who is ada lovelace" → the subject
    case onThisDay                // "what happened on this day"
    // Weather
    case weather(String)          // "" = the remembered city
    // Answered on this machine — a sum, a conversion, a clock. The text is
    // already the answer: `Calc` works it out while matching, since it needs
    // nothing but the phrase and cannot fail halfway.
    case answer(String)
    // Focus session. seconds is the length; activity is optional ("reading").
    case startFocus(Int, String?)
    case stopFocus
    case pauseFocus
    case resumeFocus
    case focusLeft

    /// Whether this command means "stop".
    ///
    /// The host cancels whatever an earlier command still has in flight when
    /// one of these arrives — a definition, a quote, a station search — so the
    /// answer to something asked a second ago cannot speak over the silence
    /// just asked for. Here rather than in the dispatch switch so there is one
    /// list to keep, and one a test can read.
    var isStop: Bool {
        switch self {
        case .stopTalking, .stopReading, .stopRadio, .pauseMedia,
             .cancelAlarms, .voiceOff, .endConversation:
            return true
        default:
            return false
        }
    }
}

enum VoiceCommands {
    /// Match spoken text (wake word already stripped) to a command.
    /// Returns nil when the text should go to the AI as a normal message.
    ///
    /// `conversation` is the follow-up session. End phrases ("that's all",
    /// "goodbye") only count there — outside it they are things to say to her.
    static func match(_ text: String, conversation: Bool = false) -> VoiceCommand? {
        let s = normalize(text)

        if conversation, conversationEnds.contains(s) { return .endConversation }
        if let started = conversationStart(s) { return started }

        // Exact matches first — they are unambiguous.
        let exact: [String: VoiceCommand] = [
            "go quiet": .hideSprite,
            "come back": .showSprite,
            "show yourself": .showSprite,
            "hide yourself": .hideSprite,
            "hide": .hideSprite,
            "stop talking": .stopTalking,
            "be quiet": .stopTalking,
            "open settings": .openSettings,
            "voice settings": .openSettings,
            "open help": .openHelp,
            "help": .openHelp,
            "reload chat": .reloadChat,
            "reload": .reloadChat,
            "restart hermes": .restart,
            "turn voice off": .voiceOff,
            "stop listening": .voiceOff,
            "turn voice on": .voiceOn,
            "start listening": .voiceOn,
            "background mode on": .backgroundOn,
            "voice only": .backgroundOn,
            "voice replies only": .backgroundOn,
            "background mode off": .backgroundOff,
            "show windows": .backgroundOff,
            // --- Media control ---
            "pause music": .pauseMedia,
            "pause the music": .pauseMedia,
            "pause podcast": .pauseMedia,
            "pause spotify": .pauseMedia,
            "stop spotify": .pauseMedia,
            "stop the music": .pauseMedia,
            "stop music": .pauseMedia,
            "stop the podcast": .pauseMedia,
            "stop playing music": .pauseMedia,
            "pause the podcast": .pauseMedia,
            "play music": .resumeMedia,
            "resume music": .resumeMedia,
            "play the music": .resumeMedia,
            "play podcast": .resumeMedia,
            "play the podcast": .resumeMedia,
            "resume the podcast": .resumeMedia,
            "resume the music": .resumeMedia,
            "next track": .nextTrack,
            "skip song": .nextTrack,
            "next song": .nextTrack,
            "previous track": .previousTrack,
            "go back a track": .previousTrack,
            "what's playing": .whatPlaying,
            "what song is this": .whatPlaying,
            "what's this song": .whatPlaying,
            "generate that image": .generatePendingImage,
            "show me the picture": .generatePendingImage,
            "yes show me": .generatePendingImage,
            // --- Web radio ---
            "play radio": .playRadio(""),
            "next episode": .nextEpisode,
            "skip the episode": .nextEpisode,
            "skip episode": .nextEpisode,
            "skip this episode": .nextEpisode,
            "previous episode": .previousEpisode,
            "last episode": .previousEpisode,
            "go back an episode": .previousEpisode,
            "what episode is this": .whatEpisode,
            "stop the radio": .stopRadio,
            "stop radio": .stopRadio,
            "next station": .nextStation,
            "next radio station": .nextStation,
            "save this station": .saveStation,
            "save station": .saveStation,
            "what's playing on the radio": .whatStation,
            "what station is this": .whatStation,
            // --- Scheduler ---
            "cancel the alarm": .cancelAlarms,
            "cancel alarm": .cancelAlarms,
            "cancel the alarms": .cancelAlarms,
            "cancel my alarms": .cancelAlarms,
            "stop the alarm": .cancelAlarms,
            "stop alarm": .cancelAlarms,
            "cancel the timer": .cancelAlarms,
            "what alarms are set": .listAlarms,
            "what alarms do i have": .listAlarms,
            "what's scheduled": .listAlarms,
            "what is scheduled": .listAlarms,
            "stop focus": .stopFocus,
            "stop the focus": .stopFocus,
            "end focus": .stopFocus,
            "cancel focus": .stopFocus,
            "pause focus": .pauseFocus,
            "pause the focus": .pauseFocus,
            "resume focus": .resumeFocus,
            "resume the focus": .resumeFocus,
            "continue focus": .resumeFocus,
            "how much time is left": .focusLeft,
            "how much time left": .focusLeft,
            "how's my focus": .focusLeft,
            "how much focus is left": .focusLeft,
            // --- Quotes ---
            "i need inspiration": .inspireMe,
            "i need some inspiration": .inspireMe,
            "inspire me": .inspireMe,
            "i need motivation": .inspireMe,
            "motivate me": .inspireMe,
            "i need to relax": .relaxMe,
            "i need to chill": .relaxMe,
            "help me relax": .relaxMe,
            "calm me down": .relaxMe,
            "i need to calm down": .relaxMe,
            "i need some zen": .relaxMe,
        ]
        if let cmd = exact[s] { return cmd }

        // "restart" alone is ambiguous — let the AI have it.
        if s == "restart" { return nil }

        // Backend switch: "switch to hermes", "use claude", etc.
        // Check the full phrase so "use the hermes api key" doesn't match.
        if s.hasPrefix("switch to ") || s.hasPrefix("use ") {
            let tail = s.hasPrefix("switch to ")
                ? String(s.dropFirst("switch to ".count))
                : String(s.dropFirst("use ".count))
            let backend = matchBackend(tail)
            if let backend { return .switchBackend(backend) }
        }

        // Fuzzy contains for phrases that might have filler words around them.
        // Only check phrases unlikely to appear in a real question to the AI.
        if s.contains("stop talking") { return .stopTalking }
        if s.contains("be quiet") { return .stopTalking }
        if s.contains("go quiet") { return .hideSprite }
        if s.contains("come back") { return .showSprite }

        // --- Quotes (fuzzy) ---
        // Whole phrases only: "relax" and "inspiration" on their own turn up
        // in plenty of sentences that are questions for the AI.
        if s.contains("need inspiration") || s.contains("need some inspiration")
            || s.contains("inspire me") || s.contains("need motivation")
            || s.contains("motivate me") { return .inspireMe }
        if s.contains("need to relax") || s.contains("help me relax")
            || s.contains("need to chill") || s.contains("calm me down")
            || s.contains("need to calm down") || s.contains("need some zen") {
            return .relaxMe
        }

        // --- Scheduler (fuzzy) ---
        // Before the radio/media "play" checks: none of these start with
        // "play", but the time phrases can contain anything, so match first.
        if s.contains("stop the alarm") || s.contains("cancel the alarm")
            || s.contains("cancel my alarm") || s.contains("cancel the timer") {
            return .cancelAlarms
        }
        if s.contains("what alarms") || s.contains("what's scheduled")
            || s.contains("what is scheduled") { return .listAlarms }
        // "remind me at 5 to call mom" / "remind me in 10 minutes to stretch"
        if s.hasPrefix("remind me ") {
            let tail = String(s.dropFirst("remind me ".count))
            // Split on the last " to " so "remind me at 2 to go to the bank"
            // keeps the whole errand.
            if let r = tail.range(of: " to ", options: .backwards) {
                let when = String(tail[tail.startIndex..<r.lowerBound])
                let what = String(tail[r.upperBound...])
                if !when.isEmpty, !what.isEmpty { return .setReminder(when, what) }
            }
            // Reversed: "remind me to call mom at 5" — the time trails instead.
            if tail.hasPrefix("to "),
               let r = tail.range(of: " at ", options: .backwards)
                    ?? tail.range(of: " in ", options: .backwards) {
                let what = String(tail[tail.index(tail.startIndex, offsetBy: 3)..<r.lowerBound])
                // Keep the "in"/"at" — the time parser wants it for "in 10 minutes".
                let when = String(tail[tail.index(after: r.lowerBound)...])
                if !when.isEmpty, !what.isEmpty { return .setReminder(when, what) }
            }
        }
        // "brief me at 7" / "brief me every day at 7"
        for prefix in ["brief me ", "briefing "] where s.hasPrefix(prefix) {
            let when = String(s.dropFirst(prefix.count))
            if !when.isEmpty { return .setBriefing(when) }
        }
        // "set an alarm for 7 am", "set a timer for 10 minutes", "wake me at 7"
        for prefix in ["set an alarm for ", "set the alarm for ", "set alarm for ",
                       "set a timer for ", "set the timer for ", "set timer for ",
                       "wake me up ", "wake me "] where s.hasPrefix(prefix) {
            let when = String(s.dropFirst(prefix.count))
            if !when.isEmpty { return .setAlarm(when) }
        }

        // --- Image generation ---
        // Explicit visual verbs only. Ordinary "show me the weather" or
        // "draw me a conclusion" must not become a paid image request.
        for prefix in ["generate an image of ", "generate image of ",
                       "create an image of ", "create image of ",
                       "show me a picture of ", "draw me a picture of "] where s.hasPrefix(prefix) {
            let prompt = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if !prompt.isEmpty { return .generateImage(prompt) }
        }

        // --- Dictionary ---
        if let word = defineWord(s) { return .define(word) }

        // --- Spotify ---
        // "play X on spotify", "find X on spotify", "play the X playlist".
        // Runs before radio and media so "play some jazz on spotify" isn't
        // eaten by the generic "play music" contains check further down.
        if let q = spotifyQuery(s) { return .playSpotify(q) }
        for prefix in ["set spotify volume to ", "spotify volume "] where s.hasPrefix(prefix) {
            let raw = String(s.dropFirst(prefix.count)).replacingOccurrences(of: " percent", with: "")
            if let percent = Int(raw), (0...100).contains(percent) {
                return .setSpotifyVolume(percent)
            }
        }

        // --- Web radio (fuzzy) ---
        // "play jazz radio" / "play some blues radio" → extract the genre/name
        // between "play " and " radio". Must run before the generic "play music"
        // contains check below, since "play X radio" has no overlap with music.
        if s == "play radio" { return .playRadio("") }
        if s.hasPrefix("play ") || s.hasPrefix("play some ") {
            // Strip optional "some " filler: "play some jazz radio" → "play jazz radio"
            var tail = s
            if tail.hasPrefix("play some ") {
                tail = String(tail.dropFirst("play some ".count))
            } else {
                tail = String(tail.dropFirst("play ".count))
            }
            // " podcast" alongside " radio": both land on .playRadio, which
            // checks the saved list before it searches, and the saved list is
            // where podcasts live. "play podcast" on its own is not this — it
            // has no name in front of it, so it falls through to .resumeMedia.
            for suffix in [" radio", " podcast"] where tail.hasSuffix(suffix) {
                let name = String(tail.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { return .playRadio(name) }
            }
        }
        // --- Podcast episodes ---
        // Before the station checks: "skip the episode" has no overlap with
        // them, and "play episode 5" would otherwise be read as a station name.
        if let n = episodeNumber(s) { return .playEpisode(n) }
        if s.contains("next episode") || s.contains("skip the episode")
            || s.contains("skip this episode") { return .nextEpisode }
        if s.contains("previous episode") || s.contains("go back an episode") {
            return .previousEpisode
        }
        if s.contains("what episode is this") || s.contains("which episode is this") {
            return .whatEpisode
        }

        if s.contains("next station") || s.contains("next radio station") { return .nextStation }
        if s.contains("stop the radio") || s.contains("stop radio") { return .stopRadio }
        if s.contains("save this station") || s.contains("save station") { return .saveStation }
        if s.contains("what station is this") || s.contains("what's playing on the radio")
            || s.contains("what is playing on the radio") { return .whatStation }

        // --- Media control (fuzzy) ---
        // Phrases that might have filler words around them ("can you pause
        // the music", "what's playing right now").
        if s.contains("pause music") || s.contains("pause the music")
            || s.contains("pause podcast") || s.contains("pause the podcast")
            || s.contains("stop the music") || s.contains("stop music")
            || s.contains("stop the podcast") {
            return .pauseMedia
        }
        if s.contains("resume music") || s.contains("resume the podcast")
            || s.contains("play music") || s.contains("play the music")
            || s.contains("play podcast") {
            return .resumeMedia
        }
        if s.contains("next track") || s.contains("skip song") || s.contains("next song") {
            return .nextTrack
        }
        if s.contains("previous track") || s.contains("go back a track") {
            return .previousTrack
        }
        if s.contains("what's playing") || s.contains("what song is this")
            || s.contains("what's this song") || s.contains("what is playing") {
            return .whatPlaying
        }

        // Bare "play X" / "put on X" after radio, podcast, episode, and media
        // resume have claimed their own phrases.
        if let q = bareSpotifyQuery(s) { return .playSpotify(q) }

        // --- Reader (audiobook mode) ---
        // Check these before the generic "read me X" prefix so exact phrases win.
        if s == "pause" || s == "pause reading" { return .pauseReading }
        if s == "resume" || s == "resume reading"
            || s == "continue reading" || s == "continue my book" { return .resumeReading }
        if s == "back up" || s == "go back" { return .backUp }
        if s == "skip ahead" || s == "skip" || s == "next paragraph" { return .skipAhead }
        if s == "bookmark this" || s == "bookmark" || s == "save my place"
            || s == "bookmark it" || s == "mark my place" { return .bookmark }
        if s == "stop reading" || s == "stop the book"
            || s == "stop the reading" { return .stopReading }

        // "read me X" / "read X" → readFile(X). "read" alone is ambiguous, so it
        // does not match — let the AI have it.
        if s.hasPrefix("read me ") {
            let name = String(s.dropFirst("read me ".count))
            if !name.isEmpty { return .readFile(name) }
        }
        if s.hasPrefix("read ") {
            let tail = String(s.dropFirst("read ".count))
            // "read me" alone is not a read command — neither is "read me X"
            // (that's handled by the "read me " prefix above).
            if !tail.isEmpty, tail != "me", !tail.hasPrefix("me ") {
                return .readFile(tail)
            }
        }

        if let focus = parseFocus(s) { return focus }

        // --- Questions, last of all ---
        // These four match on a word rather than on a whole phrase — "weather",
        // "who is" — so they run after every command that names itself, or
        // "read me weather.txt" becomes a forecast.
        //
        // A sum, a conversion or a clock is worked out here and now: `Calc`
        // needs nothing but the phrase, so the answer travels in the command.
        if let text = Calc.answer(for: s) { return .answer(text) }
        if let cmd = weatherAsk(s) { return cmd }
        if s.contains("on this day") || s.contains("today in history") {
            return .onThisDay
        }
        if let subject = lookUpSubject(s) { return .lookUp(subject) }

        return nil
    }

    private static func parseFocus(_ s: String) -> VoiceCommand? {
        if s.contains("stop focus") || s.contains("stop the focus")
            || s.contains("end focus") || s.contains("end the focus")
            || s.contains("cancel focus") || s.contains("cancel the focus")
            || s == "i'm done focusing" || s == "im done focusing" {
            return .stopFocus
        }
        if s.contains("pause focus") || s.contains("pause the focus") { return .pauseFocus }
        if s.contains("resume focus") || s.contains("continue focus")
            || s.contains("resume the focus") { return .resumeFocus }
        if s.contains("how much time is left") || s.contains("how much time left")
            || s.contains("how's my focus") || s.contains("how much focus is left") {
            return .focusLeft
        }
        guard let request = FocusTime.request(in: s) else { return nil }
        return .startFocus(request.seconds, request.activity)
    }

    /// Triggers that open a follow-up session. Longer phrases first so
    /// "start a conversation" is not eaten by "start conversation".
    /// A remainder after these is the first message; the exact-only phrases
    /// below are not prefixes, so "conversation mode is broken" stays a question.
    private static let conversationPrefixes = [
        "start a conversation",
        "let's talk",
        "lets talk",
        "start conversation",
    ]
    private static let conversationExact = [
        "ongoing conversation",
        "conversation mode",
    ]
    /// Exact only, and only while a session is open. A longer sentence that
    /// happens to contain one of these is still for the AI.
    private static let conversationEnds: Set<String> = [
        "that's all", "that is all",
        "end the conversation", "end conversation",
        "stop the conversation", "stop conversation",
        "we're done", "we are done",
        "goodbye", "good bye",
    ]

    private static func conversationStart(_ s: String) -> VoiceCommand? {
        for phrase in conversationPrefixes {
            if s == phrase { return .startConversation("") }
            let prefix = phrase + " "
            if s.hasPrefix(prefix) {
                return .startConversation(String(s.dropFirst(prefix.count)))
            }
        }
        if conversationExact.contains(s) { return .startConversation("") }
        return nil
    }

    /// Normalize: lowercase, trim, collapse whitespace runs to single spaces,
    /// drop trailing punctuation. The recogniser sentence-cases and punctuates
    /// ("Play jazz radio."), and every phrase below is written without it.
    /// Curly apostrophes get straightened for the same reason ("what's").
    static func normalize(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?;:"))
    }

    /// "play episode 5" / "play episode five" / "play the fifth episode" → 5.
    /// nil when the phrase isn't asking for a numbered episode.
    ///
    /// The recogniser writes small numbers as words about as often as digits,
    /// so both have to work. `NumberFormatter` already knows every spelling,
    /// ordinals included — a hand-written table would only be shorter until it
    /// met "twenty-third".
    static func episodeNumber(_ s: String) -> Int? {
        let words = s.components(separatedBy: " ")
        guard let i = words.firstIndex(of: "episode") else { return nil }
        // The words after ("episode twenty three"), then the one before
        // ("fifth episode"). Neither being a number means this is some other
        // episode phrase — "next episode", "what episode is this" — not ours.
        //
        // Three words at most, longest first: "episode five please" has to try
        // "five please" and fail before "five" can succeed.
        var length = min(3, words.count - i - 1)
        while length >= 1 {
            let phrase = words[(i + 1)...(i + length)].joined(separator: " ")
            if let n = number(phrase), n > 0 { return n }
            // Shrink only past a word that is not itself part of a number.
            // Dropping "twelve" from "one hundred twelve" would answer 100 to
            // a question about 112, and a confidently wrong episode is worse
            // than admitting the phrase wasn't understood.
            if length > 1, number(words[i + length]) != nil { return nil }
            length -= 1
        }
        if i > 0, let n = number(words[i - 1]), n > 0 { return n }
        return nil
    }

    /// A count from digits or from English, cardinal or ordinal — `spellOut`
    /// reads "five" and "fifth" alike, and is the only style that reads either.
    ///
    /// The hyphens matter. Spelled out, "twenty three" is *two thousand and
    /// three* to `NumberFormatter` and "twenty-three" is 23, and the recogniser
    /// writes the spaces.
    private static func number(_ phrase: String) -> Int? {
        let cleaned = phrase.trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
        if let n = Int(cleaned) { return n }
        let f = NumberFormatter()
        f.numberStyle = .spellOut
        // Hyphenated only — falling back to the spaced form is exactly the
        // 2003 bug, so the phrase that fails hyphenated is not a number.
        //
        // ponytail: this reads up to ninety-nine spelled out; "one hundred
        // twelve" doesn't parse in any form and comes back nil. The recogniser
        // writes numbers that size as digits, which do parse. Write a number
        // parser only if a spoken three-word episode turns up in practice.
        return f.number(from: cleaned.replacingOccurrences(of: " ", with: "-"))?.intValue
    }

    /// Pull a Spotify search query out of a phrase, or nil if it isn't one.
    ///
    /// Two shapes count: anything ending in "on spotify" (the explicit ask),
    /// and "play the X playlist" (unambiguous enough on its own — nothing else
    /// here plays playlists). The leading verb and filler words are stripped so
    /// what reaches the search API is the thing the user actually named.
    private static func spotifyQuery(_ s: String) -> String? {
        var body = s
        if body.hasSuffix(" please") {
            body = String(body.dropLast(" please".count)).trimmingCharacters(in: .whitespaces)
        }

        let explicitSpotify: Bool
        if let range = body.range(of: " on spotify", options: .backwards) {
            body = String(body[body.startIndex..<range.lowerBound])
            explicitSpotify = true
        } else if (body.hasPrefix("play ") || body.hasPrefix("put on "))
                    && !body.hasSuffix(" radio") && !body.hasSuffix(" podcast")
                    && (body.hasSuffix(" playlist")
                        || body.hasSuffix(" album")
                        || body.contains(" playlist ")
                        || body.contains(" album ")
                        || body.contains(" artist ")
                        || body.contains(" song ")
                        || body.contains(" track ")
                        || body.contains(" by ")) {
            explicitSpotify = false
        } else {
            return nil
        }

        let stripPrefixes = explicitSpotify
            ? ["play some ", "play the ", "play me ", "play ", "put on the ",
               "put on ", "start the ", "start ", "search spotify for ",
               "search for ", "find me ", "find ", "listen to "]
            : ["play some ", "play me ", "play ", "put on "]
        for prefix in stripPrefixes where body.hasPrefix(prefix) {
            body = String(body.dropFirst(prefix.count))
            break
        }
        if !explicitSpotify, body.hasPrefix("the "),
           !body.hasPrefix("the album "), !body.hasPrefix("the artist "),
           !body.hasPrefix("the song "), !body.hasPrefix("the track "),
           !body.hasPrefix("the playlist ") {
            body = String(body.dropFirst(4))
        }
        body = body.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))
        return body.isEmpty ? nil : body
    }

    /// Bare "play <artist/song/album>" when no radio/podcast/episode/media
    /// rule claimed the phrase.
    private static func bareSpotifyQuery(_ s: String) -> String? {
        var body = s
        if body.hasSuffix(" please") {
            body = String(body.dropLast(" please".count)).trimmingCharacters(in: .whitespaces)
        }
        guard body.hasPrefix("play ") || body.hasPrefix("put on ") else { return nil }
        for prefix in ["play some ", "play me ", "play ", "put on "] where body.hasPrefix(prefix) {
            body = String(body.dropFirst(prefix.count))
            break
        }
        body = body.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))
        guard !body.isEmpty else { return nil }
        if body.hasPrefix("episode ") || body.contains(" episode") { return nil }
        let blocked: Set<String> = [
            "music", "the music", "podcast", "the podcast", "radio", "the radio",
            "a game", "games", "around", "along", "it", "this", "that", "back"
        ]
        if blocked.contains(body) { return nil }
        if let last = SpeechMatch.tokens(body).last {
            if SpeechMatch.sameSound(last, "radio")
                || SpeechMatch.sameSound(last, "podcast")
                || SpeechMatch.sameSound(last, "spotify")
                || (SpeechMatch.tokens(body).count <= 2 && SpeechMatch.sameSound(last, "music")) {
                return nil
            }
        }
        return body
    }

    /// A weather question, with the city if one was named.
    ///
    /// The city trails "in", which nothing else in a weather question uses, so
    /// one backwards search covers every way of asking it — whatever follows
    /// the last "in" is the place. No "in" at all means the remembered one.
    private static func weatherAsk(_ s: String) -> VoiceCommand? {
        let asks = ["weather", "temperature", "how hot is it", "how cold is it",
                    "is it raining", "it like outside"]
        guard asks.contains(where: { s.contains($0) }) else { return nil }
        if let r = s.range(of: " in ", options: .backwards) {
            let city = String(s[r.upperBound...])
                .trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))
            if !city.isEmpty { return .weather(city) }
        }
        return .weather("")
    }

    /// Pull the subject out of an encyclopedia question, or nil if it isn't one.
    ///
    /// Deliberately narrow. "Who is X" is nearly always a person with a page;
    /// bare "what is X" is not — it is how half of all questions to the AI
    /// begin, and a lead paragraph is a worse answer than a conversation for
    /// most of them. So: people, and the three ways of asking outright.
    private static func lookUpSubject(_ s: String) -> String? {
        var body = s
        if let r = body.range(of: " on wikipedia", options: .backwards) {
            body = String(body[body.startIndex..<r.lowerBound])
        }
        guard let stripped = strip(["who is ", "who was ", "who's ", "who are ",
                                    "who were ", "tell me about ", "look up ",
                                    "wikipedia "], from: body)
        else { return nil }
        let subject = stripped.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))
        // A pronoun, or anything about her, is a conversation and not a
        // lookup. Five words is the ceiling: past that it is a sentence, and
        // Wikipedia has no article called a sentence.
        guard !subject.isEmpty, !pronouns.contains(subject),
              !subject.hasPrefix("your "), subject.split(separator: " ").count <= 5
        else { return nil }
        return subject
    }

    /// Pull the word out of a definition question, or nil if it isn't one.
    ///
    /// Two shapes: "what does X mean" and "define X". One word only — the
    /// dictionary holds headwords, not phrases, so "what does machine learning
    /// mean" and "what does that mean" stay with the AI, where a real answer
    /// lives; a failed lookup in their place would be a worse reply than none.
    private static func defineWord(_ s: String) -> String? {
        var body = s
        if let r = s.range(of: " mean", options: .backwards),
           s[r.lowerBound...] == " mean" || s[r.lowerBound...] == " means" {
            body = String(s[s.startIndex..<r.lowerBound])
            guard let stripped = strip(["what does the word ", "what does ",
                                        "what's ", "what is "], from: body)
            else { return nil }
            body = stripped
        } else {
            guard let stripped = strip(["define the word ", "define ",
                                        "what's the definition of ",
                                        "what is the definition of ",
                                        "the definition of ", "definition of "], from: body)
            else { return nil }
            body = stripped
        }
        body = body.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))
        guard !body.isEmpty, !body.contains(" "), !pronouns.contains(body) else { return nil }
        return body
    }

    /// Words that pass the one-word test but mean "the thing you just said".
    /// A dictionary entry for "that" is never the answer to "what does that
    /// mean" — the AI has the context that question is about.
    private static let pronouns: Set<String> = [
        "it", "that", "this", "these", "those", "he", "she", "they", "them",
        "everything", "anything", "something", "all", "any",
        // "Who are you" is the one lookup she must never do.
        "you", "your", "yours", "me", "my", "i", "we", "us",
    ]

    /// Drop the first matching prefix, or nil when none of them fit.
    private static func strip(_ prefixes: [String], from s: String) -> String? {
        for p in prefixes where s.hasPrefix(p) { return String(s.dropFirst(p.count)) }
        return nil
    }

    /// Match "hermes" or "claude" from the tail of a switch/use phrase.
    /// Exact match only (after stripping punctuation) so "use the hermes
    /// api key" doesn't hijack the backend — it isn't a switch command.
    private static func matchBackend(_ tail: String) -> String? {
        let clean = tail.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))
        switch clean {
        case "hermes": return "hermes"
        case "claude": return "claude"
        default: return nil
        }
    }

    /// Exact phrases the harness walks. `match` is still the authority —
    /// this list is the same table, so a phrase that falls out of `match`
    /// fails the harness.
    static var registeredPhrases: [(capability: String, phrase: String, command: VoiceCommand)] {
        phraseBook
    }

    static func capability(of command: VoiceCommand) -> String {
        switch command {
        case .switchBackend, .hideSprite, .showSprite, .stopTalking, .openSettings,
             .openHelp, .reloadChat, .restart, .voiceOff, .voiceOn, .backgroundOn,
             .backgroundOff, .startConversation, .endConversation:
            return "session"
        case .readFile, .pauseReading, .resumeReading, .backUp, .skipAhead,
             .bookmark, .stopReading:
            return "reader"
        case .pauseMedia, .resumeMedia, .nextTrack, .previousTrack, .whatPlaying:
            return "media"
        case .playSpotify, .setSpotifyVolume:
            return "spotify"
        case .generateImage, .generatePendingImage:
            return "image"
        case .playRadio, .stopRadio, .nextEpisode, .previousEpisode, .playEpisode,
             .whatEpisode, .nextStation, .saveStation, .whatStation:
            return "radio"
        case .setAlarm, .setReminder, .setBriefing, .cancelAlarms, .listAlarms:
            return "scheduler"
        case .define:
            return "dictionary"
        case .inspireMe, .relaxMe:
            return "quotes"
        case .lookUp, .onThisDay:
            return "wiki"
        case .weather:
            return "weather"
        case .answer:
            return "calc"
        case .startFocus, .stopFocus, .pauseFocus, .resumeFocus, .focusLeft:
            return "focus"
        }
    }

    /// Sure match, or one close mishearing worth confirming. Nil means the
    /// words are a sentence for the model. `match` stays the exact path,
    /// including the follow-up session flag; this only adds the politeness
    /// strip and the "did you mean" step.
    static func resolve(_ text: String) -> IntentResolution? {
        let s = prepare(text)
        if let cmd = match(s) {
            if case .setAlarm = cmd, let clash = FocusTime.conflict(in: s) {
                return confirm(.startFocus(clash.seconds, clash.activity),
                               FocusTime.confirmPrompt(seconds: clash.seconds))
            }
            return IntentResolution(decision: .act, command: cmd, prompt: "",
                                    capability: capability(of: cmd))
        }
        if let fuzzy = fuzzyPhrase(s) { return fuzzy }
        if let clash = FocusTime.conflict(in: s) {
            return confirm(.startFocus(clash.seconds, clash.activity),
                           FocusTime.confirmPrompt(seconds: clash.seconds))
        }
        return fuzzyTemplate(s)
    }

    static func isYes(_ text: String) -> Bool {
        ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "do it",
         "please", "confirm", "go ahead"].contains(prepare(text))
    }

    static func isNo(_ text: String) -> Bool {
        ["no", "nope", "cancel", "never mind", "stop", "don't"].contains(prepare(text))
    }

    /// Normalize, then drop a leading politeness and a trailing "please".
    static func prepare(_ text: String) -> String {
        var t = normalize(text)
        let leading = ["please ", "can you ", "could you ", "would you ", "will you ",
                       "hey ", "ok ", "okay "]
        var progress = true
        while progress {
            progress = false
            for prefix in leading where t.hasPrefix(prefix) {
                t.removeFirst(prefix.count)
                progress = true
            }
        }
        if t.hasSuffix(" please") { t.removeLast(" please".count) }
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static func fuzzyPhrase(_ s: String) -> IntentResolution? {
        var best: (phrase: String, command: VoiceCommand, score: Double)?
        var second = 0.0
        for row in phraseBook {
            let score = SpeechMatch.phraseScore(s, row.phrase)
            if score > (best?.score ?? 0) {
                second = best?.score ?? 0
                best = (row.phrase, row.command, score)
            } else if score > second {
                second = score
            }
        }
        guard let best, best.score >= 0.84 else { return nil }
        if best.score - second < 0.05, second >= 0.84 { return nil }
        let decision: IntentResolution.Decision = best.score >= 0.94 ? .act : .confirm
        return IntentResolution(decision: decision, command: best.command,
                                prompt: "Did you mean \(best.phrase)?",
                                capability: capability(of: best.command))
    }

    private static func fuzzyTemplate(_ s: String) -> IntentResolution? {
        if let hit = fuzzyRadio(s) { return hit }
        if let hit = fuzzySpotify(s) { return hit }
        if let hit = fuzzyRead(s) { return hit }
        if let hit = fuzzyAlarm(s) { return hit }
        return nil
    }

    private static func confirm(_ command: VoiceCommand, _ prompt: String) -> IntentResolution {
        IntentResolution(decision: .confirm, command: command, prompt: prompt,
                         capability: capability(of: command))
    }

    private static func fuzzyRadio(_ s: String) -> IntentResolution? {
        var tokens = SpeechMatch.tokens(s)
        guard let first = tokens.first, SpeechMatch.sameSound(first, "play") else { return nil }
        if tokens.count >= 2, tokens[1] == "some" { tokens.remove(at: 1) }
        guard let last = tokens.last, last != "radio", SpeechMatch.sameSound(last, "radio")
        else { return nil }
        let genre = tokens.dropFirst().dropLast().joined(separator: " ")
        guard !genre.isEmpty else { return nil }
        return confirm(.playRadio(genre), "Did you mean play \(genre) radio?")
    }

    private static func fuzzySpotify(_ s: String) -> IntentResolution? {
        let tokens = SpeechMatch.tokens(s)
        guard tokens.count >= 3 else { return nil }
        let prev = tokens[tokens.count - 2]
        let last = tokens[tokens.count - 1]
        guard prev == "on", last != "spotify", SpeechMatch.sameSound(last, "spotify")
        else { return nil }
        let rebuilt = tokens.dropLast().joined(separator: " ") + " spotify"
        guard let query = spotifyQuery(rebuilt) else { return nil }
        return confirm(.playSpotify(query), "Did you mean play \(query) on Spotify?")
    }

    private static func fuzzyRead(_ s: String) -> IntentResolution? {
        let tokens = SpeechMatch.tokens(s)
        guard tokens.count >= 3, tokens[1] == "me",
              tokens[0] != "read", SpeechMatch.sameSound(tokens[0], "read")
        else { return nil }
        let name = tokens.dropFirst(2).joined(separator: " ")
        guard !name.isEmpty else { return nil }
        return confirm(.readFile(name), "Did you mean read me \(name)?")
    }

    private static func fuzzyAlarm(_ s: String) -> IntentResolution? {
        var tokens = SpeechMatch.tokens(s)
        guard tokens.first == "set",
              let idx = tokens.firstIndex(where: {
                  $0 != "alarm" && $0 != "timer"
                      && (SpeechMatch.sameSound($0, "alarm") || SpeechMatch.sameSound($0, "timer"))
              })
        else { return nil }
        let word = tokens[idx]
        let canonical = SpeechMatch.sameSound(word, "timer")
            && !SpeechMatch.sameSound(word, "alarm") ? "timer" : "alarm"
        tokens[idx] = canonical
        guard let cmd = match(tokens.joined(separator: " ")) else { return nil }
        let spoken = canonical == "timer" ? "set a timer" : "set an alarm"
        return confirm(cmd, "Did you mean \(spoken)?")
    }

    private static let phraseBook: [(capability: String, phrase: String, command: VoiceCommand)] = [
        ("session", "go quiet", .hideSprite),
        ("session", "come back", .showSprite),
        ("session", "show yourself", .showSprite),
        ("session", "hide yourself", .hideSprite),
        ("session", "hide", .hideSprite),
        ("session", "stop talking", .stopTalking),
        ("session", "be quiet", .stopTalking),
        ("session", "open settings", .openSettings),
        ("session", "voice settings", .openSettings),
        ("session", "open help", .openHelp),
        ("session", "help", .openHelp),
        ("session", "reload chat", .reloadChat),
        ("session", "reload", .reloadChat),
        ("session", "restart hermes", .restart),
        ("session", "turn voice off", .voiceOff),
        ("session", "stop listening", .voiceOff),
        ("session", "turn voice on", .voiceOn),
        ("session", "start listening", .voiceOn),
        ("session", "background mode on", .backgroundOn),
        ("session", "voice only", .backgroundOn),
        ("session", "voice replies only", .backgroundOn),
        ("session", "background mode off", .backgroundOff),
        ("session", "show windows", .backgroundOff),
        ("media", "pause music", .pauseMedia),
        ("media", "pause the music", .pauseMedia),
        ("media", "pause podcast", .pauseMedia),
        ("media", "pause spotify", .pauseMedia),
        ("media", "stop spotify", .pauseMedia),
        ("media", "stop the music", .pauseMedia),
        ("media", "stop music", .pauseMedia),
        ("media", "stop the podcast", .pauseMedia),
        ("media", "stop playing music", .pauseMedia),
        ("media", "pause the podcast", .pauseMedia),
        ("media", "play music", .resumeMedia),
        ("media", "resume music", .resumeMedia),
        ("media", "play the music", .resumeMedia),
        ("media", "play podcast", .resumeMedia),
        ("media", "play the podcast", .resumeMedia),
        ("media", "resume the podcast", .resumeMedia),
        ("media", "resume the music", .resumeMedia),
        ("media", "next track", .nextTrack),
        ("media", "skip song", .nextTrack),
        ("media", "next song", .nextTrack),
        ("media", "previous track", .previousTrack),
        ("media", "go back a track", .previousTrack),
        ("media", "what's playing", .whatPlaying),
        ("media", "what song is this", .whatPlaying),
        ("media", "what's this song", .whatPlaying),
        ("image", "generate that image", .generatePendingImage),
        ("image", "show me the picture", .generatePendingImage),
        ("image", "yes show me", .generatePendingImage),
        ("radio", "play radio", .playRadio("")),
        ("radio", "next episode", .nextEpisode),
        ("radio", "skip the episode", .nextEpisode),
        ("radio", "skip episode", .nextEpisode),
        ("radio", "skip this episode", .nextEpisode),
        ("radio", "previous episode", .previousEpisode),
        ("radio", "last episode", .previousEpisode),
        ("radio", "go back an episode", .previousEpisode),
        ("radio", "what episode is this", .whatEpisode),
        ("radio", "stop the radio", .stopRadio),
        ("radio", "stop radio", .stopRadio),
        ("radio", "next station", .nextStation),
        ("radio", "next radio station", .nextStation),
        ("radio", "save this station", .saveStation),
        ("radio", "save station", .saveStation),
        ("radio", "what's playing on the radio", .whatStation),
        ("radio", "what station is this", .whatStation),
        ("scheduler", "cancel the alarm", .cancelAlarms),
        ("scheduler", "cancel alarm", .cancelAlarms),
        ("scheduler", "cancel the alarms", .cancelAlarms),
        ("scheduler", "cancel my alarms", .cancelAlarms),
        ("scheduler", "stop the alarm", .cancelAlarms),
        ("scheduler", "stop alarm", .cancelAlarms),
        ("scheduler", "cancel the timer", .cancelAlarms),
        ("scheduler", "what alarms are set", .listAlarms),
        ("scheduler", "what alarms do i have", .listAlarms),
        ("scheduler", "what's scheduled", .listAlarms),
        ("scheduler", "what is scheduled", .listAlarms),
        ("focus", "stop focus", .stopFocus),
        ("focus", "stop the focus", .stopFocus),
        ("focus", "end focus", .stopFocus),
        ("focus", "cancel focus", .stopFocus),
        ("focus", "pause focus", .pauseFocus),
        ("focus", "pause the focus", .pauseFocus),
        ("focus", "resume focus", .resumeFocus),
        ("focus", "resume the focus", .resumeFocus),
        ("focus", "continue focus", .resumeFocus),
        ("focus", "how much time is left", .focusLeft),
        ("focus", "how much time left", .focusLeft),
        ("focus", "how's my focus", .focusLeft),
        ("focus", "how much focus is left", .focusLeft),
        ("quotes", "i need inspiration", .inspireMe),
        ("quotes", "i need some inspiration", .inspireMe),
        ("quotes", "inspire me", .inspireMe),
        ("quotes", "i need motivation", .inspireMe),
        ("quotes", "motivate me", .inspireMe),
        ("quotes", "i need to relax", .relaxMe),
        ("quotes", "i need to chill", .relaxMe),
        ("quotes", "help me relax", .relaxMe),
        ("quotes", "calm me down", .relaxMe),
        ("quotes", "i need to calm down", .relaxMe),
        ("quotes", "i need some zen", .relaxMe),
    ]
}

/// What `resolve` decided. `confirm` is a close mishearing: the app asks
/// before acting, and a later "yes" runs `command`.
struct IntentResolution: Equatable {
    enum Decision: Equatable { case act, confirm }
    var decision: Decision
    var command: VoiceCommand
    var prompt: String
    var capability: String
}