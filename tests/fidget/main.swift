// Which fidget plays next, and how long she waits. No AppKit.
// Run from the repo root so the shipped manifest and frame folders resolve.
//
//   swiftc -o /tmp/test_fidget tests/fidget/main.swift \
//       Widget/Sources/IdleFidgets.swift Widget/Sources/FocusTime.swift \
//       Widget/Sources/SpeechMatch.swift && /tmp/test_fidget
import Foundation

assert(IdleFidgets.delay(min: 20, max: 60, unit: 0) == 20)
assert(IdleFidgets.delay(min: 20, max: 60, unit: 1) == 60)
assert(IdleFidgets.delay(min: 20, max: 60, unit: 0.5) == 40)
assert(IdleFidgets.delay(min: 60, max: 20, unit: 0) == 20)
assert(IdleFidgets.delay(min: 20, max: 60, unit: -2) == 20)
assert(IdleFidgets.delay(min: 20, max: 60, unit: 3) == 60)

let names = ["chin_rub", "look_around", "yawn"]
assert(IdleFidgets.pick(from: names, avoiding: "chin_rub", random: { _ in 0 }) == "look_around")
assert(IdleFidgets.pick(from: names, avoiding: nil, random: { _ in 2 }) == "yawn")
assert(IdleFidgets.pick(from: ["only"], avoiding: "only", random: { _ in 0 }) == "only")
assert(IdleFidgets.pick(from: [], avoiding: nil, random: { _ in 0 }) == nil)
// A wild index does not crash and still returns a clip.
assert(IdleFidgets.pick(from: names, avoiding: "yawn", random: { _ in 99 }) == "chin_rub")

let shipped = try Data(contentsOf: URL(fileURLWithPath: "characters/vera/idles/manifest.json"))
guard let manifest = IdleFidgets.manifest(from: shipped) else { fatalError("manifest") }
assert(manifest.fps == 12)
assert(manifest.cellWidth == 296 && manifest.cellHeight == 444)
assert(manifest.clips.map(\.name) == [
    "chin_rub", "dress_straighten", "look_around", "nail_check", "stretch", "yawn",
])
assert(manifest.clips.allSatisfy { !$0.loops })
assert(manifest.clips.first { $0.name == "stretch" }?.frames == 61)
assert(manifest.clips.first { $0.name == "look_around" }?.frames == 49)
assert(manifest.clips.first { $0.name == "nail_check" }?.optional == true)
assert(manifest.clips.first { $0.name == "yawn" }?.optional == true)
assert(manifest.clips.first { $0.name == "look_around" }?.optional == false)

let root = URL(fileURLWithPath: "characters/vera")
let ready = IdleFidgets.load(artwork: root)
assert(ready.map(\.name) == manifest.clips.map(\.name), "\(ready.map(\.name))")
assert(ready.first { $0.name == "stretch" }?.urls.count == 61)
assert(ready.first { $0.name == "yawn" }?.urls.first?.lastPathComponent == "yawn_000.png")
assert(ready.allSatisfy { $0.fps == 12 })

// A manifest entry with no frames is skipped. The others still load.
let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fidget-\(UUID().uuidString)")
let idles = tmp.appendingPathComponent("idles")
let present = idles.appendingPathComponent("look_around")
try FileManager.default.createDirectory(at: present, withIntermediateDirectories: true)
FileManager.default.createFile(atPath: present.appendingPathComponent("look_around_000.png").path, contents: Data())
FileManager.default.createFile(atPath: present.appendingPathComponent("look_around_001.png").path, contents: Data())
let missing = """
{"fps": 12, "cell": [296, 444], "clips": {
  "look_around": {"frames": 2, "seconds": 1, "loop": false},
  "gone": {"frames": 4, "seconds": 1, "loop": false, "optional": true}
}}
"""
try missing.data(using: .utf8)?.write(to: idles.appendingPathComponent("manifest.json"))
let partial = IdleFidgets.load(artwork: tmp)
assert(partial.map(\.name) == ["look_around"], "\(partial.map(\.name))")
assert(partial.first?.urls.count == 2)
try? FileManager.default.removeItem(at: tmp)

print("fidget ok")
