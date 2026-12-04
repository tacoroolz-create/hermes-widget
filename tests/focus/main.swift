// Focus duration, countdown, and the shipped frame manifest.
// No AppKit. Run from the repo root so the manifest path resolves.
//
//   swiftc -o /tmp/test_focus tests/focus/main.swift \
//       Widget/Sources/FocusTime.swift Widget/Sources/SpeechMatch.swift \
//       && /tmp/test_focus
import Foundation

assert(FocusTime.duration(in: "focus for 25 minutes") == 25 * 60)
assert(FocusTime.duration(in: "i need to spend 20 minutes reading") == 20 * 60)
assert(FocusTime.duration(in: "i need to study for half an hour") == 30 * 60)
assert(FocusTime.duration(in: "let's do a 45 minute focus session") == 45 * 60)
assert(FocusTime.duration(in: "focus for twenty five minutes") == 25 * 60)
assert(FocusTime.duration(in: "an hour and a half of reading") == 90 * 60)
assert(FocusTime.duration(in: "the meeting is 20 minutes long") == 20 * 60)

let reading = FocusTime.request(in: "i need to spend 20 minutes reading")
assert(reading?.seconds == 20 * 60 && reading?.activity == "reading")
let study = FocusTime.request(in: "i need to study for half an hour")
assert(study?.seconds == 30 * 60 && study?.activity == "study")
assert(FocusTime.request(in: "set a timer for 10 minutes") == nil)
assert(FocusTime.request(in: "the meeting is 20 minutes long") == nil)
let clash = FocusTime.conflict(in: "set a timer for 20 minutes of focus")
assert(clash?.seconds == 20 * 60)
assert(FocusTime.conflict(in: "set a timer for 10 minutes") == nil)
assert(FocusTime.confirmPrompt(seconds: 20 * 60) == "Did you mean a 20 minute focus session?")

assert(FocusTime.spoken(seconds: 20 * 60) == "20 minutes")
assert(FocusTime.spoken(seconds: 60) == "1 minute")
assert(FocusTime.spoken(seconds: 3600) == "1 hour")
assert(FocusTime.spoken(seconds: 90 * 60) == "1 hour and 30 minutes")
assert(FocusTime.countdown(20 * 60) == "20:00")
assert(FocusTime.countdown(125) == "2:05")
assert(FocusTime.countdown(0) == "0:00")
assert(FocusTime.countdown(90 * 60) == "90:00")

let t0 = Date(timeIntervalSince1970: 1_000_000)
var clock = FocusClock(duration: 20)
clock.start(at: t0)
assert(clock.remaining(at: t0.addingTimeInterval(5)) == 15)
assert(!clock.finished(at: t0.addingTimeInterval(5)))
clock.pause(at: t0.addingTimeInterval(5))
assert(clock.remaining(at: t0.addingTimeInterval(100)) == 15)
clock.resume(at: t0.addingTimeInterval(100))
assert(clock.remaining(at: t0.addingTimeInterval(103)) == 12)
assert(clock.finished(at: t0.addingTimeInterval(115)))

assert(FocusFrames.index(of: "intro_000.png") == 0)
assert(FocusFrames.index(of: "intro_072.png") == 72)
assert(FocusFrames.index(of: "loop_059.png") == 59)
assert(FocusFrames.index(of: "outro_060.png") == 60)
assert(FocusFrames.index(of: "frame_0001.png") == 1)
assert(FocusFrames.index(of: "manifest.json") == nil)
assert(FocusFrames.index(of: "notes.txt") == nil)
assert(FocusFrames.cellWidth == 296 && FocusFrames.cellHeight == 444)
assert(FocusFrames.fps == 12)
assert(FocusFrames.sequences == ["intro", "loop", "outro"])

let manifestURL = URL(fileURLWithPath: "characters/vera/focus/manifest.json")
let manifestData = try Data(contentsOf: manifestURL)
guard let manifest = FocusFrames.manifest(from: manifestData) else {
    fatalError("manifest did not parse")
}
assert(manifest.fps == 12)
assert(manifest.cellWidth == 296 && manifest.cellHeight == 444)
assert(manifest.introCount == 73 && manifest.loopCount == 60 && manifest.outroCount == 61)
assert(manifest.introLoops == false && manifest.loopLoops == true && manifest.outroLoops == false)

let root = URL(fileURLWithPath: "characters/vera/focus")
let intro = FocusFrames.frames(in: root.appendingPathComponent("intro"))
let loop = FocusFrames.frames(in: root.appendingPathComponent("loop"))
let outro = FocusFrames.frames(in: root.appendingPathComponent("outro"))
assert(intro.count == 73, "intro \(intro.count)")
assert(loop.count == 60, "loop \(loop.count)")
assert(outro.count == 61, "outro \(outro.count)")
assert(intro.first?.lastPathComponent == "intro_000.png")
assert(intro.last?.lastPathComponent == "intro_072.png")
assert(loop.first?.lastPathComponent == "loop_000.png")
assert(outro.last?.lastPathComponent == "outro_060.png")

let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("focus-order-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
for name in ["intro_010.png", "intro_002.png", "intro_000.png", "notes.txt"] {
    FileManager.default.createFile(atPath: tmp.appendingPathComponent(name).path, contents: Data())
}
let ordered = FocusFrames.frames(in: tmp).map(\.lastPathComponent)
assert(ordered == ["intro_000.png", "intro_002.png", "intro_010.png"], "\(ordered)")
try? FileManager.default.removeItem(at: tmp)

print("focus ok")
