// The whole spoken surface, end to end: every command she answers to, said the
// way a person says it, plus the handovers between them.
//
//   swiftc -o build/interaction_test tests/interaction/main.swift \
//       Widget/Sources/VoiceCommands.swift Widget/Sources/Voice.swift \
//       Widget/Sources/AudioDevice.swift Widget/Sources/SpeechService.swift \
//       Widget/Sources/Voicebox.swift Widget/Sources/Character.swift \
//       Widget/Sources/Sprite.swift Widget/Sources/LocalServer.swift \
//       Widget/Sources/Support.swift Widget/Sources/CharacterPipeline.swift \
//       Widget/Sources/RadioController.swift Widget/Sources/Podcast.swift \
//       Widget/Sources/SpeechMatch.swift Widget/Sources/StreamList.swift \
//       Widget/Sources/Net.swift Widget/Sources/Define.swift \
//       Widget/Sources/Quotes.swift Widget/Sources/Wiki.swift \
//       Widget/Sources/Weather.swift Widget/Sources/Calc.swift \
//       && build/interaction_test
//
// tests/voice checks the matcher phrase by phrase. This one is the level
// above: the microphone's transcript in, a command out, and what happens when
// the user changes their mind halfway through something else.
//
// No microphone and no speaker here — those need a human. Everything below is
// the transcript the recogniser hands over and the state the dispatch reads.
import Foundation
import AVFoundation

var failures: [String] = []
func check(_ ok: Bool, _ what: String) {
    if !ok { failures.append(what) }
}

// The real path a sentence takes: wake word off the front, end phrase off the
// back, then the command table. Anything a step drops is nil — a message for
// the AI, not a command.
func heard(_ transcript: String) -> VoiceCommand? {
    guard let body = Voice.command(in: transcript), !body.isEmpty else { return nil }
    return VoiceCommands.match(Voice.stripEndPhrase(body))
}

// MARK: - 1. Every command, said out loud

// One line per case, written as the recogniser writes it: sentence-cased,
// punctuated, wake word attached. The exhaustive switch under the table is
// what makes this a coverage check — a new VoiceCommand case with no phrase
// here stops compiling.
let spoken: [(String, VoiceCommand)] = [
    ("Hey Mia, use Claude.", .switchBackend("claude")),
    ("Hey Mia, switch to Hermes.", .switchBackend("hermes")),
    ("Hey Mia, go quiet.", .hideSprite),
    ("Hey Mia, come back.", .showSprite),
    ("Hey Mia, stop talking.", .stopTalking),
    ("Hey Mia, open settings.", .openSettings),
    ("Hey Mia, help.", .openHelp),
    ("Hey Mia, reload chat.", .reloadChat),
    ("Hey Mia, restart Vera.", .restart),
    ("Hey Mia, stop listening.", .voiceOff),
    ("Hey Mia, start listening.", .voiceOn),
    ("Hey Mia, background mode on.", .backgroundOn),
    ("Hey Mia, show windows.", .backgroundOff),
    ("Hey Mia, read me notes.txt.", .readFile("notes.txt")),
    ("Hey Mia, pause reading.", .pauseReading),
    ("Hey Mia, continue my book.", .resumeReading),
    ("Hey Mia, back up.", .backUp),
    ("Hey Mia, skip ahead.", .skipAhead),
    ("Hey Mia, bookmark this.", .bookmark),
    ("Hey Mia, stop reading.", .stopReading),
    ("Hey Mia, pause the music.", .pauseMedia),
    ("Hey Mia, resume music.", .resumeMedia),
    ("Hey Mia, next song.", .nextTrack),
    ("Hey Mia, previous track.", .previousTrack),
    ("Hey Mia, what's playing?", .whatPlaying),
    ("Hey Mia, play Kind of Blue on Spotify.", .playSpotify("kind of blue")),
    ("Hey Mia, play jazz radio.", .playRadio("jazz")),
    ("Hey Mia, stop the radio.", .stopRadio),
    ("Hey Mia, next episode.", .nextEpisode),
    ("Hey Mia, previous episode.", .previousEpisode),
    ("Hey Mia, play episode 12.", .playEpisode(12)),
    ("Hey Mia, what episode is this?", .whatEpisode),
    ("Hey Mia, next station.", .nextStation),
    ("Hey Mia, save this station.", .saveStation),
    ("Hey Mia, what station is this?", .whatStation),
    ("Hey Mia, set a timer for 10 minutes.", .setAlarm("10 minutes")),
    ("Hey Mia, remind me at 5 to call mom.", .setReminder("at 5", "call mom")),
    ("Hey Mia, brief me every day at 7.", .setBriefing("every day at 7")),
    ("Hey Mia, cancel the alarm.", .cancelAlarms),
    ("Hey Mia, what alarms are set?", .listAlarms),
    ("Hey Mia, what does ephemeral mean?", .define("ephemeral")),
    ("Hey Mia, inspire me.", .inspireMe),
    ("Hey Mia, calm me down.", .relaxMe),
    ("Hey Mia, who is Ada Lovelace?", .lookUp("ada lovelace")),
    ("Hey Mia, what happened on this day?", .onThisDay),
    ("Hey Mia, what's the weather in Portland?", .weather("portland")),
    ("Hey Mia, what's 2 plus 2?", .answer("That's 4.")),
]

for (phrase, want) in spoken {
    check(heard(phrase) == want, "\(phrase) → \(String(describing: heard(phrase))), wanted \(want)")
}

// Coverage: which cases the table above actually reached. The switch is
// exhaustive, so a case added to VoiceCommand without a phrase here is a build
// error rather than a quiet hole.
func label(_ c: VoiceCommand) -> String {
    switch c {
    case .switchBackend: return "switchBackend"
    case .hideSprite: return "hideSprite"
    case .showSprite: return "showSprite"
    case .stopTalking: return "stopTalking"
    case .openSettings: return "openSettings"
    case .openHelp: return "openHelp"
    case .reloadChat: return "reloadChat"
    case .restart: return "restart"
    case .voiceOff: return "voiceOff"
    case .voiceOn: return "voiceOn"
    case .backgroundOn: return "backgroundOn"
    case .backgroundOff: return "backgroundOff"
    case .readFile: return "readFile"
    case .pauseReading: return "pauseReading"
    case .resumeReading: return "resumeReading"
    case .backUp: return "backUp"
    case .skipAhead: return "skipAhead"
    case .bookmark: return "bookmark"
    case .stopReading: return "stopReading"
    case .pauseMedia: return "pauseMedia"
    case .resumeMedia: return "resumeMedia"
    case .nextTrack: return "nextTrack"
    case .previousTrack: return "previousTrack"
    case .whatPlaying: return "whatPlaying"
    case .playSpotify: return "playSpotify"
    case .playRadio: return "playRadio"
    case .stopRadio: return "stopRadio"
    case .nextEpisode: return "nextEpisode"
    case .previousEpisode: return "previousEpisode"
    case .playEpisode: return "playEpisode"
    case .whatEpisode: return "whatEpisode"
    case .nextStation: return "nextStation"
    case .saveStation: return "saveStation"
    case .whatStation: return "whatStation"
    case .setAlarm: return "setAlarm"
    case .setReminder: return "setReminder"
    case .setBriefing: return "setBriefing"
    case .cancelAlarms: return "cancelAlarms"
    case .listAlarms: return "listAlarms"
    case .define: return "define"
    case .inspireMe: return "inspireMe"
    case .relaxMe: return "relaxMe"
    case .lookUp: return "lookUp"
    case .onThisDay: return "onThisDay"
    case .weather: return "weather"
    case .answer: return "answer"
    case .runCustom: return "runCustom"
    }
}

// Every label the switch can produce, written out. Compared against what the
// table reached, so the failure names the missing command rather than a count.
let everyCase = [
    "switchBackend", "hideSprite", "showSprite", "stopTalking", "openSettings",
    "openHelp", "reloadChat", "restart", "voiceOff", "voiceOn", "backgroundOn",
    "backgroundOff", "readFile", "pauseReading", "resumeReading", "backUp",
    "skipAhead", "bookmark", "stopReading", "pauseMedia", "resumeMedia",
    "nextTrack", "previousTrack", "whatPlaying", "playSpotify", "playRadio",
    "stopRadio", "nextEpisode", "previousEpisode", "playEpisode", "whatEpisode",
    "nextStation", "saveStation", "whatStation", "setAlarm", "setReminder",
    "setBriefing", "cancelAlarms", "listAlarms", "define", "inspireMe",
    "relaxMe", "lookUp", "onThisDay", "weather", "answer",
    // runCustom is deliberately absent: matching one needs a commands.json in
    // the user's own Application Support, and a test that writes there would
    // tread on the commands they made. The switch above still names it, so it
    // cannot be forgotten — only left uncovered on purpose.
]
let covered = Set(spoken.map { label($0.1) })
for name in everyCase where !covered.contains(name) {
    failures.append("no spoken phrase for \(name)")
}

// MARK: - 2. Getting her attention

// Not addressed: whatever else was said in the room is not a command.
check(heard("stop the radio") == nil, "unaddressed 'stop the radio' acted on")
check(heard("I told him mia was a courier") == nil, "a mention is not an address")
// A false start hands over the second half only.
check(heard("Hey Mia — hey Mia, stop the radio.") == .stopRadio, "false start")
// The end phrase sends early and must not end up inside the command.
check(heard("Hey Mia, stop the radio, over.") == .stopRadio, "end phrase kept")
check(heard("Hey Mia, play jazz radio, go ahead.") == .playRadio("jazz"), "go ahead kept")
// ...but only as a word of its own. "Play Clover radio" is a station.
check(heard("Hey Mia, play clover radio.") == .playRadio("clover"), "clover eaten by 'over'")
// The wake word alone is not a command; the host un-ducks and waits.
check(Voice.command(in: "hey mia") == "", "bare wake word")
// Half-heard: the music gets out of the way so the retry lands.
check(Voice.nearWake("the presenter said miah"), "near-wake missed")
check(!Voice.nearWake("hey mia stop the radio"), "full match counted as near")

// MARK: - 3. Barge-in — she is talking, and is told to stop

// Every phrase that means "stop" bumps the interrupt epoch, which is what
// drops an answer still in flight. Anything that starts something must not:
// cancelling on "play jazz radio" would cancel that command's own search.
for phrase in ["Hey Mia, stop talking.", "Hey Mia, be quiet.",
               "Hey Mia, stop reading.", "Hey Mia, stop the radio.",
               "Hey Mia, stop the music.", "Hey Mia, stop the alarm.",
               "Hey Mia, stop listening."] {
    check(heard(phrase)?.isStop == true, "not a stop: \(phrase)")
}
for phrase in ["Hey Mia, play jazz radio.", "Hey Mia, next station.",
               "Hey Mia, who is Ada Lovelace?", "Hey Mia, what's the weather?",
               "Hey Mia, read me notes.txt.", "Hey Mia, set a timer for 10 minutes."] {
    check(heard(phrase)?.isStop == false, "wrongly a stop: \(phrase)")
}

// The epoch rule itself, as main.swift applies it: a stop bumps the counter,
// and a callback holding an older mark is no longer wanted. Two lines here
// because the real ones live inside an AppKit delegate.
var epoch = 0
func dispatch(_ c: VoiceCommand) -> Int {
    if c.isStop { epoch &+= 1 }
    return epoch
}
let lookupMark = dispatch(heard("Hey Mia, who is Ada Lovelace?")!)
_ = dispatch(heard("Hey Mia, be quiet.")!)
check(lookupMark != epoch, "a lookup interrupted by 'be quiet' still speaks")
// A second question does not cancel the first — both answers are wanted, and
// they queue behind each other rather than one silencing the other.
let firstAsk = dispatch(heard("Hey Mia, what's the weather?")!)
_ = dispatch(heard("Hey Mia, what happened on this day?")!)
check(firstAsk == epoch, "one question cancelled another")

// MARK: - 4. Cutting from one function to another

// The handovers, as phrase ownership: each of these could plausibly belong to
// the function on the right, and must not.
let ownership: [(String, VoiceCommand?, String)] = [
    // Reading a file named after another command's trigger.
    ("read me weather.txt", .readFile("weather.txt"), "the forecast"),
    ("read me the definition of joy", .readFile("the definition of joy"), "the dictionary"),
    // Spotify before radio before the media keys — all three answer to "play".
    ("play some jazz on spotify", .playSpotify("jazz"), "radio or the media key"),
    ("play jazz radio", .playRadio("jazz"), "spotify"),
    ("play music", .resumeMedia, "a station called music"),
    ("play podcast", .resumeMedia, "a saved feed with no name"),
    ("play sleep with me podcast", .playRadio("sleep with me"), "the media key"),
    // Episodes before stations: "play episode 5" is not a station named
    // "episode 5", and "skip the episode" is not a track skip.
    ("play episode 5", .playEpisode(5), "a station search"),
    ("skip the episode", .nextEpisode, "the next track"),
    ("next song", .nextTrack, "the next episode"),
    ("next station", .nextStation, "the next track"),
    // Timers before anything that plays: a time phrase can contain any word.
    ("set a timer for 10 minutes", .setAlarm("10 minutes"), "a lookup"),
    ("remind me to play jazz radio at 5", .setReminder("at 5", "play jazz radio"), "the radio"),
    ("cancel the timer", .cancelAlarms, "the reader"),
    // Questions last: a command that names itself wins over a question word.
    ("what episode is this", .whatEpisode, "wikipedia"),
    ("what's playing", .whatPlaying, "the radio"),
    ("what's playing on the radio", .whatStation, "the media keys"),
    ("what's the weather", .weather(""), "a lookup"),
    ("what time is it in tokyo", nil, "a lookup"),          // answered by Calc, checked below
    // And the ones that belong to nobody here — the AI gets them whole.
    ("what does that mean", nil, "the dictionary"),
    ("what is the best way to cook rice", nil, "wikipedia"),
    ("who are you", nil, "wikipedia"),
    ("restart", nil, "a restart"),
    ("read", nil, "the reader"),
    ("stop", nil, "a stop"),                 // context-only: the book, while reading
    ("pause", .pauseReading, "the music"),   // ...but bare "pause" is the book
]
for (phrase, want, lostTo) in ownership {
    let got = VoiceCommands.match(phrase)
    if phrase == "what time is it in tokyo" {
        // Calc works the answer out while matching, so the text varies.
        if case .answer(let text)? = got {
            check(text.hasSuffix("in Tokyo."), "clock answered \(text)")
        } else {
            failures.append("'\(phrase)' lost to \(lostTo)")
        }
        continue
    }
    check(got == want, "'\(phrase)' → \(String(describing: got)), lost to \(lostTo)")
}

// MARK: - 5. Media state the dispatch branches on

// "Stop the music" means her own stream when one is on, and the media keys
// otherwise — the branch reads `current`, not `isPlaying`, because the wake
// word clears the latter. These are the states that branch has to tell apart.
let radio = RadioController()
let silent = URL(fileURLWithPath: "/dev/null")

check(radio.current == nil, "fresh controller has a station")
check(radio.userPause() == false, "paused something that was never playing")
check(radio.userResume() == false, "resumed something that was never paused")

let station = RadioController.Station(name: "Jazz24", url: silent, tags: [], country: "")
radio.play(station: station)
check(radio.current?.kind == .station, "station kind lost")
check(radio.isPlaying, "station did not start")

// The wake-word duck: pause and resume, with the user's own pause untouched.
radio.pause()
check(!radio.isPlaying && !radio.userPaused, "duck set userPaused")
radio.resume()
check(radio.isPlaying, "duck never came back")

// A pause the user asked for survives her next reply — the duck's resume must
// not undo it. This is the "pause / what's the weather / ..." bug.
check(radio.userPause(), "user pause refused")
check(radio.userPaused && !radio.isPlaying, "user pause did not take")
radio.pause(); radio.resume()                       // a whole wake/reply cycle
check(!radio.isPlaying, "her reply resumed a stream the user paused")
check(radio.userResume(), "user resume refused")
check(radio.isPlaying && !radio.userPaused, "resume left the flag set")

// Cutting to a different station clears the old one's state.
radio.play(station: RadioController.Station(name: "Plaza One", url: silent,
                                            tags: [], country: ""))
check(radio.current?.name == "Plaza One", "station cutover")
check(!radio.userPaused, "user pause carried across a cutover")

// Stop is a stop: nothing left to resume, and nothing to pause.
radio.stop()
check(radio.current == nil && !radio.isPlaying, "stop left a station behind")
check(radio.userResume() == false, "resumed after a stop")

if failures.isEmpty {
    print("ok")
} else {
    for f in failures { FileHandle.standardError.write(Data("FAIL: \(f)\n".utf8)) }
    exit(1)
}
