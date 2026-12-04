import AppKit

/// Alarms, timers and scheduled briefings — cron by voice.
///
/// The app already runs all day, so a JSON file of entries checked by a timer
/// beats a launchd plist: it can speak, and it can ask the AI a question.
///
/// ponytail: the Mac must be awake to fire. Nothing here schedules a wake —
/// a late entry fires as soon as the machine is back. Add
/// `IOPMSchedulePowerEvent` only if you actually want it waking the machine.
final class Scheduler {

    // MARK: - Model

    enum Repeat: String, Codable { case once, daily }

    enum Action: Codable, Equatable {
        case alarm            // ring until told to stop
        case say(String)      // speak a fixed phrase
        case ask(String)      // send a prompt to the AI, speak the reply
    }

    struct Entry: Codable, Equatable {
        var id: String = UUID().uuidString
        var fire: Date
        var repeats: Repeat
        var action: Action
    }

    /// Pending entries, soonest first. Persisted on every change.
    private(set) var entries: [Entry] = []

    /// Fires on the main thread when an entry comes due.
    var onFire: ((Entry) -> Void)?

    /// ~/HermesReading/.schedule.json — the same folder the reader and the
    /// radio favorites use.
    private var url: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("HermesReading/.schedule.json")
    }

    private var timer: Timer?

    init() {
        entries = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))) ?? []
        // 15s granularity: nobody notices an alarm a few seconds late, and a
        // per-second timer would wake the CPU 86,400 times a day for nothing.
        let t = Timer(timeInterval: 15, target: self, selector: #selector(tick),
                      userInfo: nil, repeats: true)
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: - Entries

    @discardableResult
    func add(fire: Date, repeats: Repeat, action: Action) -> Entry {
        let entry = Entry(fire: fire, repeats: repeats, action: action)
        entries.append(entry)
        entries.sort { $0.fire < $1.fire }
        save()
        return entry
    }

    /// Drop every pending entry. "Cancel the alarm" with nothing else set is
    /// the common case, and picking one out by voice needs names we don't have.
    func cancelAll() {
        entries = []
        save()
    }

    /// Drop one entry. The window has an id to name; the voice does not, which
    /// is why "cancel the alarm" is still all-or-nothing.
    func remove(id: String) {
        entries.removeAll { $0.id == id }
        save()
    }

    /// What a scheduled briefing asks. A prompt, not code, so it is one
    /// string to edit rather than a feature to rewrite. Also the preset the
    /// Schedule window's "briefing" kind adds — one definition, two front doors.
    static let briefingPrompt =
        "Good morning. Give me a short spoken briefing: today's date, the weather "
        + "where I am, and anything on my mind from our recent conversations. "
        + "Keep it under a hundred words."

    /// One entry as one phrase — "a daily briefing at 8:00 AM", "an alarm at
    /// 7:00 AM tomorrow". summary() speaks it joined, the Schedule window draws
    /// it one per row: same words in both places, so what she says and what the
    /// window shows cannot disagree.
    static func describe(_ entry: Entry) -> String {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        let when = Calendar.current.isDateInToday(entry.fire)
            ? f.string(from: entry.fire)
            : "\(f.string(from: entry.fire)) \(Calendar.current.isDateInTomorrow(entry.fire) ? "tomorrow" : DateFormatter.localizedString(from: entry.fire, dateStyle: .medium, timeStyle: .none))"
        let what: String
        switch entry.action {
        case .alarm: what = "alarm"
        case .say(let t): what = "reminder to \(t)"
        case .ask: what = "briefing"
        }
        return "\(entry.repeats == .daily ? "a daily " : "")\(what) at \(when)"
    }

    /// Spoken summary of what's set: "7:00 AM alarm, and a daily briefing at 8:00 AM."
    func summary() -> String {
        guard !entries.isEmpty else { return "Nothing is scheduled." }
        return "You have " + entries.map(Self.describe).joined(separator: ", and ") + "."
    }

    // MARK: - Firing

    @objc private func tick() {
        let now = Date()
        var due: [Entry] = []
        entries = entries.compactMap { e in
            guard e.fire <= now else { return e }
            due.append(e)
            guard e.repeats == .daily else { return nil }
            // Roll forward past every missed day (asleep over a weekend) so a
            // daily entry fires once, not once per day it slept through.
            // A nil date used to fall back to `now`, and `now <= now` never
            // ends — the timer callback then hung the main thread.
            var next = e
            var steps = 0
            while next.fire <= now {
                steps += 1
                guard steps < 4000,
                      let rolled = Calendar.current.date(byAdding: .day, value: 1, to: next.fire),
                      rolled > next.fire else { return nil }
                next.fire = rolled
            }
            return next
        }
        if !due.isEmpty {
            entries.sort { $0.fire < $1.fire }
            save()
            due.forEach { onFire?($0) }
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Ringing

    private var ringer: NSSound?

    /// True while an alarm is sounding — "stop" then means the bell, not the
    /// pending list.
    var isRinging: Bool { ringer != nil }

    /// Ring until told to stop. A system sound: no asset to ship, and it is
    /// already at a sane volume.
    func ring() {
        guard ringer == nil else { return }
        let sound = NSSound(contentsOfFile: "/System/Library/Sounds/Sosumi.aiff", byReference: true)
        sound?.loops = true
        sound?.play()
        ringer = sound
    }

    func stopRinging() {
        ringer?.stop()
        ringer = nil
    }
}

/// Spoken time phrases → a fire date. Deliberately a small grammar: relative
/// minutes/hours, a clock time with optional am/pm, "tomorrow", and weekday
/// names. Anything else returns nil and falls through to the AI.
///
/// Standalone (no AppKit, no Scheduler) so `test_schedule.swift` can compile
/// it on its own.
enum ScheduleTime {

    /// Parse a phrase like "7:30 am", "in 10 minutes", "every day at 7",
    /// "tomorrow at 6 am", "monday at 9". `now` is injectable for the tests.
    static func parse(_ phrase: String, now: Date = Date(),
                      calendar: Calendar = .current) -> (fire: Date, daily: Bool)? {
        var s = phrase.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;:'\""))
            .replacingOccurrences(of: "  +", with: " ", options: .regularExpression)

        var daily = false
        for prefix in ["every day at ", "every day ", "daily at ", "daily "] where s.hasPrefix(prefix) {
            daily = true
            s = String(s.dropFirst(prefix.count))
            break
        }
        if s.hasPrefix("at ") { s = String(s.dropFirst(3)) }

        // "in 10 minutes" / "in an hour" — a timer. Never repeats.
        if s.hasPrefix("in ") {
            let rest = String(s.dropFirst(3))
            if rest == "half an hour" || rest == "half an hr" {
                return (now.addingTimeInterval(1800), false)
            }
            if rest == "an hour and a half" {
                return (now.addingTimeInterval(5400), false)
            }
            let parts = rest.split(separator: " ").map(String.init)
            guard parts.count >= 2, let n = number(parts[0]) else { return nil }
            let unit = parts[1]
            let seconds: Double
            if unit.hasPrefix("sec") { seconds = n
            } else if unit.hasPrefix("min") { seconds = n * 60
            } else if unit.hasPrefix("hour") || unit.hasPrefix("hr") { seconds = n * 3600
            } else { return nil }
            return (now.addingTimeInterval(seconds), false)
        }

        // Optional day prefix: "tomorrow at 7", "monday at 9".
        var dayOffset = 0
        var weekday: Int?
        if s.hasPrefix("tomorrow") {
            dayOffset = 1
            s = String(s.dropFirst("tomorrow".count))
        } else if let (name, index) = weekdays.first(where: { s.hasPrefix($0.0) }) {
            weekday = index
            s = String(s.dropFirst(name.count))
        }
        s = s.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("at ") { s = String(s.dropFirst(3)) }

        guard let (hour, minute) = clock(s) else { return nil }

        var comps = calendar.dateComponents([.year, .month, .day], from: now)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        guard var date = calendar.date(from: comps) else { return nil }
        if let weekday {
            // Next occurrence of that weekday, today included if still ahead.
            var add = (weekday - calendar.component(.weekday, from: date) + 7) % 7
            if add == 0 && date <= now { add = 7 }
            date = calendar.date(byAdding: .day, value: add, to: date) ?? date
        } else if dayOffset > 0 {
            date = calendar.date(byAdding: .day, value: dayOffset, to: date) ?? date
        } else if date <= now {
            // A time already past today means the next one — "set an alarm for
            // 7" at 9pm is tomorrow morning, not an alarm that never rings.
            date = calendar.date(byAdding: .day, value: 1, to: date) ?? date
        }
        return (date, daily)
    }

    /// "7", "7:30", "7 am", "7:30pm", "19:05" → (hour, minute) in 24h.
    private static func clock(_ text: String) -> (Int, Int)? {
        var s = text.replacingOccurrences(of: " o'clock", with: "")
            .trimmingCharacters(in: .whitespaces)
        // "7 p.m." needs its dots removed, but "7.30" is a clock, not a
        // sentence. Strip the meridian first, then turn a dotted time into
        // a colon, and only then drop leftover periods.
        for (raw, repl) in [("a.m.", "am"), ("p.m.", "pm"), ("a.m", "am"), ("p.m", "pm")] {
            s = s.replacingOccurrences(of: raw, with: repl)
        }
        if let range = s.range(of: #"(\d{1,2})\.(\d{2})"#, options: .regularExpression) {
            let swapped = s[range].replacingOccurrences(of: ".", with: ":")
            s.replaceSubrange(range, with: swapped)
        }
        s = s.replacingOccurrences(of: ".", with: "")
        var pm: Bool?
        for suffix in ["am", "pm"] where s.hasSuffix(suffix) {
            pm = suffix == "pm"
            s = String(s.dropLast(2)).trimmingCharacters(in: .whitespaces)
            break
        }
        let parts = s.split(separator: ":", maxSplits: 1).map(String.init)
        guard let h = parts.first.flatMap({ Int($0) ?? number($0).map { Int($0) } }), (0...23).contains(h)
        else { return nil }
        var minute = 0
        if parts.count == 2 {
            guard let m = Int(parts[1]), (0...59).contains(m) else { return nil }
            minute = m
        }
        var hour = h
        if let pm {
            guard (1...12).contains(h) else { return nil }
            hour = pm ? (h == 12 ? 12 : h + 12) : (h == 12 ? 0 : h)
        }
        return (hour, minute)
    }

    /// Digits, or the number words the recogniser sometimes writes out.
    private static func number(_ word: String) -> Double? {
        if let n = Double(word) { return n }
        return words[word]
    }

    private static let words: [String: Double] = [
        "a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11,
        "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40,
        "forty-five": 45, "fortyfive": 45, "sixty": 60, "half": 0.5,
    ]

    /// Calendar weekday numbers (Sunday = 1).
    private static let weekdays: [(String, Int)] = [
        ("sunday", 1), ("monday", 2), ("tuesday", 3), ("wednesday", 4),
        ("thursday", 5), ("friday", 6), ("saturday", 7),
    ]
}
