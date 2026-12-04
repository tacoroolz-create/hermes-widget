// The idle clock: fidgets may cut in only on the rest cell, and the
// weight-shift is still later in the same cycle. No AppKit.
//
//   swiftc -o /tmp/test_idlecycle tests/idlecycle/main.swift \
//       Widget/Sources/IdleCycle.swift && /tmp/test_idlecycle
import Foundation

func near(_ a: Double, _ b: Double, _ name: String) {
    assert(abs(a - b) < 1e-9, "\(name): \(a) != \(b)")
}

let frame = 1.0 / 12
let cycle = IdleCycle.pingPong(fps: 12, seconds: 10, play: (0, 2),
                              blink: (3, 4), blinks: 1, hold: 1)
near(cycle.duration, 10, "duration")
assert(cycle.restCell == 0, "rest")
assert(cycle.cell(at: 0) == 0, "open")
assert(cycle.cell(at: 8.24) == 0, "still holding")
assert(cycle.waitUntilRest(from: 0) == 0, "already resting")
assert(cycle.waitUntilRest(from: 8.24) == 0, "hold is rest")

// Opening hold 8.25s, then one more frame of cell 0, then cell 1.
let cellOne = 8.25 + frame
assert(cycle.cell(at: cellOne) == 1, "weight shift has left the rest cell")
let untilRest = 1 + 7 * frame
near(cycle.waitUntilRest(from: cellOne), untilRest, "back to rest")
near(cycle.waitUntilRest(from: cellOne + 0.01), untilRest - 0.01, "partial frame")
assert(cycle.cell(at: 10 - frame / 2) == 0, "cycle ends on rest")
assert(cycle.cell(at: 10) == 0, "wraps")
assert(cycle.cell(at: 10 + cellOne) == 1, "second cycle")
// Adding a whole number of cycles must not change the cell, including on
// a step boundary, where truncatingRemainder can land an ulp early.
for sample in [0.0, 8.24, cellOne, 9.9, 10 - frame / 2] {
    assert(cycle.cell(at: sample) == cycle.cell(at: sample + cycle.duration),
           "wrap \(sample)")
    assert(cycle.cell(at: sample) == cycle.cell(at: sample + cycle.duration * 2),
           "wrap twice \(sample)")
}

// A cycle shorter than the gesture drops the opening hold and keeps the motion.
let crowded = IdleCycle.pingPong(fps: 12, seconds: 1, play: (0, 2),
                                blink: (3, 4), blinks: 1, hold: 1)
near(crowded.duration, 1.75, "motion wins")
assert(crowded.cell(at: 0) == 0, "still starts at rest")

// A blink written high-to-low is walked that way. [3, 1] leaves 3, runs
// down to 1 and comes back to 3. Vera's blink is [57, 51], the same shape;
// `57...51` is not a range, and rejecting it dropped the blink entirely.
let down = IdleCycle.pingPong(fps: 10, seconds: 100, play: (0, 3),
                             blink: (3, 1), blinks: 1, hold: 1)
assert(down.steps.map(\.cell) == [0, 0, 1, 2, 3, 3, 3, 2, 1, 2, 3, 3, 2, 1, 0],
       "\(down.steps.map(\.cell))")

let eyes = IdleCycle.eyeSwap(seconds: 8)
near(eyes.duration, 8, "eye swap")
assert(eyes.cell(at: 0) == 0, "eyes open")
assert(eyes.restCell == 0, "eye rest")

print("idle cycle ok")
