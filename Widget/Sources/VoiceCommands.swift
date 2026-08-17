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
    // Web radio
    case playRadio(String)    // "play jazz radio" → genre/name; "" = play from favorites
    case stopRadio
    case nextStation
    case saveStation
    case whatStation
    // Scheduler (alarms, timers, briefings)
    case setAlarm(String)             // time phrase: "7 am", "in 10 minutes"
    case setReminder(String, String)  // time phrase, what to say
    case setBriefing(String)          // time phrase; asks the AI and speaks the reply
    case cancelAlarms
    case listAlarms
}

enum VoiceCommands {
    /// Match spoken text (wake word already stripped) to a command.
    /// Returns nil when the text should go to the AI as a normal message.
    static func match(_ text: String) -> VoiceCommand? {
        let s = normalize(text)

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
            // --- Web radio ---
            "play radio": .playRadio(""),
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

        // --- Spotify ---
        // "play X on spotify", "find X on spotify", "play the X playlist".
        // Runs before radio and media so "play some jazz on spotify" isn't
        // eaten by the generic "play music" contains check further down.
        if let q = spotifyQuery(s) { return .playSpotify(q) }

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
            if tail.hasSuffix(" radio") {
                let genre = String(tail.dropLast(" radio".count)).trimmingCharacters(in: .whitespaces)
                if !genre.isEmpty { return .playRadio(genre) }
            }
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
            || s.contains("pause podcast") || s.contains("pause the podcast") {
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

    /// Pull a Spotify search query out of a phrase, or nil if it isn't one.
    ///
    /// Two shapes count: anything ending in "on spotify" (the explicit ask),
    /// and "play the X playlist" (unambiguous enough on its own — nothing else
    /// here plays playlists). The leading verb and filler words are stripped so
    /// what reaches the search API is the thing the user actually named.
    private static func spotifyQuery(_ s: String) -> String? {
        var body = s
        if let range = body.range(of: " on spotify", options: .backwards) {
            body = String(body[body.startIndex..<range.lowerBound])
        } else if body.hasPrefix("play ") && body.hasSuffix(" playlist") {
            // Keep the word "playlist" — it steers the search toward one.
        } else {
            return nil
        }

        for prefix in ["play some ", "play the ", "play me ", "play ", "put on the ",
                       "put on ", "start the ", "start ", "search spotify for ",
                       "search for ", "find me ", "find "] where body.hasPrefix(prefix) {
            body = String(body.dropFirst(prefix.count))
            break
        }
        body = body.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))
        return body.isEmpty ? nil : body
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
}