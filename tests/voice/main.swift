// Self-check for spoken-command matching through the recogniser's punctuation.
//
//   swiftc -o /tmp/test_voice tests/voice/main.swift \
//       Widget/Sources/VoiceCommands.swift Widget/Sources/SpeechMatch.swift \
//       Widget/Sources/Define.swift Widget/Sources/Quotes.swift \
//       Widget/Sources/Calc.swift Widget/Sources/Wiki.swift \
//       Widget/Sources/Weather.swift Widget/Sources/Net.swift \
//       Widget/Sources/FocusTime.swift && /tmp/test_voice
//
// Pure functions only. stripEndPhrase lives in Voice.swift, which drags in
// AppKit/Speech, so it is re-checked by hand here rather than compiled in.
import Foundation

// --- normalize: what the recogniser actually hands over ---
assert(VoiceCommands.normalize("Play jazz radio.") == "play jazz radio")
assert(VoiceCommands.normalize("  Stop the radio!  ") == "stop the radio")
assert(VoiceCommands.normalize("What\u{2019}s playing?") == "what's playing")

// --- match: punctuated phrases still hit the table ---
assert(VoiceCommands.match("Go quiet.") == .hideSprite)
assert(VoiceCommands.match("Play jazz radio.") == .playRadio("jazz"))
assert(VoiceCommands.match("What's playing?") == .whatPlaying)
// "stop the music" is a stop command, not a question for the AI. main.swift
// routes it to the radio when a stream is on, media keys otherwise.
assert(VoiceCommands.match("Stop the music.") == .pauseMedia)
assert(VoiceCommands.match("Hey, stop the music please.") == .pauseMedia)
assert(VoiceCommands.match("Play Kind of Blue on Spotify.") == .playSpotify("kind of blue"))
assert(VoiceCommands.match("Spotify volume 50.") == .setSpotifyVolume(50))
assert(VoiceCommands.match("Set Spotify volume to 25 percent.") == .setSpotifyVolume(25))
assert(VoiceCommands.match("Play Miles Davis.") == .playSpotify("miles davis"))
assert(VoiceCommands.match("Play music by Miles Davis.") == .playSpotify("music by miles davis"))
assert(VoiceCommands.match("Play So What by Miles Davis.") == .playSpotify("so what by miles davis"))
assert(VoiceCommands.match("Play the album Kind of Blue.") == .playSpotify("the album kind of blue"))
assert(VoiceCommands.match("Play my chill playlist.") == .playSpotify("my chill playlist"))
assert(VoiceCommands.match("Generate an image of a glass forest.") == .generateImage("a glass forest"))
assert(VoiceCommands.match("Draw me a picture of a tiny castle.") == .generateImage("a tiny castle"))
assert(VoiceCommands.match("Generate that image.") == .generatePendingImage)
assert(VoiceCommands.match("Draw me a conclusion.") == nil)
assert(VoiceCommands.match("Set a timer for 10 minutes.") == .setAlarm("10 minutes"))

// --- Dictionary: both question shapes, one word only ---
assert(VoiceCommands.match("What does ephemeral mean?") == .define("ephemeral"))
assert(VoiceCommands.match("What does the word ephemeral mean?") == .define("ephemeral"))
assert(VoiceCommands.match("What's petrichor mean?") == .define("petrichor"))
assert(VoiceCommands.match("Define ephemeral.") == .define("ephemeral"))
assert(VoiceCommands.match("What's the definition of ephemeral?") == .define("ephemeral"))
// Pronouns and phrases are the AI's — a dictionary entry for "that" answers
// nothing, and the dictionary has no entry for a phrase at all.
assert(VoiceCommands.match("what does that mean") == nil)
assert(VoiceCommands.match("what does machine learning mean") == nil)
assert(VoiceCommands.match("what's the weather") == .weather(""))
assert(VoiceCommands.match("define") == nil)

// --- Define.parse: the real payload shape, and the 404 body ---
let entry = Data(#"[{"word":"ephemeral","meanings":[{"partOfSpeech":"adjective","definitions":[{"definition":"Lasting for a short time."}]}]}]"#.utf8)
assert(Define.parse(entry, word: "ephemeral") == "Ephemeral, adjective: Lasting for a short time.")
assert(Define.parse(Data(#"{"title":"No Definitions Found"}"#.utf8), word: "qqq") == nil)

// --- Quotes: both moods, with and without filler ---
assert(VoiceCommands.match("I need inspiration.") == .inspireMe)
assert(VoiceCommands.match("Hey, I really need some inspiration right now.") == .inspireMe)
assert(VoiceCommands.match("Inspire me!") == .inspireMe)
assert(VoiceCommands.match("I need to relax.") == .relaxMe)
assert(VoiceCommands.match("Can you calm me down?") == .relaxMe)
// The bare words are not the command — these are questions for the AI.
assert(VoiceCommands.match("what does inspiration mean") == .define("inspiration"))
assert(VoiceCommands.match("how do people relax on holiday") == nil)

let kanye = Data(#"{"quote":"I feel like I'm too busy writing history to read it."}"#.utf8)
assert(Quotes.parseKanye(kanye) == "Kanye says: I feel like I'm too busy writing history to read it.")
assert(Quotes.parseKanye(Data("{}".utf8)) == nil)
let zen = Data(#"[{"q":"Silence is a source of great strength.","a":"Lao Tzu"}]"#.utf8)
assert(Quotes.parseZen(zen) == "Silence is a source of great strength. — Lao Tzu.")
// The rate-limit notice arrives dressed as a quote; it is not one.
assert(Quotes.parseZen(Data(#"[{"q":"Too many requests.","a":"zenquotes.io"}]"#.utf8)) == nil)

// Still no false positives on real questions.
assert(VoiceCommands.match("what do you think about jazz") == nil)

// --- Weather: the city trails "in", or it is the remembered one ---
assert(VoiceCommands.match("What's the weather?") == .weather(""))
assert(VoiceCommands.match("How's the weather?") == .weather(""))
assert(VoiceCommands.match("What's the temperature?") == .weather(""))
assert(VoiceCommands.match("What's the weather in Portland?") == .weather("portland"))
assert(VoiceCommands.match("What's the weather like in New York?") == .weather("new york"))
assert(VoiceCommands.match("Is it raining in London?") == .weather("london"))
// Not every sentence with weather in it is a forecast question, but the ones
// that are not are rare enough to be worth the trade; these two must not be.
assert(VoiceCommands.match("what do you think about jazz") == nil)
assert(VoiceCommands.match("read me weather.txt") == .readFile("weather.txt"))

let place = Data(#"{"results":[{"name":"Portland","latitude":45.52,"longitude":-122.68}]}"#.utf8)
assert(Weather.parsePlace(place)?.name == "Portland")
// A name with no match answers 200 with the results key simply absent.
assert(Weather.parsePlace(Data(#"{"generationtime_ms":0.2}"#.utf8)) == nil)
let forecast = Data(#"""
{"current":{"temperature_2m":54.1,"apparent_temperature":49.0,"weather_code":3},
 "daily":{"temperature_2m_max":[61.2],"temperature_2m_min":[47.8]}}
"""#.utf8)
assert(Weather.parseReport(forecast, place: "Portland")
       == "Portland: 54 degrees and overcast, feels like 49. High 61, low 48.")
// Feels-like within a couple of degrees is not worth saying.
let mild = Data(#"{"current":{"temperature_2m":54.0,"apparent_temperature":53.0,"weather_code":0}}"#.utf8)
assert(Weather.parseReport(mild, place: "Portland") == "Portland: 54 degrees and clear.")
assert(Weather.parseReport(Data("{}".utf8), place: "Portland") == nil)

// --- Wikipedia: people and the outright asks, never a pronoun ---
assert(VoiceCommands.match("Who is Ada Lovelace?") == .lookUp("ada lovelace"))
assert(VoiceCommands.match("Who was Grace Hopper?") == .lookUp("grace hopper"))
assert(VoiceCommands.match("Tell me about the Voyager program.") == .lookUp("the voyager program"))
assert(VoiceCommands.match("Look up petrichor on Wikipedia.") == .lookUp("petrichor"))
// Hers to answer, not Wikipedia's.
assert(VoiceCommands.match("who are you") == nil)
assert(VoiceCommands.match("who is that") == nil)
assert(VoiceCommands.match("tell me about your day") == nil)
// A sentence is not an article title.
assert(VoiceCommands.match("tell me about the time you got stuck in a loop") == nil)
// Bare "what is X" stays with the AI — a lead paragraph is the worse answer.
assert(VoiceCommands.match("what is the best way to cook rice") == nil)

let summary = Data(#"{"type":"standard","extract":"Ada Lovelace was an English mathematician. She worked on the Analytical Engine. She is regarded as the first programmer. Her notes were published in 1843."}"#.utf8)
assert(Wiki.parseSummary(summary)
       == "Ada Lovelace was an English mathematician. She worked on the Analytical Engine. She is regarded as the first programmer.")
// "May refer to" is a page of links, which reads aloud as nothing at all.
assert(Wiki.parseSummary(Data(#"{"type":"disambiguation","extract":"Mercury may refer to:"}"#.utf8)) == nil)
assert(Wiki.parseSummary(Data(#"{"title":"Not found"}"#.utf8)) == nil)
// Abbreviations are not sentence ends — the naive split on ". " cuts here.
assert(Wiki.firstSentences("He served in the U.S. Army for a year. Then he left.", 1)
       == "He served in the U.S. Army for a year.")

assert(VoiceCommands.match("What happened on this day?") == .onThisDay)
assert(VoiceCommands.match("Tell me something from today in history.") == .onThisDay)
let day = Data(#"{"selected":[{"year":1969,"text":"Apollo 11 landed on the Moon."}]}"#.utf8)
assert(Wiki.parseOnThisDay(day) == "In 1969, Apollo 11 landed on the Moon.")
// Antiquity arrives as a negative year and must not be spoken as "minus 44".
let bc = Data(#"{"selected":[{"year":-44,"text":"Caesar was assassinated."}]}"#.utf8)
assert(Wiki.parseOnThisDay(bc) == "In 44 B.C., Caesar was assassinated.")
assert(Wiki.parseOnThisDay(Data(#"{"selected":[]}"#.utf8)) == nil)

// --- Calc: answered on this machine, so the answer is in the command ---
assert(Calc.arithmetic("what's 2 plus 2") == "That's 4.")
assert(Calc.arithmetic("what is 10 divided by 4") == "That's 2.5.")
assert(Calc.arithmetic("calculate 12 times 7") == "That's 84.")
// Precedence, not left to right: 2 + 3 * 4 is 14.
assert(Calc.arithmetic("2 plus 3 times 4") == "That's 14.")
assert(Calc.arithmetic("what's 18 percent of 340") == "That's 61.2.")
assert(Calc.arithmetic("what's 25% of 80") == "That's 20.")
// Anything that is not a sum must not reach NSExpression, which crashes the
// app on a malformed format string rather than throwing something catchable.
assert(Calc.arithmetic("what's the plan") == nil)
assert(Calc.arithmetic("how much is a plus subscription") == nil)
assert(Calc.arithmetic("what's (2 plus 2") == nil)
assert(Calc.arithmetic("calculate sum(1,2)") == nil)
assert(Calc.arithmetic("what's 5 divided by 0") == nil)

assert(Calc.convert("how many kilometers in 5 miles") == "5 miles is 8.05 kilometers.")
assert(Calc.convert("convert 100 celsius to fahrenheit") == "100 degrees Celsius is 212 degrees Fahrenheit.")
assert(Calc.convert("6 feet in cm") == "6 feet is 182.88 centimeters.")
// A mass is not a distance, whatever Measurement is willing to compute.
assert(Calc.convert("convert 5 pounds to miles") == nil)
assert(Calc.convert("what is love") == nil)

// The clock: local by default, elsewhere when a place is named.
assert(Calc.answer(for: "what time is it in tokyo")?.hasSuffix("in Tokyo.") == true)
assert(Calc.answer(for: "what time is it in new york")?.hasSuffix("in New York.") == true)
assert(Calc.answer(for: "what time is it")?.hasPrefix("It's ") == true)
assert(Calc.answer(for: "what day is it")?.hasPrefix("It's ") == true)
assert(Calc.answer(for: "time flies when you're having fun") == nil)
assert(Calc.answer(for: "what time is it in narnia") == nil)

// And the whole path: a sum said out loud comes back as a spoken answer.
assert(VoiceCommands.match("What's 2 plus 2?") == .answer("That's 4."))
assert(VoiceCommands.match("How many kilometers in 5 miles?")
       == .answer("5 miles is 8.05 kilometers."))

// --- Conversation mode: open phrases match wake-word or not; end phrases only open ---
assert(cmd("start a conversation") == .startConversation(""))
assert(cmd("ongoing conversation") == .startConversation(""))
assert(cmd("conversation mode") == .startConversation(""))
assert(cmd("let's talk") == .startConversation(""))
assert(cmd("let's talk about the weather") == .startConversation("about the weather"))
// "conversation mode is broken" is a question, not the trigger.
assert(cmd("conversation mode is broken") == nil)
// End phrases are ordinary speech outside a session ("goodbye" → the AI)…
assert(cmd("goodbye") == nil)
assert(cmd("that's all") == nil)
// …but the close signal while one is open.
assert(VoiceCommands.match("goodbye", conversation: true) == .endConversation)
assert(VoiceCommands.match("that's all", conversation: true) == .endConversation)
assert(VoiceCommands.match("end the conversation", conversation: true) == .endConversation)
assert(VoiceCommands.match("we're done", conversation: true) == .endConversation)
// Still not a trigger when the session is open and the phrase is ambiguous.
assert(VoiceCommands.match("goodbye cruel world", conversation: true) == nil)

// --- isStop: every phrase a user would say to make her stop ---
// The host bumps its interrupt epoch on these, which is what cancels a lookup
// still in flight. A stop phrase that answers false here is a "stop" that
// leaves the previous command's answer to arrive and speak anyway.
for phrase in ["stop talking", "be quiet", "stop reading", "stop the book",
               "stop the radio", "stop radio", "stop the music", "pause music",
               "stop spotify", "stop the podcast", "stop the alarm",
               "cancel the timer", "stop listening", "turn voice off"] {
    assert(VoiceCommands.match(phrase)?.isStop == true, "not a stop: \(phrase)")
}
// And nothing that starts something is one — cancelling in-flight work on
// "play jazz radio" would cancel the search that command just began.
for phrase in ["play jazz radio", "next station", "read me notes.txt",
               "resume music", "what's playing", "inspire me",
               "define ephemeral", "set a timer for 10 minutes",
               "who is ada lovelace", "what's the weather", "what happened on this day"] {
    assert(VoiceCommands.match(phrase)?.isStop == false, "wrongly a stop: \(phrase)")
}

print("voice ok")

// --- Podcast episodes: numbers spoken as digits or as words ---

func cmd(_ s: String) -> VoiceCommand? { VoiceCommands.match(s) }

assert(cmd("play episode 5") == .playEpisode(5))
assert(cmd("Play episode five.") == .playEpisode(5))
assert(cmd("play episode twenty three") == .playEpisode(23))
// Spaced, "twenty three" is two thousand and three to NumberFormatter, so the
// words are hyphenated before they are read. This is that guard.
assert(cmd("play episode twenty three") != .playEpisode(2003))
// NumberFormatter reads "twenty-three" but not "one-hundred-twelve", so past
// ninety-nine the digits are the way. The recogniser writes big numbers as
// digits anyway, which is why this is a note and not a number parser.
assert(cmd("play episode one hundred twelve") == nil)
assert(cmd("play episode 112") == .playEpisode(112))
// A trailing word must not swallow the number.
assert(cmd("play episode five please") == .playEpisode(5))
assert(cmd("play the fifth episode") == .playEpisode(5))
assert(cmd("go to episode 12") == .playEpisode(12))

// Episode phrases that are not a number must not be read as one — otherwise
// "next episode" plays whatever NumberFormatter makes of "next".
assert(cmd("next episode") == .nextEpisode)
assert(cmd("skip the episode") == .nextEpisode)
assert(cmd("skip this episode") == .nextEpisode)
assert(cmd("previous episode") == .previousEpisode)
assert(cmd("last episode") == .previousEpisode)
assert(cmd("what episode is this") == .whatEpisode)

// Episode zero is not an episode; the list counts from one.
assert(VoiceCommands.episodeNumber("play episode 0") == nil)
assert(VoiceCommands.episodeNumber("what episode is this") == nil)
assert(VoiceCommands.episodeNumber("play jazz radio") == nil)

// --- "play X podcast" reaches the saved list, and "play podcast" still resumes ---

assert(cmd("play sleep with me podcast") == .playRadio("sleep with me"))
assert(cmd("play the magic tavern podcast") == .playRadio("the magic tavern"))
assert(cmd("play some jazz radio") == .playRadio("jazz"))
// No name in front of it: this is the media-control phrase, not a saved entry.
assert(cmd("play podcast") == .resumeMedia)
assert(cmd("pause the podcast") == .pauseMedia)

print("ok")
