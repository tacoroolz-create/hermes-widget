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

    /// Her boots, measured up from the box's bottom edge (§4.2: neutral's alpha
    /// bbox bottom is 374.1 of 384). The shadow ellipse sits here, not at 0.
    static let feetFromBottom: CGFloat = 10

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
        guard let url = Bundle.main.url(forResource: name, withExtension: "png",
                                        subdirectory: "web/body_sprites"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        cache[name] = image
        return image
    }

    private static var cache: [String: CGImage] = [:]

    // MARK: - Idle

    /// idle_strip.png is four 296×444 cells: open · shut · glance-L · glance-R.
    private static func cell(_ i: Int) -> CGRect {
        CGRect(x: CGFloat(i) * 0.25, y: 0, width: 0.25, height: 1)
    }

    /// The `@keyframes hermesIdle` cycle from style.css, frame-for-frame.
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
        a.values = [0, 1, 0, 2, 1, 3, 0, 1, 0].map { NSValue(rect: cell($0)) }
        // Discrete mode wants one more keyTime than value: each pair brackets
        // the span that value is held for. These are the CSS percentages.
        a.keyTimes = [0, 0.325, 0.34, 0.525, 0.625, 0.64, 0.7375, 0.95, 0.965, 1.0]
        a.duration = 8
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        return a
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
        /// Whether the shadow ellipse plays `shadowShrink` — the states that jump.
        var jumps = false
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
            ], jumps: true)

        case "sad":  // bodyTremble + saturate(0.7) brightness(0.9)
            return Reaction(duration: 0.4, timing: .easeInEaseOut, frames: [
                Frame(t: 0, y: -2), Frame(t: 0.25, y: -3, deg: 0.5),
                Frame(t: 0.75, y: -3, deg: -0.5), Frame(t: 1, y: -2),
            ], filter: tint(saturation: 0.7, brightness: -0.06))

        case "surprised":  // bodyRecoil
            return Reaction(duration: 0.5, timing: .easeOut, frames: [
                Frame(t: 0), Frame(t: 0.15, y: 12, sx: 1.08, sy: 0.92),
                Frame(t: 0.30), Frame(t: 1),
            ], jumps: true)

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
            ], jumps: true)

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

    /// `@keyframes shadowShrink` — the ellipse pulls in while she is off the floor.
    static func shadowAnimation(duration: CFTimeInterval,
                                timing: CAMediaTimingFunctionName) -> CAAnimationGroup {
        let scale = CAKeyframeAnimation(keyPath: "transform")
        scale.values = [1.0, 0.5, 1.0, 0.6, 1.0].map {
            NSValue(caTransform3D: CATransform3DMakeScale($0, $0, 1))
        }
        scale.keyTimes = [0, 0.25, 0.5, 0.75, 1]

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1.0, 0.4, 1.0, 0.5, 1.0]
        fade.keyTimes = [0, 0.25, 0.5, 0.75, 1]

        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = duration
        group.timingFunction = CAMediaTimingFunction(name: timing)
        return group
    }

    /// Someone who asked for less motion gets a still sprite — the same call the
    /// web app's `prefers-reduced-motion` block makes.
    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}
