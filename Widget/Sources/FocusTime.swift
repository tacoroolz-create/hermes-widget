import Foundation

/// A focus session, parsed from speech and counted down without AppKit.
///
/// The art that plays during one is separate: `FocusFrames` is the folder
/// convention, and the sprite loads it when the files are there. This type
/// only knows how long, and what the countdown and the closing line should say.
enum FocusTime {

    struct Request: Equatable {
        var seconds: Int
        var activity: String?
    }

    /// A clear focus session: a duration, and a reason to treat it as focus
    /// rather than a timer. Timer phrasing ("set a timer for…") returns nil
    /// so the scheduler keeps it. When both are present, `conflict` is the
    /// one the confirm flow asks about.
    static func request(in text: String) -> Request? {
        guard !isTimerCommand(text), isFocusIntent(text), let seconds = duration(in: text)
        else { return nil }
        return Request(seconds: seconds, activity: activity(in: text))
    }

    /// Both a timer command and a focus session. The caller asks before
    /// choosing, instead of letting whichever parser runs first win.
    static func conflict(in text: String) -> Request? {
        guard isTimerCommand(text), mentionsFocus(text), let seconds = duration(in: text)
        else { return nil }
        return Request(seconds: seconds, activity: activity(in: text))
    }

    static func confirmPrompt(seconds: Int) -> String {
        "Did you mean a \(phrase(seconds: seconds)) focus session?"
    }

    /// "20 minutes", "1 hour", "1 hour and 30 minutes". What she says when
    /// the session ends: "It's been \(spoken)."
    static func spoken(seconds: Int) -> String {
        if seconds <= 0 { return "0 minutes" }
        if seconds % 3600 == 0 {
            let hours = seconds / 3600
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
        if seconds > 3600, seconds % 60 == 0 {
            let hours = seconds / 3600
            let minutes = (seconds % 3600) / 60
            let hour = hours == 1 ? "1 hour" : "\(hours) hours"
            let minute = minutes == 1 ? "1 minute" : "\(minutes) minutes"
            return "\(hour) and \(minute)"
        }
        if seconds % 60 == 0 {
            let minutes = seconds / 60
            return minutes == 1 ? "1 minute" : "\(minutes) minutes"
        }
        return seconds == 1 ? "1 second" : "\(seconds) seconds"
    }

    /// "20 minute" for the confirm question, matching `spoken` without the plural
    /// on a single unit when it reads better as "a 20 minute focus session".
    static func phrase(seconds: Int) -> String {
        if seconds % 3600 == 0 {
            let hours = max(1, seconds / 3600)
            return hours == 1 ? "1 hour" : "\(hours) hour"
        }
        if seconds % 60 == 0 {
            let minutes = max(1, seconds / 60)
            return minutes == 1 ? "1 minute" : "\(minutes) minute"
        }
        return "\(seconds) second"
    }

    /// mm:ss. Minutes may pass 59, so a 90 minute session reads "90:00".
    static func countdown(_ remaining: TimeInterval) -> String {
        let whole = max(0, Int(remaining.rounded(.down)))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    static func remainingSpeech(_ remaining: TimeInterval, paused: Bool) -> String {
        let whole = max(0, Int(remaining.rounded(.up)))
        let body: String
        if whole >= 3600 {
            body = spoken(seconds: whole) + " left"
        } else if whole >= 60 {
            let minutes = whole / 60
            let seconds = whole % 60
            if seconds == 0 {
                body = (minutes == 1 ? "1 minute" : "\(minutes) minutes") + " left"
            } else {
                let minute = minutes == 1 ? "1 minute" : "\(minutes) minutes"
                let second = seconds == 1 ? "1 second" : "\(seconds) seconds"
                body = "\(minute) and \(second) left"
            }
        } else {
            body = (whole == 1 ? "1 second" : "\(whole) seconds") + " left"
        }
        return paused ? "Paused, with \(body)." : "\(body.prefix(1).uppercased())\(body.dropFirst())."
    }

    // MARK: - Intent

    private static func mentionsFocus(_ text: String) -> Bool {
        for token in tokens(text) {
            if token == "focus" { return true }
            if token == "focusing" { return true }
            if token == "pomodoro" { return true }
            if SpeechMatch.sameSound(token, "focus") { return true }
        }
        return false
    }

    private static func isFocusIntent(_ text: String) -> Bool {
        if mentionsFocus(text) { return true }
        if text.contains("i need to spend") || text.contains("i need to take") { return true }
        if text.contains("i need to study") || text.contains("i need to work for")
            || text.contains("i need to read for") { return true }
        for cue in ["study for ", "studying for ", "read for ", "reading for ",
                    "work for ", "working for "] where text.contains(cue) {
            return true
        }
        return false
    }

    /// Phrases the scheduler already owns. A focus request that also looks
    /// like one of these is a conflict, not a silent steal.
    private static func isTimerCommand(_ text: String) -> Bool {
        for prefix in ["set a timer", "set the timer", "set timer",
                       "set an alarm", "set the alarm", "set alarm",
                       "wake me", "remind me"] where text.hasPrefix(prefix) {
            return true
        }
        return text.contains(" timer") || text.hasPrefix("timer")
    }

    private static let activities: Set<String> = [
        "reading", "studying", "study", "working", "work", "writing", "coding",
        "homework", "drawing", "practicing", "practice",
    ]

    private static func activity(in text: String) -> String? {
        let words = tokens(text)
        if let last = words.last, activities.contains(last) { return canonical(last) }
        if text.hasPrefix("i need to ") {
            let verb = String(text.dropFirst("i need to ".count).split(separator: " ").first ?? "")
            if verb != "spend", verb != "take", activities.contains(verb) { return canonical(verb) }
        }
        return nil
    }

    private static func canonical(_ word: String) -> String {
        switch word {
        case "studying": return "study"
        case "working": return "work"
        case "practicing": return "practice"
        default: return word
        }
    }

    // MARK: - Duration

    /// The first duration in the sentence. Fixed phrases ("half an hour") win
    /// over a bare number so "half" is not read as 0.5 of the next word.
    static func duration(in text: String) -> Int? {
        let fixed: [(String, Int)] = [
            ("an hour and a half", 5400),
            ("one hour and a half", 5400),
            ("half an hour", 1800),
            ("half hour", 1800),
            ("an hour", 3600),
            ("one hour", 3600),
            ("a minute", 60),
            ("one minute", 60),
        ]
        var best: (at: String.Index, seconds: Int)?
        for (phrase, seconds) in fixed {
            guard let range = text.range(of: phrase) else { continue }
            if best == nil || range.lowerBound < best!.at {
                best = (range.lowerBound, seconds)
            }
        }
        let words = tokens(text)
        var searchFrom = text.startIndex
        for (index, word) in words.enumerated() {
            guard let start = text.range(of: word, range: searchFrom..<text.endIndex)?.lowerBound
            else { continue }
            searchFrom = text.index(start, offsetBy: word.count, limitedBy: text.endIndex) ?? text.endIndex
            guard let seconds = counted(words, at: index), best == nil || start < best!.at
            else { continue }
            best = (start, seconds)
        }
        return best?.seconds
    }

    private static func counted(_ words: [String], at index: Int) -> Int? {
        guard let value = number(words[index]) else { return nil }
        var total = value
        var unitAt = index + 1
        if index + 2 < words.count, let extra = number(words[index + 1]),
           extra < 10, value >= 20, value.truncatingRemainder(dividingBy: 10) == 0 {
            total += extra
            unitAt = index + 2
        }
        guard unitAt < words.count else { return nil }
        let unit = words[unitAt]
        if unit.hasPrefix("hour") { return Int(total * 3600) }
        if unit.hasPrefix("min") { return Int(total * 60) }
        if unit.hasPrefix("sec") { return Int(total) }
        return nil
    }

    private static func number(_ word: String) -> Double? {
        if let value = Double(word) { return value }
        return numberWords[word]
    }

    private static let numberWords: [String: Double] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20,
        "twenty-five": 25, "thirty": 30, "forty": 40, "forty-five": 45,
        "fifty": 50, "sixty": 60, "ninety": 90,
    ]

    private static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
    }
}

/// Elapsed time for one session. Pausing freezes `accumulated`; the live
/// interval only grows while `runningSince` is set.
struct FocusClock: Equatable {
    var duration: TimeInterval
    private(set) var accumulated: TimeInterval = 0
    private(set) var runningSince: Date?

    var isRunning: Bool { runningSince != nil }

    mutating func start(at now: Date) {
        accumulated = 0
        runningSince = now
    }

    mutating func pause(at now: Date) {
        guard let since = runningSince else { return }
        accumulated += max(0, now.timeIntervalSince(since))
        runningSince = nil
    }

    mutating func resume(at now: Date) {
        guard runningSince == nil else { return }
        runningSince = now
    }

    func elapsed(at now: Date) -> TimeInterval {
        let live = runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0
        return accumulated + live
    }

    func remaining(at now: Date) -> TimeInterval {
        max(0, duration - elapsed(at: now))
    }

    func finished(at now: Date) -> Bool {
        isRunning && remaining(at: now) <= 0
    }
}

/// Vera's focus animation, as it ships in `characters/vera/focus/`.
///
/// The cells are the same 296×444 RGBA PNGs as one cell of `idle_strip.png`,
/// framed the way `neutral.png` sits in the 256×384 sprite box (contain,
/// center bottom, feet near y=432). 296×444 and 256×384 are both 2:3, so the
/// whole cell — lounge included, about x=30…287 — maps inside the window
/// and is not cropped on the sides.
///
///     characters/vera/focus/manifest.json
///     characters/vera/focus/intro/intro_000.png … intro_072.png   (once)
///     characters/vera/focus/loop/loop_000.png  … loop_059.png    (loop)
///     characters/vera/focus/outro/outro_000.png … outro_060.png  (once)
///
/// `manifest.json` names the rate (12 fps) and which sequence loops. A missing
/// folder or a PNG that will not decode leaves her in the normal pose with
/// the countdown still running. `intro`'s last frame is `loop`'s first, and
/// `outro`'s last frame is the neutral pose.
enum FocusFrames {
    static let cellWidth = 296
    static let cellHeight = 444
    static let fps = 12.0
    static let sequences = ["intro", "loop", "outro"]

    struct Manifest: Equatable {
        var fps: Double
        var cellWidth: Int
        var cellHeight: Int
        var introCount: Int
        var loopCount: Int
        var outroCount: Int
        var introLoops: Bool
        var loopLoops: Bool
        var outroLoops: Bool
    }

    struct Clip {
        var fps: Double
        var intro: [URL]
        var loop: [URL]
        var outro: [URL]
        var hasFrames: Bool { !intro.isEmpty || !loop.isEmpty || !outro.isEmpty }
        static let empty = Clip(fps: FocusFrames.fps, intro: [], loop: [], outro: [])
    }

    static func directory(artwork: URL) -> URL {
        artwork.appendingPathComponent("focus", isDirectory: true)
    }

    /// What to play for this character. Missing art is an empty clip.
    static func load(artwork: URL) -> Clip {
        let root = directory(artwork: artwork)
        let manifest = (try? Data(contentsOf: root.appendingPathComponent("manifest.json")))
            .flatMap(manifest(from:))
        return Clip(fps: manifest?.fps ?? fps,
                    intro: frames(in: root.appendingPathComponent("intro", isDirectory: true)),
                    loop: frames(in: root.appendingPathComponent("loop", isDirectory: true)),
                    outro: frames(in: root.appendingPathComponent("outro", isDirectory: true)))
    }

    static func manifest(from data: Data) -> Manifest? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sequences = json["sequences"] as? [String: Any]
        else { return nil }
        func count(_ name: String) -> Int {
            (sequences[name] as? [String: Any])?["frames"] as? Int ?? 0
        }
        func loops(_ name: String) -> Bool {
            (sequences[name] as? [String: Any])?["loop"] as? Bool ?? false
        }
        let cell = json["cell"] as? [Int] ?? []
        return Manifest(fps: json["fps"] as? Double ?? fps,
                        cellWidth: cell.count == 2 ? cell[0] : cellWidth,
                        cellHeight: cell.count == 2 ? cell[1] : cellHeight,
                        introCount: count("intro"),
                        loopCount: count("loop"),
                        outroCount: count("outro"),
                        introLoops: loops("intro"),
                        loopLoops: loops("loop"),
                        outroLoops: loops("outro"))
    }

    /// Frame files in `directory`, in play order. A missing directory is empty.
    static func frames(in directory: URL) -> [URL] {
        let found = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? []
        return found.filter { index(of: $0.lastPathComponent) != nil }
            .sorted { index(of: $0.lastPathComponent)! < index(of: $1.lastPathComponent)! }
    }

    /// `intro_000.png`, `loop_059.png`, `frame_0001.png`, or `000.png`.
    /// The number is the play order, zero-based in the shipped set.
    static func index(of filename: String) -> Int? {
        let stem = URL(fileURLWithPath: filename).deletingPathExtension()
            .lastPathComponent.lowercased()
        let digits: Substring
        if let mark = stem.lastIndex(of: "_") {
            digits = stem[stem.index(after: mark)...]
        } else {
            digits = Substring(stem)
        }
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber), let value = Int(digits)
        else { return nil }
        return value
    }
}
