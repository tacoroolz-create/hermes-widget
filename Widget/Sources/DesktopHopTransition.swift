import AppKit
import QuartzCore

/// Hops the desktop sprite on and off the active screen when Vera City
/// hides or returns. Reduce Motion skips the travel and just shows or hides.
enum DesktopHopTransition {
    static func hopOut(sprite: SpriteWindowController, completion: (() -> Void)? = nil) {
        guard let window = sprite.window else {
            sprite.setVisible(true)
            completion?()
            return
        }
        let rest = window.frame.origin
        sprite.savePosition()
        let screen = window.screen ?? NSScreen.main
        let hiddenY = (screen?.frame.minY ?? 0) - window.frame.height - 12
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.setFrameOrigin(rest)
            sprite.setVisible(true)
            completion?()
            return
        }
        window.setFrameOrigin(NSPoint(x: rest.x, y: hiddenY))
        sprite.setVisible(true)
        animate(window: window, to: rest, duration: 0.55, overshoot: 18, completion: completion)
    }

    static func hopIn(sprite: SpriteWindowController, completion: (() -> Void)? = nil) {
        guard let window = sprite.window, sprite.isVisible else {
            sprite.setVisible(false)
            completion?()
            return
        }
        sprite.savePosition()
        let rest = window.frame.origin
        let screen = window.screen ?? NSScreen.main
        let hiddenY = (screen?.frame.minY ?? 0) - window.frame.height - 12
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            sprite.setVisible(false)
            window.setFrameOrigin(rest)
            completion?()
            return
        }
        animate(window: window, to: NSPoint(x: rest.x, y: hiddenY), duration: 0.42, overshoot: 0) {
            sprite.setVisible(false)
            window.setFrameOrigin(rest)
            completion?()
        }
    }

    private static func animate(window: NSWindow,
                                to target: NSPoint,
                                duration: TimeInterval,
                                overshoot: CGFloat,
                                completion: (() -> Void)?) {
        let start = window.frame.origin
        let started = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { timer in
            let t = min(1, (CACurrentMediaTime() - started) / duration)
            let eased = spring(t)
            var y = start.y + (target.y - start.y) * eased
            if overshoot > 0, t > 0.72 {
                let bump = sin((t - 0.72) / 0.28 * .pi) * overshoot * (1 - t)
                y += bump
            }
            window.setFrameOrigin(NSPoint(x: target.x, y: y))
            if t >= 1 {
                timer.invalidate()
                window.setFrameOrigin(target)
                completion?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Ease-out with a little extra travel so the hop reads as a spring.
    private static func spring(_ t: Double) -> CGFloat {
        let u = 1 - t
        return CGFloat(1 - u * u * u)
    }
}
