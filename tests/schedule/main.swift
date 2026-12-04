// Self-check for the spoken time grammar and the scheduler's voice commands.
//
//   swiftc -o /tmp/test_schedule tests/schedule/main.swift \
//       Widget/Sources/Scheduler.swift Widget/Sources/VoiceCommands.swift \
//       Widget/Sources/SpeechMatch.swift Widget/Sources/FocusTime.swift \
//       && /tmp/test_schedule
//
// No framework: asserts and a main, the same as the Python tests next door.
// It lives in its own directory because top-level code only compiles in a
// file called main.swift.
import Foundation

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "UTC")!

/// Fixed "now": Wednesday 2026-08-12, 09:00 UTC.
let now = cal.date(from: DateComponents(year: 2026, month: 8, day: 12, hour: 9))!

func parts(_ d: Date) -> (Int, Int, Int, Int) {
    let c = cal.dateComponents([.month, .day, .hour, .minute], from: d)
    return (c.month!, c.day!, c.hour!, c.minute!)
}

func check(_ phrase: String, _ expect: (Int, Int, Int, Int), daily: Bool = false) {
    guard let (fire, isDaily) = ScheduleTime.parse(phrase, now: now, calendar: cal) else {
        fatalError("no match: \(phrase)")
    }
    assert(parts(fire) == expect, "\(phrase) → \(parts(fire)), wanted \(expect)")
    assert(isDaily == daily, "\(phrase) daily=\(isDaily)")
}

// Clock times. 09:00 now, so 7am is tomorrow and 7pm is today.
check("7 am", (8, 13, 7, 0))
check("at 7:30 am", (8, 13, 7, 30))
check("7 p.m.", (8, 12, 19, 0))
check("7.30 pm", (8, 12, 19, 30))
check("19:05", (8, 12, 19, 5))
check("19.05", (8, 12, 19, 5))
check("12 am", (8, 13, 0, 0))
check("12 pm", (8, 12, 12, 0))
check("tomorrow at 6 am", (8, 13, 6, 0))
check("friday at 9 am", (8, 14, 9, 0))
check("wednesday at 8 am", (8, 19, 8, 0))   // today already past → next week
check("every day at 7 am", (8, 13, 7, 0), daily: true)
check("daily 8:15 am", (8, 13, 8, 15), daily: true)

// Relative timers.
check("in 10 minutes", (8, 12, 9, 10))
check("in ten minutes", (8, 12, 9, 10))
check("in 2 hours", (8, 12, 11, 0))
check("in 30 seconds", (8, 12, 9, 0))
check("in half an hour", (8, 12, 9, 30))

// Nonsense falls through to the AI.
for junk in ["", "sometime", "in 10 bananas", "at 99", "at 7:99 am", "in minutes"] {
    assert(ScheduleTime.parse(junk, now: now, calendar: cal) == nil, "matched junk: \(junk)")
}

// Voice commands.
assert(VoiceCommands.match("set an alarm for 7 a.m.") == .setAlarm("7 a.m."))
assert(VoiceCommands.match("set a timer for 10 minutes") == .setAlarm("10 minutes"))
assert(VoiceCommands.match("wake me at 7") == .setAlarm("at 7"))
assert(VoiceCommands.match("remind me at 5 to call mom") == .setReminder("at 5", "call mom"))
assert(VoiceCommands.match("remind me to call mom at 5") == .setReminder("at 5", "call mom"))
assert(VoiceCommands.match("brief me every day at 7") == .setBriefing("every day at 7"))
assert(VoiceCommands.match("stop the alarm") == .cancelAlarms)
assert(VoiceCommands.match("what alarms are set") == .listAlarms)
// Still not a scheduler command.
assert(VoiceCommands.match("what time is it") == nil)
assert(VoiceCommands.match("play jazz radio") == .playRadio("jazz"))

// Spotify: the query survives, the filler doesn't.
assert(VoiceCommands.match("play some rainy day jazz on spotify") == .playSpotify("rainy day jazz"))
assert(VoiceCommands.match("play bohemian rhapsody on spotify") == .playSpotify("bohemian rhapsody"))
assert(VoiceCommands.match("find me deep focus on spotify") == .playSpotify("deep focus"))
assert(VoiceCommands.match("play the deep focus playlist") == .playSpotify("deep focus playlist"))
assert(VoiceCommands.match("pause spotify") == .pauseMedia)
// Spotify doesn't get to eat the neighbours.
assert(VoiceCommands.match("play jazz radio") != .playSpotify("jazz radio"))
assert(VoiceCommands.match("play music") == .resumeMedia)
assert(VoiceCommands.match("what is spotify") == nil)

print("ok")
