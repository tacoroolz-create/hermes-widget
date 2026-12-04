import AppKit
import QuartzCore

/// The always-on-screen sprite: a borderless, transparent, floating window
/// containing the character, and the lens glow for whoever has one.
final class SpriteWindowController: NSWindowController {
    /// Fired on a click that was not a drag.
    var onClick: (() -> Void)?
    /// Files or folders were dropped on her.
    var onDrop: (([URL]) -> Void)? {
        didSet { spriteView.onDrop = onDrop }
    }
    /// The right-click / status-bar menu, shared with the menu bar item.
    var contextMenu: NSMenu? { didSet { spriteView.menu = contextMenu } }

    private let spriteView = SpriteView()

    /// Design-box multiplier. 384pt of sprite is a lot of desktop on a laptop,
    /// so the default is deliberately below 1.
    var scale: CGFloat {
        get { CGFloat(UserDefaults.standard.object(forKey: "spriteScale") as? Double ?? 0.75) }
        set {
            UserDefaults.standard.set(Double(newValue), forKey: "spriteScale")
            resize()
        }
    }

    init() {
        let window = SpriteWindow(
            contentRect: NSRect(origin: .zero, size: Sprite.box),
            styleMask: .borderless, backing: .buffered, defer: false)

        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false           // a window shadow would trace the
                                           // alpha silhouette and read as grime
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.ignoresMouseEvents = false
        window.isMovableByWindowBackground = false  // we drive the drag ourselves
        window.contentView = spriteView

        super.init(window: window)

        spriteView.onClick = { [weak self] in self?.onClick?() }
        resize()
        restorePosition()
        set(expression: "neutral")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Geometry

    /// Where the top of her head is, in screen coordinates — the bubble anchor.
    var headAnchor: NSPoint {
        guard let f = window?.frame else { return .zero }
        return NSPoint(x: f.midX, y: f.minY + Sprite.headFromBottom * scale)
    }

    private func resize() {
        guard let window else { return }
        let size = NSSize(width: Sprite.box.width * scale, height: Sprite.box.height * scale)
        // Grow from the feet, not the top-left, so a resize does not lift her
        // off the spot the user parked her on.
        let origin = NSPoint(x: window.frame.midX - size.width / 2, y: window.frame.minY)
        window.setFrame(NSRect(origin: origin, size: size), display: true)
        spriteView.scale = scale
        clampToScreen()
    }

    private func restorePosition() {
        guard let window else { return }
        let saved = UserDefaults.standard.string(forKey: "spriteOrigin")
        if let saved, case let p = NSPointFromString(saved), p != .zero {
            window.setFrameOrigin(p)
            clampToScreen()
        } else {
            resetPosition()
        }
    }

    func savePosition() {
        guard let window else { return }
        UserDefaults.standard.set(NSStringFromPoint(window.frame.origin), forKey: "spriteOrigin")
    }

    /// Bottom-right of the main screen, a comfortable margin in.
    func resetPosition() {
        guard let window, let screen = NSScreen.main else { return }
        let v = screen.visibleFrame
        window.setFrameOrigin(NSPoint(x: v.maxX - window.frame.width - 40, y: v.minY + 20))
        savePosition()
    }

    /// Keep her reachable — a display change or a resize must not strand her
    /// somewhere the cursor cannot follow.
    func clampToScreen() {
        guard let window else { return }
        let f = window.frame
        let v = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        guard !v.isEmpty else { return }
        let x = min(max(f.minX, v.minX - f.width / 3), v.maxX - f.width * 2 / 3)
        let y = min(max(f.minY, v.minY), v.maxY - f.height)
        if x != f.minX || y != f.minY { window.setFrameOrigin(NSPoint(x: x, y: y)) }
    }

    // MARK: - Expression

    func set(expression: String) {
        guard !spriteView.isFocusing else { return }
        guard Sprite.file[expression] != nil else { return set(expression: "neutral") }
        spriteView.play(expression: expression)
    }

    /// Countdown text during a focus session. Nil hides it.
    func setFocusCountdown(_ text: String?) {
        spriteView.setFocusCountdown(text)
    }

    /// Intro once, then the idle loop, if those frames are next to the
    /// character. Missing art leaves the pose she already has.
    func beginFocus() {
        spriteView.beginFocus(artwork: Sprite.directory)
    }

    func pauseFocusAnimation() { spriteView.freezeFocus() }

    func resumeFocusAnimation() { spriteView.unfreezeFocus() }

    /// Outro once, then her ordinary idle. Safe to call when no art loaded.
    func endFocus() {
        spriteView.endFocus()
    }

    /// Redraw whatever is showing. Called after the character changes: the
    /// expression is unchanged, but the artwork behind it is not.
    func refresh() { spriteView.refresh() }

    var isVisible: Bool { window?.isVisible ?? false }

    func setVisible(_ visible: Bool) {
        if visible { window?.orderFront(nil) } else { window?.orderOut(nil) }
    }
}

// MARK: - Window

/// One-shot focus sequences need a delegate, and the view cannot be one
/// without inheriting NSObject twice. The handler is replaced per clip.
private final class FocusAnimationStop: NSObject, CAAnimationDelegate {
    var handler: (() -> Void)?
    func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        // A clip removed early reports finished == false. Leave `handler`
        // alone so the sequence that replaced it still gets its callback.
        guard flag, let done = handler else { return }
        handler = nil
        done()
    }
}

/// Borderless windows refuse key status by default, which is what we want: the
/// sprite must never steal focus from the chat's text field when clicked.
private final class SpriteWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - View

private final class SpriteView: NSView {
    var onClick: (() -> Void)?
    var onDrop: (([URL]) -> Void)?
    var scale: CGFloat = 1 { didSet { layoutLayers() } }

    private let bodyLayer = CALayer()
    /// #body-glow. A sublayer of the body, not a sibling, so it rides the
    /// reaction transforms instead of detaching from the face mid-bounce.
    private let glowLayer = CAGradientLayer()
    /// mm:ss, drawn over the sprite for the length of a focus session.
    private let countdownLayer = CATextLayer()
    private var expression = ""
    /// While set, chat expressions must not replace the focus frames.
    private(set) var isFocusing = false
    private var focusIntro: [CGImage] = []
    private var focusLoop: [CGImage] = []
    private var focusOutro: [CGImage] = []
    private var focusFPS = FocusFrames.fps
    private let focusDone = FocusAnimationStop()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // Required on macOS — without it CALayer.filters is silently ignored,
        // and the sad / annoyed / blush colour shifts never appear.
        layerUsesCoreImageFilters = true

        // `resizeAspect` is CSS `background-size: contain`, which is how the web
        // app fits the emotion PNGs. The idle strip's cells share the box's 2:3
        // aspect exactly, so the same gravity reproduces its `400% 100%` too.
        bodyLayer.contentsGravity = .resizeAspect
        // Nearest-neighbour in both directions, matching `image-rendering: pixelated`.
        bodyLayer.magnificationFilter = .nearest
        bodyLayer.minificationFilter = .nearest
        bodyLayer.anchorPoint = CGPoint(x: 0.5, y: 0)  // CSS transform-origin: center bottom

        glowLayer.type = .radial
        glowLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        glowLayer.endPoint = CGPoint(x: 1, y: 1)
        glowLayer.compositingFilter = "screenBlendMode"  // CSS mix-blend-mode: screen
        glowLayer.isHidden = true
        bodyLayer.addSublayer(glowLayer)

        countdownLayer.alignmentMode = .center
        countdownLayer.font = NSFont.monospacedSystemFont(ofSize: 16, weight: .semibold)
        countdownLayer.fontSize = 16
        countdownLayer.foregroundColor = NSColor.white.cgColor
        countdownLayer.shadowColor = NSColor.black.cgColor
        countdownLayer.shadowOpacity = 1
        countdownLayer.shadowRadius = 2
        countdownLayer.shadowOffset = CGSize(width: 0, height: -1)
        countdownLayer.contentsScale = 2
        countdownLayer.isHidden = true
        layer?.addSublayer(bodyLayer)
        layer?.addSublayer(countdownLayer)

        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { false }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)  // never animate a resize or a move
        bodyLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        bodyLayer.position = CGPoint(x: bounds.midX, y: 0)
        countdownLayer.frame = CGRect(x: 8, y: bounds.height - 28 * scale,
                                      width: max(0, bounds.width - 16), height: 22 * scale)
        countdownLayer.fontSize = 16 * scale
        countdownLayer.contentsScale = window?.backingScaleFactor ?? 2
        if let g = Sprite.glow {
            // Design-box px into the body layer's own (y-up, feet-at-zero) space.
            glowLayer.bounds = CGRect(x: 0, y: 0, width: g.size * scale, height: g.size * scale)
            glowLayer.position = CGPoint(x: g.x * scale,
                                         y: (Sprite.box.height - g.y) * scale)
            glowLayer.cornerRadius = g.size * scale / 2
            glowLayer.colors = [g.color.copy(alpha: 0.85)!, g.color.copy(alpha: 0.35)!,
                                g.color.copy(alpha: 0)!]
            glowLayer.locations = [0, 0.35, 0.7]
        }
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let s = window?.backingScaleFactor ?? 2
        layer?.contentsScale = s
        bodyLayer.contentsScale = s
    }

    // MARK: Animation

    /// Replay the current expression so it re-reads Sprite.image.
    func refresh() { play(expression: expression.isEmpty ? "neutral" : expression) }

    func play(expression: String) {
        let changed = expression != self.expression
        self.expression = expression

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bodyLayer.contents = Sprite.image(expression)
        bodyLayer.removeAllAnimations()

        let reaction = Sprite.reaction(expression)
        bodyLayer.filters = Sprite.usesReactionTint ? (reaction?.filter ?? []) : []

        glowLayer.isHidden = Sprite.glow == nil
        if Sprite.glow != nil {
            layoutLayers()
            if Sprite.reduceMotion {
                glowLayer.opacity = 0.6
            } else if glowLayer.animation(forKey: "glow") == nil {
                glowLayer.add(Sprite.glowAnimation(), forKey: "glow")
            }
        }

        if expression == "neutral" {
            bodyLayer.contentsRect = Sprite.restRect
            if !Sprite.reduceMotion {
                bodyLayer.add(Sprite.idleAnimation(), forKey: "idle")
            }
        } else {
            bodyLayer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        CATransaction.commit()

        // One-shot reactions fire on the change, not on every streamed chunk.
        guard changed, !Sprite.reduceMotion, let reaction, expression != "neutral" else { return }

        let a = CAKeyframeAnimation(keyPath: "transform")
        a.values = reaction.frames.map { NSValue(caTransform3D: $0.transform(scale: scale)) }
        a.keyTimes = reaction.frames.map { NSNumber(value: $0.t) }
        a.duration = reaction.duration
        a.timingFunction = CAMediaTimingFunction(name: reaction.timing)
        bodyLayer.add(a, forKey: "reaction")
    }

    // MARK: Focus

    func setFocusCountdown(_ text: String?) {
        if let text {
            countdownLayer.string = text
            countdownLayer.isHidden = false
        } else {
            countdownLayer.isHidden = true
        }
    }

    func beginFocus(artwork: URL?) {
        isFocusing = true
        let clip = artwork.map { FocusFrames.load(artwork: $0) } ?? .empty
        focusFPS = clip.fps
        focusIntro = Self.images(clip.intro)
        focusLoop = Self.images(clip.loop)
        focusOutro = Self.images(clip.outro)
        unfreezeFocus()
        bodyLayer.removeAnimation(forKey: "idle")
        bodyLayer.removeAnimation(forKey: "reaction")
        bodyLayer.removeAnimation(forKey: "focus")
        // No art, or none of it decoded: stay in the ordinary pose and let
        // the countdown be the whole session.
        guard !focusIntro.isEmpty || !focusLoop.isEmpty || !focusOutro.isEmpty else {
            play(expression: "neutral")
            isFocusing = true
            return
        }
        // Idle cell 0 sits ~15px left of neutral.png. These frames are lined
        // up with neutral.png, so the handoff fades instead of jumping.
        crossfade()
        if focusIntro.isEmpty {
            showFocusLoop()
        } else {
            playFrames(focusIntro, looping: false) { [weak self] in
                self?.showFocusLoop()
            }
        }
    }

    func endFocus() {
        guard isFocusing else { return }
        unfreezeFocus()
        bodyLayer.removeAnimation(forKey: "focus")
        guard !focusOutro.isEmpty else {
            finishFocus()
            return
        }
        playFrames(focusOutro, looping: false) { [weak self] in
            self?.finishFocus()
        }
    }

    /// Pause the frame clock without leaving the session. A missing strip
    /// has nothing to freeze, and the countdown is the controller's.
    func freezeFocus() {
        guard isFocusing, bodyLayer.speed != 0 else { return }
        let paused = bodyLayer.convertTime(CACurrentMediaTime(), from: nil)
        bodyLayer.speed = 0
        bodyLayer.timeOffset = paused
    }

    func unfreezeFocus() {
        guard bodyLayer.speed == 0 else { return }
        let paused = bodyLayer.timeOffset
        bodyLayer.speed = 1
        bodyLayer.timeOffset = 0
        bodyLayer.beginTime = 0
        bodyLayer.beginTime = bodyLayer.convertTime(CACurrentMediaTime(), from: nil) - paused
    }

    private func showFocusLoop() {
        guard isFocusing else { return }
        if focusLoop.isEmpty {
            if let last = focusIntro.last ?? focusOutro.last {
                bodyLayer.contents = last
                bodyLayer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
            }
            return
        }
        // intro's last cell is loop's first, so starting at 0 does not pop.
        playFrames(focusLoop, looping: true, done: nil)
    }

    private func finishFocus() {
        isFocusing = false
        countdownLayer.isHidden = true
        focusIntro = []
        focusLoop = []
        focusOutro = []
        // outro_060 is the neutral pose. The idle strip's rest cell is not,
        // so this return fades rather than sliding her sideways.
        crossfade()
        play(expression: "neutral")
    }

    /// The lounge fills the cell (about x=30…287 of 296). The cell and the
    /// sprite box are both 2:3, and `resizeAspect` shows the whole cell, so
    /// that width stays inside the window.
    private func crossfade() {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.35
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        bodyLayer.add(fade, forKey: "focus-fade")
    }

    private func playFrames(_ images: [CGImage], looping: Bool, done: (() -> Void)?) {
        guard let first = images.first else {
            done?()
            return
        }
        bodyLayer.contents = first
        bodyLayer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = images
        animation.duration = Double(images.count) / focusFPS
        animation.calculationMode = .discrete
        animation.repeatCount = looping ? .infinity : 1
        animation.isRemovedOnCompletion = false
        animation.fillMode = .forwards
        if let done, !looping {
            focusDone.handler = done
            animation.delegate = focusDone
        }
        bodyLayer.add(animation, forKey: "focus")
    }

    private static func images(_ urls: [URL]) -> [CGImage] {
        urls.compactMap { url in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return image
        }
    }

    // MARK: Mouse
    //
    // ponytail: no hit-test code here. AppKit already passes clicks over a
    // non-opaque window's fully transparent pixels through to whatever is
    // behind, so the sprite's silhouette *is* the hit region for free — as long
    // as nothing in this view paints an opaque background. If that ever stops
    // holding, the fallback is a global NSEvent.mouseMoved monitor toggling
    // window.ignoresMouseEvents against the alpha at the cursor.

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let before = window.frame.origin
        // Runs its own event loop until mouse-up, with the OS's drag semantics
        // (snapping, multi-display handoff). Whether she actually moved is then
        // the click-vs-drag answer — no threshold to hand-tune.
        window.performDrag(with: event)

        let moved = hypot(window.frame.origin.x - before.x, window.frame.origin.y - before.y)
        if moved < 3, event.clickCount == 2 {
            // One click is a grab, two is a knock: a single click lands every
            // time you reach for her to move her, and the chat popping open
            // for that was the most-misheard gesture she had.
            onClick?()
        } else if moved >= 3 {
            (window.windowController as? SpriteWindowController)?.savePosition()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu else { return super.rightMouseDown(with: event) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    // MARK: Drag and drop
    //
    // Dragging onto a character on the desktop is the gesture the whole app is
    // arguing for: the file is already on screen, and the alternative is a path
    // typed out or a Finder window opened to fetch one.

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        urls(from: sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = urls(from: sender)
        guard !files.isEmpty else { return false }
        onDrop?(files)
        return true
    }

    private func urls(from sender: NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}
