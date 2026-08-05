import AppKit

/// The "Hey" speech bubble.
///
/// Its own borderless window rather than a layer inside the sprite window, so
/// it can float clear of the sprite's bounds and past the screen edge she is
/// parked against — which is exactly what a DOM element in the web app could
/// not do, and half the reason the sprite is native at all.
final class BubbleWindowController: NSWindowController {
    var onClick: (() -> Void)?

    private let bubble = BubbleView()
    private var dismissTimer: Timer?
    private static let size = NSSize(width: 116, height: 62)
    private static let visibleFor: TimeInterval = 6

    init() {
        let window = BubbleWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.contentView = bubble

        super.init(window: window)
        bubble.onClick = { [weak self] in
            self?.hide()
            self?.onClick?()
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// `head` is the top of her head in screen coordinates; the tail points at it.
    func show(at head: NSPoint) {
        guard let window else { return }

        // Up and to the right of her head, then pulled back inside the screen —
        // and if that pushes it across her, flip to her left instead.
        let visible = (NSScreen.screens.first { $0.frame.contains(head) } ?? NSScreen.main)?
            .visibleFrame ?? .zero
        var x = head.x - BubbleView.tailInset
        if x + Self.size.width > visible.maxX - 4 {
            x = head.x + BubbleView.tailInset - Self.size.width
            bubble.tailOnRight = true
        } else {
            bubble.tailOnRight = false
        }
        let y = min(head.y + 6, visible.maxY - Self.size.height - 4)
        window.setFrameOrigin(NSPoint(x: max(x, visible.minX + 4), y: y))

        window.alphaValue = 0
        window.orderFront(nil)
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.18
            window.animator().alphaValue = 1
        }

        dismissTimer?.invalidate()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: Self.visibleFor, repeats: false) {
            [weak self] _ in self?.hide()
        }
    }

    func hide() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        guard let window, window.isVisible else { return }
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.15
            window.animator().alphaValue = 0
        } completionHandler: {
            window.orderOut(nil)
        }
    }

}

private final class BubbleWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A comic bubble in the skin's PS1 palette: silver double frame over a blue
/// gradient, hard corners, and a stepped tail that reads as pixel art rather
/// than a smooth vector point.
private final class BubbleView: NSView {
    var onClick: (() -> Void)?
    var tailOnRight = false { didSet { needsDisplay = true } }

    /// How far in from the bubble's edge the tail sits — also how far the
    /// bubble is offset from the head so the tail lands on it.
    static let tailInset: CGFloat = 22
    private static let tailHeight: CGFloat = 12

    private let frameHi = NSColor(red: 0.94, green: 0.94, blue: 0.97, alpha: 1)  // --frame-hi
    private let frameEdge = NSColor(red: 0.16, green: 0.16, blue: 0.22, alpha: 1)  // --frame-edge
    private let panelTop = NSColor(red: 0.16, green: 0.29, blue: 0.67, alpha: 1)  // --panel-top
    private let panelBot = NSColor(red: 0.05, green: 0.12, blue: 0.36, alpha: 1)  // --panel-bot

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let body = NSRect(x: 1, y: Self.tailHeight + 1,
                          width: bounds.width - 2,
                          height: bounds.height - Self.tailHeight - 2)
        let tailX = tailOnRight ? bounds.maxX - Self.tailInset : Self.tailInset

        let path = NSBezierPath()
        path.move(to: NSPoint(x: body.minX, y: body.minY))
        // Stepped tail — two segments, so it keeps its shape at any scale.
        path.line(to: NSPoint(x: tailX - 9, y: body.minY))
        path.line(to: NSPoint(x: tailX - 3, y: body.minY - Self.tailHeight + 5))
        path.line(to: NSPoint(x: tailX + 3, y: body.minY - Self.tailHeight + 5))
        path.line(to: NSPoint(x: tailX + 2, y: body.minY - Self.tailHeight))
        path.line(to: NSPoint(x: tailX + 11, y: body.minY))
        path.line(to: NSPoint(x: body.maxX, y: body.minY))
        path.line(to: NSPoint(x: body.maxX, y: body.maxY))
        path.line(to: NSPoint(x: body.minX, y: body.maxY))
        path.close()

        NSGradient(starting: panelTop, ending: panelBot)?.draw(in: path, angle: -90)

        frameEdge.setStroke()
        path.lineWidth = 3
        path.stroke()
        frameHi.setStroke()
        path.lineWidth = 1.5
        path.stroke()

        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(red: 0.03, green: 0.06, blue: 0.16, alpha: 1)  // --text-shadow
        shadow.shadowOffset = NSSize(width: 1, height: -1)
        shadow.shadowBlurRadius = 0

        // 'Press Start 2P' is a webfont the page pulls from Google — not
        // available to AppKit. A bold monospace at this size reads as the same
        // family of thing, and needs nothing bundled or downloaded.
        let text = NSAttributedString(string: "Hey", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 17, weight: .bold),
            .foregroundColor: NSColor(red: 0.96, green: 0.96, blue: 1, alpha: 1),  // --text
            .paragraphStyle: style,
            .shadow: shadow,
        ])
        let h = text.size().height
        text.draw(in: NSRect(x: body.minX, y: body.midY - h / 2, width: body.width, height: h))
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
}
