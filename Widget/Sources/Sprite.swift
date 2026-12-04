import AppKit
import QuartzCore

/// Geometry, artwork and animation for the desktop sprite.
///
/// Everything is expressed in the 256×384 "design box" the web app renders into
/// (style.css `#body-sprite`), then multiplied by `scale`. WIDGET_HANDOFF §4.2's
/// registration table is measured in that same box, so its numbers can be used
/// here without conversion.
enum Sprite {
    /// The CSS box the artwork was authored and measured against.
    static let box = CGSize(width: 256, height: 384)

    /// The top of her head, up from the box's bottom edge (§4.2: neutral top is
    /// 112.3 of 384). The speech bubble's tail points here.
    static let headFromBottom: CGFloat = 384 - 112

    /// The eight expressions app.js can emit. Note the two deliberate name
    /// mismatches between the JS keys and the PNG filenames — `blush` is drawn
    /// by flustered.png and `annoyed` by angry.png.
    static let file: [String: String] = [
        "neutral":   "idle_strip",
        "happy":     "happy",
        "excited":   "excited",
        "sad":       "sad",
        "surprised": "surprised",
        "thinking":  "thinking",
        "blush":     "flustered",
        "annoyed":   "angry",
    ]

    /// Returns a CGImage, not an NSImage: CALayer accepts both, but an NSImage
    /// lets AppKit choose a representation against `contentsScale`, and these
    /// have exactly one. Loaded once each and cached — eight PNGs, and the
    /// stream re-sets an expression on every chunk.
    static func image(_ expression: String) -> CGImage? {
        let name = file[expression] ?? "idle_strip"
        if let hit = cache[name] { return hit }
        guard let url = directory?.appendingPathComponent("\(name).png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        cache[name] = image
        return image
    }

    /// The folder holding this character's eight PNGs — inside the app bundle
    /// for the ones that ship, inside `Support.characters` for the ones the user
    /// added. A URL rather than a bundle-relative string because those two live
    /// on opposite sides of the bundle boundary and only one of them can be
    /// expressed as a subdirectory of it.
    private(set) static var directory: URL? =
        Bundle.main.url(forResource: "body_sprites", withExtension: nil, subdirectory: "web")

    /// A pulsing light over the sprite — the robot's lens, which has no eyes to
    /// blink and idles by breathing instead. Geometry is in the 256×384 design
    /// box, matching characters.json and style.css `#body-glow`.
    struct Glow {
        let x, y, size: CGFloat
        let color: CGColor

        init?(_ json: [String: Any]?) {
            guard let json,
                  let x = json["x"] as? Double, let y = json["y"] as? Double,
                  let size = json["size"] as? Double else { return nil }
            let rgb = (json["color"] as? String ?? "255,60,40")
                .split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard rgb.count == 3 else { return nil }
            self.x = x
            self.y = y
            self.size = size
            self.color = CGColor(red: rgb[0] / 255, green: rgb[1] / 255, blue: rgb[2] / 255, alpha: 1)
        }
    }

    private(set) static var glow: Glow?

    /// Only the legacy body_sprites robot uses colour-filter reactions.
    /// Directory-based characters carry emotion in their artwork; applying the
    /// robot's sad/annoyed/blush tint to them makes their skin change colour.
    /// This mirrors app.js's `rendered-character` gate, which must not depend
    /// on the PS1-only `react` strip either.
    static var usesReactionTint: Bool {
        directory?.lastPathComponent == "body_sprites"
    }

    /// How `idle_strip.png` is cut up, for a character whose strip is not the
    /// usual four cells. `anim` names the same `@keyframes` style.css picks with
    /// `--idle-anim`, so the two implementations stay described by one manifest.
    struct Idle {
        let cells: Int
        /// Cells per row. A strip is one texture and the GPU stops at 16384px, so
        /// past about 55 of them the cells have to wrap; absent, they are one row.
        let cols: Int
        let anim: String
        let seconds: Double
        let fps: Double
        /// The ping-pong timeline, for a clip that ends somewhere other than it
        /// began: the gesture's first and last cell, the blink loop's, how many
        /// blinks she rests for and how long she holds between them. `nil` play
        /// means the plain one-pass idle every other character has.
        let play: (Int, Int)?
        let blink: (Int, Int)?
        let blinks: Int
        let hold: Double

        var rows: Int { (cells + cols - 1) / cols }

        init?(_ json: [String: Any]?) {
            guard let json, let cells = json["cells"] as? Int, cells > 0 else { return nil }
            func pair(_ key: String) -> (Int, Int)? {
                guard let v = json[key] as? [Int], v.count == 2, v[0] <= v[1],
                      v[0] >= 0, v[1] < cells else { return nil }
                return (v[0], v[1])
            }
            self.cells = cells
            self.cols = json["cols"] as? Int ?? cells
            self.anim = json["anim"] as? String ?? "hermesIdle"
            self.seconds = json["seconds"] as? Double ?? 8
            self.fps = json["fps"] as? Double ?? 12
            self.play = pair("play")
            self.blink = pair("blink")
            self.blinks = json["blinks"] as? Int ?? 1
            self.hold = json["hold"] as? Double ?? 3
        }
    }

    private(set) static var idle: Idle?

    /// Point at another character's artwork. The cache is keyed on the filename
    /// alone — `happy` means a different image after this — so it has to go, or
    /// every expression would keep rendering the previous character.
    static func use(directory newValue: URL?, glow newGlow: Glow? = nil,
                    idle newIdle: Idle? = nil) {
        glow = newGlow
        idle = newIdle
        guard newValue != directory else { return }
        directory = newValue
        cache.removeAll()
    }

    /// `@keyframes lensGlow`, ported. Opacity and scale swell together so the
    /// light reads as spilling past the lens rim at its peak.
    static func glowAnimation() -> CAAnimationGroup {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.35
        fade.toValue = 1.0

        let swell = CABasicAnimation(keyPath: "transform.scale")
        swell.fromValue = 0.9
        swell.toValue = 1.15

        let group = CAAnimationGroup()
        group.animations = [fade, swell]
        group.duration = 1.7           // half of the CSS 3.4s — autoreverse is the other half
        group.autoreverses = true
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        group.isRemovedOnCompletion = false
        return group
    }

    private static var cache: [String: CGImage] = [:]

    // MARK: - Idle

    /// idle_strip.png is 296×444 cells — four of them, open · shut · glance-L ·
    /// glance-R, unless the manifest says the strip holds a different number, or
    /// wraps them into rows. Reading order, left to right and then down, which is
    /// the order the strip was written in.
    ///
    /// Rows count up from the bottom, unlike style.css's, because `contentsRect`
    /// is in the layer's coordinate space and `SpriteWindow`'s host view is not
    /// flipped: y=0 is the bottom of the artwork. Getting this backwards parks
    /// her on the last row and looks, convincingly, like a frozen animation.
    private static func cell(_ i: Int) -> CGRect {
        guard let idle else { return CGRect(x: CGFloat(i) / 4, y: 0, width: 0.25, height: 1) }
        let cols = CGFloat(idle.cols), rows = CGFloat(idle.rows)
        return CGRect(x: CGFloat(i % idle.cols) / cols,
                      y: CGFloat(idle.rows - 1 - i / idle.cols) / rows,
                      width: 1 / cols, height: 1 / rows)
    }

    /// The cell she sits still on: the eye-swap strip's open eyes, a ping-pong's
    /// opening stance, or a frame clip's final settled pose — the same one
    /// `idleAnimation` holds.
    static var restRect: CGRect {
        guard let idle, idle.anim != "hermesIdle" else { return cell(0) }
        if let play = idle.play { return cell(play.0) }
        return cell(idle.cells - 1)
    }

    /// The idle `@keyframes` from style.css, frame-for-frame. `hermesIdle` is
    /// the four-cell eye-swap, and the only timeline that is a fixed sequence;
    /// every other strip's cells are whole frames, played in order at the rate
    /// they were sampled at, so its timeline is derived from the manifest.
    ///
    /// This is where §4.1 gets collected. The CSS version had to pin every frame
    /// to an exact pixel offset (`-256px`, never `33.333%`) because a 0.0026px
    /// error re-rounded hundreds of body pixels under `image-rendering: pixelated`
    /// and the whole character shuddered. `contentsRect` addresses frames in
    /// normalized coordinates and samples exactly at any scale factor, so the
    /// hazard does not exist here — 0.25 is 0.25 at 1x, 2x and every zoom.
    static func idleAnimation() -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: "contentsRect")
        a.calculationMode = .discrete
        var duration = idle?.seconds ?? 8
        let cells: [Int]
        // Discrete mode wants one more keyTime than value: each pair brackets
        // the span that value is held for. These are the CSS percentages.
        if let idle, let play = idle.play {
            // The ping-pong: out through the gesture, a few blinks at the far end
            // of it, then the same frames backwards. `pingPong` is the shared
            // expansion, and `timeline()` in tools_build_video_idle.py is the one
            // style.css is printed from; test_idle_strip.py checks they match.
            let steps = pingPong(idle, play)
            duration = max(idle.seconds, steps.reduce(0) { $0 + $1.hold })
            cells = steps.map(\.cell)
            var t = 0.0
            a.keyTimes = steps.map { step -> NSNumber in
                let at = t
                t += step.hold
                return NSNumber(value: at / duration)
            } + [1]
        } else if let idle, idle.anim != "hermesIdle" {
            // Every cell in order at the rate they were sampled at, then the
            // last one holds for whatever is left of the cycle. These clips are
            // cut from video that starts mid-motion and settles front-facing on
            // its final frame, so the tail is the pose to rest on — holding cell
            // 0 instead left her parked on a side glance for most of the cycle.
            // A clip that fills the whole cycle — `fps * seconds == cells` — has
            // no hold left over and simply plays. Derived rather than listed:
            // forty literal steps is not something anyone should keep in sync
            // with style.css by hand.
            let n = idle.cells
            cells = Array(0..<n)
            // A manifest whose cells do not fit the cycle (cells > fps*seconds)
            // would push the keyTimes past 1, and CAKeyframeAnimation needs them
            // rising from 0 to 1. Falling back to an even spread plays the clip
            // too slowly rather than not at all.
            let step = min(1 / (idle.fps * idle.seconds), 1 / Double(n))
            a.keyTimes = ((0..<n).map { step * Double($0) } + [1])
                .map { NSNumber(value: $0) }
        } else {
            cells = [0, 1, 0, 2, 1, 3, 0, 1, 0]
            a.keyTimes = [0, 0.325, 0.34, 0.525, 0.625, 0.64, 0.7375, 0.95, 0.965, 1.0]
        }
        a.values = cells.map { NSValue(rect: cell($0)) }
        a.duration = duration
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        return a
    }

    /// The ping-pong idle's steps, as (cell, seconds held).
    ///
    /// The other idles are one pass through the strip, which is why they are
    /// derived from `cells` and `fps` alone. This one is for a clip that ends
    /// somewhere other than it began — vera folds her arms and stays folded — so
    /// there is no wrap that is not a snap. She plays it out, holds at the far
    /// end, blinks from a second short range out and back, and then plays the
    /// whole gesture backwards to where she started. Every range is walked both
    /// ways; that is what the wrap costs.
    ///
    /// Whatever is left of `seconds` is the opening stance held, which is what
    /// makes the gesture occasional rather than constant — the same remainder the
    /// one-pass idles spend on their last cell.
    private static func pingPong(_ idle: Idle, _ play: (Int, Int)) -> [(cell: Int, hold: Double)] {
        let frame = 1 / idle.fps
        var steps = (play.0...play.1).map { (cell: $0, hold: frame) }
        for _ in 0..<max(idle.blinks, 1) {
            steps.append((cell: play.1, hold: idle.hold))
            if let blink = idle.blink {
                steps += (blink.0...blink.1).map { (cell: $0, hold: frame) }
                steps += (blink.0..<blink.1).reversed().map { (cell: $0, hold: frame) }
            }
        }
        steps += (play.0...play.1).reversed().map { (cell: $0, hold: frame) }
        let motion = steps.reduce(0) { $0 + $1.hold }
        return [(cell: play.0, hold: max(0, idle.seconds - motion))] + steps
    }

    // MARK: - Expression animations

    /// One keyframe of a reaction, in CSS terms: `x`/`y` are pixels in the design
    /// box, `deg` is a clockwise rotation. Converted to Core Animation's y-up,
    /// counter-clockwise convention in `transform(scale:)`.
    struct Frame {
        let t: Double
        var x: CGFloat = 0, y: CGFloat = 0
        var sx: CGFloat = 1, sy: CGFloat = 1
        var deg: CGFloat = 0

        func transform(scale: CGFloat) -> CATransform3D {
            // CSS composes left-to-right (translate, then scale, then rotate) and
            // CATransform3D*() concatenate onto the right, so the order matches.
            var t = CATransform3DMakeTranslation(x * scale, y * scale, 0)
            t = CATransform3DScale(t, sx, sy, 1)
            return CATransform3DRotate(t, deg * .pi / 180, 0, 0, 1)
        }
    }

    struct Reaction {
        let duration: CFTimeInterval
        let timing: CAMediaTimingFunctionName
        let frames: [Frame]
        var filter: [CIFilter] = []
    }

    /// style.css:1088–1160, ported. Signs are flipped relative to CSS because
    /// Core Animation's y axis points up and its rotations are counter-clockwise.
    static func reaction(_ expression: String) -> Reaction? {
        switch expression {
        case "happy":  // bodyBounce
            return Reaction(duration: 0.5, timing: .easeInEaseOut, frames: [
                Frame(t: 0), Frame(t: 0.3, y: 20), Frame(t: 0.5),
                Frame(t: 0.7, y: 12), Frame(t: 1),
            ])

        case "sad":  // bodyTremble + saturate(0.7) brightness(0.9)
            return Reaction(duration: 0.4, timing: .easeInEaseOut, frames: [
                Frame(t: 0, y: -2), Frame(t: 0.25, y: -3, deg: 0.5),
                Frame(t: 0.75, y: -3, deg: -0.5), Frame(t: 1, y: -2),
            ], filter: tint(saturation: 0.7, brightness: -0.06))

        case "surprised":  // bodyRecoil
            return Reaction(duration: 0.5, timing: .easeOut, frames: [
                Frame(t: 0), Frame(t: 0.15, y: 12, sx: 1.08, sy: 0.92),
                Frame(t: 0.30), Frame(t: 1),
            ])

        case "annoyed":  // bodyShake + sepia/saturate/hue-rotate(-10deg)
            return Reaction(duration: 0.4, timing: .easeInEaseOut, frames: [
                Frame(t: 0), Frame(t: 0.2, x: -2, deg: 1), Frame(t: 0.4, x: 2, deg: -1),
                Frame(t: 0.6, x: -2, deg: 1), Frame(t: 0.8, x: 2, deg: -1), Frame(t: 1),
            ], filter: tint(saturation: 1.8, brightness: 0.05, hueDegrees: -10))

        case "excited":  // bodyJump
            return Reaction(duration: 0.45, timing: .easeInEaseOut, frames: [
                Frame(t: 0), Frame(t: 0.25, y: 32, sx: 1.03, sy: 1.03),
                Frame(t: 0.5, sy: 0.97), Frame(t: 0.75, y: 24, sx: 1.03, sy: 1.03),
                Frame(t: 1),
            ])

        case "blush":  // bodyWobble + sepia/saturate/hue-rotate(-15deg)
            return Reaction(duration: 0.3, timing: .easeInEaseOut, frames: [
                Frame(t: 0), Frame(t: 0.25, y: 1, sx: 0.97, sy: 0.97, deg: 1.5),
                Frame(t: 0.75, y: 1, sx: 0.97, sy: 0.97, deg: -1.5), Frame(t: 1),
            ], filter: tint(saturation: 1.4, hueDegrees: -15))

        default:
            return nil  // neutral idles; thinking is static in the web app too
        }
    }

    /// CSS `filter:` chains, approximated with the two Core Image filters that
    /// cover them. Exact sepia() is not worth a third filter in the chain — the
    /// visible effect is the saturation and hue shift.
    private static func tint(saturation: CGFloat, brightness: CGFloat = 0,
                             hueDegrees: CGFloat = 0) -> [CIFilter] {
        var out: [CIFilter] = []
        if let c = CIFilter(name: "CIColorControls") {
            c.setValue(saturation, forKey: "inputSaturation")
            c.setValue(brightness, forKey: "inputBrightness")
            out.append(c)
        }
        if hueDegrees != 0, let h = CIFilter(name: "CIHueAdjust") {
            h.setValue(hueDegrees * .pi / 180, forKey: "inputAngle")
            out.append(h)
        }
        return out
    }

    /// Someone who asked for less motion gets a still sprite — the same call the
    /// web app's `prefers-reduced-motion` block makes.
    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}
