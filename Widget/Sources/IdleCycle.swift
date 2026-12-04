import Foundation

/// The idle strip's clock: which cell is on screen at a given time.
///
/// The sprite's `CAKeyframeAnimation` is built from these same steps, so a
/// fidget can wait for the rest cell and then put the strip back where it
/// was. Restarting the animation at time zero after every fidget ate the
/// weight-shift, which only begins once the opening hold has elapsed.
struct IdleCycle: Equatable {
    struct Step: Equatable {
        var cell: Int
        var hold: Double
    }

    var steps: [Step]
    /// The pose the loop starts and ends on. Fidgets cut in only here.
    var restCell: Int

    var duration: Double { steps.reduce(0) { $0 + $1.hold } }

    /// Vera's weight-shift: out along `play`, blinks at the far end, then
    /// the same frames backwards. Whatever is left of `seconds` is a hold
    /// on the opening cell.
    static func pingPong(fps: Double, seconds: Double, play: (Int, Int),
                         blink: (Int, Int)?, blinks: Int, hold: Double) -> IdleCycle {
        let frame = 1 / fps
        let gesture = walk(play.0, play.1)
        var steps = gesture.map { Step(cell: $0, hold: frame) }
        let far = gesture.last ?? play.1
        for _ in 0..<max(blinks, 1) {
            steps.append(Step(cell: far, hold: hold))
            if let blink {
                let out = walk(blink.0, blink.1)
                steps += out.map { Step(cell: $0, hold: frame) }
                steps += out.dropLast().reversed().map { Step(cell: $0, hold: frame) }
            }
        }
        steps += gesture.reversed().map { Step(cell: $0, hold: frame) }
        let motion = steps.reduce(0) { $0 + $1.hold }
        steps.insert(Step(cell: play.0, hold: max(0, seconds - motion)), at: 0)
        return IdleCycle(steps: steps, restCell: play.0)
    }

    /// Cells from `from` through `to`, in that order. A descending pair
    /// walks down; `57...51` is not a range Swift will build.
    private static func walk(_ from: Int, _ to: Int) -> [Int] {
        if from <= to { return Array(from...to) }
        return Array(stride(from: from, through: to, by: -1))
    }

    /// One pass through the strip, last cell held for the rest of the cycle.
    static func onePass(cells: Int, fps: Double, seconds: Double) -> IdleCycle {
        let n = max(cells, 1)
        let step = min(1 / (fps * seconds), 1 / Double(n))
        var times = (0..<n).map { step * Double($0) }
        times.append(1)
        var steps: [Step] = []
        for i in 0..<n {
            steps.append(Step(cell: i, hold: (times[i + 1] - times[i]) * seconds))
        }
        return IdleCycle(steps: steps, restCell: n - 1)
    }

    /// The four-cell eye swap. Fractions are the ones `Sprite.idleAnimation` lists.
    static func eyeSwap(seconds: Double) -> IdleCycle {
        let cells = [0, 1, 0, 2, 1, 3, 0, 1, 0]
        let marks = [0.0, 0.325, 0.34, 0.525, 0.625, 0.64, 0.7375, 0.95, 0.965, 1.0]
        var steps: [Step] = []
        for i in 0..<cells.count {
            steps.append(Step(cell: cells[i], hold: (marks[i + 1] - marks[i]) * seconds))
        }
        return IdleCycle(steps: steps, restCell: 0)
    }

    /// Far below one frame (1/12 s is about 0.08). `truncatingRemainder`
    /// can land a couple of ulps short of a boundary once `elapsed` has
    /// wrapped, and a strict `<` would then report the previous cell.
    private static let boundarySlop = 1e-9

    func phase(_ elapsed: Double) -> Double {
        guard duration > 0 else { return 0 }
        var t = elapsed.truncatingRemainder(dividingBy: duration)
        if t < 0 { t += duration }
        // A remainder of exactly `duration`, or a hair under it, is the
        // start of the next cycle, not the last cell.
        if t >= duration || duration - t <= Self.boundarySlop { return 0 }
        return t
    }

    func cell(at elapsed: Double) -> Int {
        guard let here = location(at: elapsed) else { return restCell }
        return here.step.cell
    }

    /// Seconds until `restCell` is showing. Zero when it already is.
    func waitUntilRest(from elapsed: Double) -> Double {
        guard let here = location(at: elapsed), duration > 0 else { return 0 }
        if here.step.cell == restCell { return 0 }
        let t = phase(elapsed)
        var waited = (here.start + here.step.hold) - t
        var index = here.index
        for _ in 0..<steps.count {
            index = (index + 1) % steps.count
            if steps[index].cell == restCell { return max(0, waited) }
            waited += steps[index].hold
        }
        return 0
    }

    private func location(at elapsed: Double) -> (index: Int, start: Double, step: Step)? {
        guard duration > 0, !steps.isEmpty else { return nil }
        let t = phase(elapsed)
        var cursor = 0.0
        for (index, step) in steps.enumerated() {
            let end = cursor + step.hold
            // `t < end` is the half-open step. A wrapped timestamp can sit
            // an ulp below `end` when it is mathematically on the boundary,
            // which belongs to the next cell.
            let stillInside = t + Self.boundarySlop < end
            if stillInside || index == steps.count - 1 {
                return (index, cursor, step)
            }
            cursor = end
        }
        return nil
    }
}
