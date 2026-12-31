import AppKit
import QuartzCore

// Right-clicking Vera opens this. The menu-bar status item keeps the ordinary
// NSMenu: a status item cannot host a borderless panel, and a trail of bubbles
// from the menu bar would not start at her head.
//
// Tweak the colours, the corner radius, and the type here. Spacing, puff
// sizes, and the pop timing live in ThoughtLayout.swift.

private enum ThoughtChrome {
    /// Rounder than the "Hey" speech bubble, so this reads as a thought.
    static let cornerRadius: CGFloat = 20
    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)
    static let keyFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)

    static func keyLabel(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        var parts = ""
        let mods = item.keyEquivalentModifierMask
        if mods.contains(.control) { parts += "⌃" }
        if mods.contains(.option) { parts += "⌥" }
        if mods.contains(.shift) { parts += "⇧" }
        if mods.contains(.command) { parts += "⌘" }
        if item.keyEquivalent == " " {
            parts += "Space"
        } else {
            parts += item.keyEquivalent.uppercased()
        }
        return parts
    }
}

private struct ThoughtPalette {
    var top: NSColor
    var bottom: NSColor
    var edge: NSColor
    var hi: NSColor
    var text: NSColor
    var dim: NSColor
    var highlight: NSColor
    var mark: NSColor
    var shadow: NSColor?

    static func current(_ appearance: NSAppearance) -> ThoughtPalette {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) != .aqua
        if dark {
            // Same PS1 frame as the "Hey" bubble: silver line, blue panel.
            return ThoughtPalette(
                top: NSColor(red: 0.18, green: 0.32, blue: 0.70, alpha: 0.97),
                bottom: NSColor(red: 0.06, green: 0.13, blue: 0.38, alpha: 0.97),
                edge: NSColor(red: 0.10, green: 0.10, blue: 0.16, alpha: 1),
                hi: NSColor(red: 0.94, green: 0.94, blue: 0.98, alpha: 1),
                text: NSColor(red: 0.96, green: 0.96, blue: 1, alpha: 1),
                dim: NSColor(red: 0.72, green: 0.78, blue: 0.90, alpha: 1),
                highlight: NSColor(red: 0.36, green: 0.56, blue: 0.95, alpha: 1),
                mark: NSColor(red: 0.96, green: 0.96, blue: 1, alpha: 1),
                shadow: NSColor(red: 0.03, green: 0.05, blue: 0.14, alpha: 1))
        }
        return ThoughtPalette(
            top: NSColor(red: 0.97, green: 0.97, blue: 0.99, alpha: 0.98),
            bottom: NSColor(red: 0.78, green: 0.84, blue: 0.93, alpha: 0.98),
            edge: NSColor(red: 0.16, green: 0.16, blue: 0.22, alpha: 1),
            hi: NSColor.white,
            text: NSColor(red: 0.10, green: 0.12, blue: 0.20, alpha: 1),
            dim: NSColor(red: 0.32, green: 0.36, blue: 0.46, alpha: 1),
            highlight: NSColor(red: 0.55, green: 0.70, blue: 0.92, alpha: 1),
            mark: NSColor(red: 0.12, green: 0.16, blue: 0.28, alpha: 1),
            shadow: nil)
    }
}

/// One menu level: the cloud, plus the small bubbles that lead into it.
private final class ThoughtLevel {
    let menu: NSMenu
    let anchor: ThoughtLayout.Point
    let screen: ThoughtLayout.Rect
    let panel: ThoughtMenuPanel
    let view: ThoughtMenuView
    var puffs: [ThoughtPuffPanel]
    var laidWidth: Double
    var side: ThoughtLayout.Side

    init(menu: NSMenu, anchor: ThoughtLayout.Point, screen: ThoughtLayout.Rect,
         panel: ThoughtMenuPanel, view: ThoughtMenuView, puffs: [ThoughtPuffPanel],
         laidWidth: Double, side: ThoughtLayout.Side) {
        self.menu = menu
        self.anchor = anchor
        self.screen = screen
        self.panel = panel
        self.view = view
        self.puffs = puffs
        self.laidWidth = laidWidth
        self.side = side
    }

    func present(reduceMotion: Bool) {
        if reduceMotion {
            puffs.forEach { $0.orderFront(nil) }
            panel.orderFront(nil)
            return
        }
        for (index, puff) in puffs.enumerated() {
            puff.popIn(delay: Double(index) * ThoughtLayout.puffStagger)
        }
        panel.popIn(delay: Double(puffs.count) * ThoughtLayout.puffStagger)
    }

    func playClose() {
        panel.popOut(delay: ThoughtLayout.closeDelay(stepFromBubble: 0))
        for (index, puff) in puffs.enumerated() {
            let step = puffs.count - index
            puff.popOut(delay: ThoughtLayout.closeDelay(stepFromBubble: step))
        }
    }

    func orderOut() {
        panel.orderOut(nil)
        puffs.forEach { $0.orderOut(nil) }
    }
}

final class ThoughtMenuController {
    private var levels: [ThoughtLevel] = []
    private var retiring: [ThoughtLevel] = []
    private var monitors: [Any] = []
    private var hoverTimer: Timer?
    private var exitTimer: Timer?
    private var refreshTimer: Timer?
    private var hoverToken = 0
    private var typed = ""
    private var typedAt = Date.distantPast
    private weak var previousKey: NSWindow?
    private weak var anchorWindow: NSWindow?
    /// Set while `NSMenu.update()` runs, so a status-menu `menuWillOpen`
    /// caused by that refresh does not immediately dismiss the bubble.
    private(set) var isUpdating = false

    var isOpen: Bool { !levels.isEmpty }

    /// `host` is her window. A right-click there toggles the bubble instead of
    /// counting as a click outside.
    func show(menu: NSMenu, near anchor: NSPoint, beside host: NSWindow?) {
        dismissRetiring()
        let prior = levels.isEmpty ? NSApp.keyWindow : previousKey
        close(animated: false, restoreKey: false)
        anchorWindow = host
        isUpdating = true
        menu.update()
        enableReachableItems(menu)
        isUpdating = false
        guard let visible = visibleFrame(near: anchor, host: host),
              let level = makeLevel(menu: menu, anchor: layoutPoint(anchor), screen: layoutRect(visible))
        else { return }
        previousKey = prior
        levels = [level]
        wire(level)
        installMonitors()
        level.present(reduceMotion: Sprite.reduceMotion)
        level.panel.makeKey()
        startRefresh()
    }

    func close() {
        close(animated: true, restoreKey: true)
    }

    private func close(animated: Bool, restoreKey: Bool) {
        hoverTimer?.invalidate()
        hoverTimer = nil
        exitTimer?.invalidate()
        exitTimer = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        removeMonitors()
        let going = levels
        levels = []
        let restore = previousKey
        previousKey = nil
        if !going.isEmpty {
            retire(going, animated: animated)
        }
        if restoreKey { restore?.makeKey() }
    }

    // MARK: Levels

    private func makeLevel(menu: NSMenu, anchor: ThoughtLayout.Point,
                           screen: ThoughtLayout.Rect,
                           parent: ThoughtLayout.Rect? = nil,
                           submenu: Bool = false,
                           side: ThoughtLayout.Side = .right) -> ThoughtLevel? {
        let items = visibleItems(menu)
        guard !items.isEmpty else { return nil }
        let width = contentWidth(items)
        let specs = specs(for: items)
        let size = ThoughtLayout.bubbleSize(
            contentWidth: width,
            contentHeight: ThoughtLayout.contentHeight(specs: specs),
            maxHeight: screen.height - ThoughtLayout.margin * 2)
        let placed: ThoughtLayout.Placement
        if submenu, let parent {
            placed = ThoughtLayout.placeSubmenu(
                parent: parent, anchor: anchor, bubble: size, screen: screen,
                side: side)
        } else {
            placed = ThoughtLayout.place(anchor: anchor, bubble: size, screen: screen)
        }
        let frame = nsBox(placed.origin, placed.size)
        let panel = ThoughtMenuPanel(frame: frame)
        let view = ThoughtMenuView(frame: NSRect(origin: .zero, size: frame.size))
        view.items = items
        view.disclosureLeft = placed.side == .left
        panel.contentView = view
        let puffs = zip(ThoughtLayout.puffDiameters, placed.trail).map { pair in
            ThoughtPuffPanel(center: NSPoint(x: CGFloat(pair.1.x), y: CGFloat(pair.1.y)),
                             diameter: CGFloat(pair.0))
        }
        return ThoughtLevel(menu: menu, anchor: anchor, screen: screen, panel: panel, view: view,
                            puffs: puffs, laidWidth: width, side: placed.side)
    }

    private func wire(_ level: ThoughtLevel) {
        level.view.onHighlight = { [weak self, weak level] item in
            guard let self, let level else { return }
            self.highlighted(item, in: level)
        }
        level.view.onActivate = { [weak self] item in
            self?.activate(item)
        }
        level.view.onExit = { [weak self, weak level] in
            guard let self, let level else { return }
            self.pointerLeft(level)
        }
        level.view.onEnter = { [weak self] in
            self?.exitTimer?.invalidate()
        }
    }

    private func highlighted(_ item: NSMenuItem?, in level: ThoughtLevel) {
        hoverTimer?.invalidate()
        hoverToken += 1
        closeChildren(of: level, keeping: item?.submenu)
        guard let item, item.submenu != nil, item.isEnabled else { return }
        let token = hoverToken
        hoverTimer = Timer.scheduledTimer(withTimeInterval: ThoughtLayout.submenuDelay, repeats: false) {
            [weak self, weak level] _ in
            guard let self, let level, token == self.hoverToken else { return }
            self.openSubmenu(item, from: level)
        }
    }

    private func activate(_ item: NSMenuItem) {
        hoverTimer?.invalidate()
        if item.submenu != nil {
            guard let level = levels.first(where: { $0.view.items.contains { $0 === item } }) else { return }
            openSubmenu(item, from: level)
            return
        }
        guard item.isEnabled, let action = item.action else { return }
        let target = item.target
        close(animated: true, restoreKey: true)
        NSApp.sendAction(action, to: target, from: item)
    }

    private func openSubmenu(_ item: NSMenuItem, from level: ThoughtLevel) {
        guard let sub = item.submenu, item.isEnabled else { return }
        if let index = levels.firstIndex(where: { $0 === level }),
           index + 1 < levels.count, levels[index + 1].menu === sub {
            return
        }
        closeChildren(of: level, keeping: nil)
        isUpdating = true
        if let root = levels.first?.menu {
            root.update()
        }
        sub.update()
        enableReachableItems(sub)
        isUpdating = false
        if visibleItems(sub).isEmpty {
            sub.addItem(withTitle: "Nothing to show yet", action: nil, keyEquivalent: "")
        }
        guard let point = submenuAnchor(item, in: level),
              let visible = level.panel.screen?.visibleFrame ?? visibleFrame(containing: point),
              visible.width > 1, visible.height > 1,
              let child = makeLevel(menu: sub, anchor: layoutPoint(point), screen: layoutRect(visible),
                                    parent: layoutRect(level.panel.frame), submenu: true,
                                    side: level.side)
        else { return }
        wire(child)
        levels.append(child)
        child.present(reduceMotion: Sprite.reduceMotion)
        child.panel.makeKey()
    }

    private func closeChildren(of level: ThoughtLevel, keeping submenu: NSMenu?) {
        guard let index = levels.firstIndex(where: { $0 === level }), levels.count > index + 1 else { return }
        if let submenu, levels[index + 1].menu === submenu { return }
        let dropped = Array(levels[(index + 1)...])
        levels.removeSubrange((index + 1)...)
        retire(dropped, animated: true)
        levels.last?.panel.makeKey()
    }

    private func submenuAnchor(_ item: NSMenuItem, in level: ThoughtLevel) -> NSPoint? {
        guard let index = level.view.items.firstIndex(where: { $0 === item }),
              let local = level.view.disclosurePoint(for: index) else { return nil }
        let inWindow = level.view.convert(local, to: nil)
        return level.panel.convertToScreen(NSRect(origin: inWindow, size: .zero)).origin
    }

    private func pointerLeft(_ level: ThoughtLevel) {
        exitTimer?.invalidate()
        exitTimer = Timer.scheduledTimer(withTimeInterval: ThoughtLayout.submenuExitGrace, repeats: false) { [weak self, weak level] _ in
            guard let self, let level else { return }
            if self.pointerInside(level.panel) || self.pointerInsideDescendants(of: level) { return }
            self.closeChildren(of: level, keeping: nil)
        }
    }

    private func pointerInside(_ panel: NSPanel) -> Bool {
        panel.frame.insetBy(dx: -6, dy: -6).contains(NSEvent.mouseLocation)
    }

    private func pointerInsideDescendants(of level: ThoughtLevel) -> Bool {
        guard let index = levels.firstIndex(where: { $0 === level }) else { return false }
        return levels[(index + 1)...].contains { pointerInside($0.panel) }
    }

    private func retire(_ going: [ThoughtLevel], animated: Bool) {
        if !animated || Sprite.reduceMotion {
            going.forEach { $0.orderOut() }
            return
        }
        retiring.append(contentsOf: going)
        for level in going {
            level.panel.ignoresMouseEvents = true
            level.playClose()
        }
        let wait = ThoughtLayout.closeDuration
            + ThoughtLayout.closeStagger * Double(ThoughtLayout.puffDiameters.count + 1)
            + 0.04
        Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            for level in going {
                level.orderOut()
                self?.retiring.removeAll { $0 === level }
            }
        }
    }

    private func dismissRetiring() {
        retiring.forEach { $0.orderOut() }
        retiring = []
    }

    // MARK: Keys and clicks

    private func installMonitors() {
        removeMonitors()
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown],
            handler: { [weak self] event in
                guard let self, self.isOpen else { return event }
                if event.type == .keyDown { return self.handleKey(event) }
                if self.eventIsInside(event) { return event }
                // The click that dismisses a menu is not also a click on
                // whatever was underneath it.
                self.close(animated: true, restoreKey: true)
                return nil
            }) {
            monitors.append(local)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown],
            handler: { [weak self] _ in
                self?.close(animated: true, restoreKey: true)
            }) {
            monitors.append(global)
        }
    }

    private func removeMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
    }

    private func eventIsInside(_ event: NSEvent) -> Bool {
        let point = NSEvent.mouseLocation
        if levels.contains(where: { $0.panel.frame.insetBy(dx: -6, dy: -6).contains(point) }) { return true }
        if event.type == .rightMouseDown, let anchorWindow, anchorWindow.frame.contains(point) {
            return true
        }
        return false
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard let level = levels.last else { return event }
        switch event.keyCode {
        case 53:
            close(animated: true, restoreKey: true)
            return nil
        case 126:
            level.view.selectDelta(-1)
            return nil
        case 125:
            level.view.selectDelta(1)
            return nil
        case 36, 76:
            if let item = level.view.selectedItem { activate(item) }
            return nil
        case 49:
            if event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                if let item = level.view.selectedItem { activate(item) }
                return nil
            }
        case 123, 124:
            let arrow: ThoughtLayout.Arrow = event.keyCode == 123 ? .left : .right
            switch ThoughtLayout.submenuMove(side: level.side, arrow: arrow) {
            case .open:
                if let item = level.view.selectedItem, item.submenu != nil { activate(item) }
            case .close:
                if levels.count > 1 {
                    closeChildren(of: levels[levels.count - 2], keeping: nil)
                }
            }
            return nil
        default:
            break
        }
        if let item = itemMatchingKeyEquivalent(event, in: level.view.items) {
            activate(item)
            return nil
        }
        if event.modifierFlags.intersection([.command, .control]).isEmpty,
           let chars = event.charactersIgnoringModifiers, isTyping(chars) {
            noteType(chars, in: level)
            return nil
        }
        return event
    }

    private func itemMatchingKeyEquivalent(_ event: NSEvent, in items: [NSMenuItem]) -> NSMenuItem? {
        guard let chars = event.charactersIgnoringModifiers?.lowercased(), !chars.isEmpty else { return nil }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        return items.first { item in
            guard !item.keyEquivalent.isEmpty else { return false }
            let itemMods = item.keyEquivalentModifierMask.intersection([.command, .option, .control, .shift])
            return item.keyEquivalent.lowercased() == chars && itemMods == mods
        }
    }

    private func noteType(_ chars: String, in level: ThoughtLevel) {
        if Date().timeIntervalSince(typedAt) > 0.7 { typed = "" }
        typed += chars.lowercased()
        typedAt = Date()
        let titles = level.view.items.map { $0.isSeparatorItem ? "" : $0.title }
        if let index = ThoughtLayout.match(prefix: typed, titles: titles) {
            level.view.selectIndex(index)
        }
    }

    /// One scalar, a letter or a digit. Avoids the module's `Character` enum,
    /// which shadows `Swift.Character`.
    private func isTyping(_ text: String) -> Bool {
        guard text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first else { return false }
        return CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
    }

    // MARK: Keeping the rows current

    private func startRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.refreshOpenMenus()
        }
    }

    private func refreshOpenMenus() {
        for level in levels {
            let items = visibleItems(level.menu)
            let width = contentWidth(items)
            if items.count != level.view.items.count || abs(width - level.laidWidth) > 8 {
                relayout(level, items: items, width: width)
            } else {
                level.view.needsDisplay = true
            }
        }
    }

    private func relayout(_ level: ThoughtLevel, items: [NSMenuItem], width: Double) {
        guard !items.isEmpty else { return }
        let size = ThoughtLayout.bubbleSize(
            contentWidth: width,
            contentHeight: ThoughtLayout.contentHeight(specs: specs(for: items)),
            maxHeight: level.screen.height - ThoughtLayout.margin * 2)
        let placed: ThoughtLayout.Placement
        if let index = levels.firstIndex(where: { $0 === level }), index > 0 {
            let parent = layoutRect(levels[index - 1].panel.frame)
            placed = ThoughtLayout.placeSubmenu(
                parent: parent, anchor: level.anchor, bubble: size, screen: level.screen,
                side: level.side)
        } else {
            placed = ThoughtLayout.place(anchor: level.anchor, bubble: size, screen: level.screen)
        }
        level.laidWidth = width
        level.side = placed.side
        level.view.items = items
        level.view.disclosureLeft = placed.side == .left
        level.panel.setFrame(nsBox(placed.origin, placed.size), display: true)
        for (puff, center) in zip(level.puffs, placed.trail) {
            let side = puff.frame.width
            puff.setFrameOrigin(NSPoint(x: CGFloat(center.x) - side / 2,
                                        y: CGFloat(center.y) - side / 2))
        }
    }

    private func visibleItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.filter { !$0.isHidden }
    }

    private func specs(for items: [NSMenuItem]) -> [ThoughtLayout.ItemSpec] {
        items.map {
            ThoughtLayout.ItemSpec(separator: $0.isSeparatorItem, enabled: $0.isEnabled,
                                   submenu: $0.submenu != nil)
        }
    }

    private func contentWidth(_ items: [NSMenuItem]) -> Double {
        var widest = 0.0
        for item in items where !item.isSeparatorItem {
            let title = (item.title as NSString).size(withAttributes: [.font: ThoughtChrome.font]).width
            let key = ThoughtChrome.keyLabel(item)
            let keyWidth: CGFloat = key.isEmpty
                ? 0
                : (key as NSString).size(withAttributes: [.font: ThoughtChrome.keyFont]).width + 16
            let arrow: CGFloat = item.submenu == nil ? 0 : 18
            widest = max(widest, Double(title + keyWidth + arrow + 22))
        }
        return widest
    }

    /// `update()` greys an item out when the key window cannot perform it.
    /// The panel is not the responder that owns these actions, so turn back
    /// on anything the delegate (or the item's own target) can still run.
    private func enableReachableItems(_ menu: NSMenu) {
        for item in menu.deepItems {
            guard let action = item.action else { continue }
            // `?? NSApp` stays optional: NSApp is an implicitly unwrapped
            // optional, so the chain's type is NSObject? and `responds` will
            // not compile. Resolve a real object, then ask it.
            let resolved: NSObject?
            if let aimed = item.target as? NSObject {
                resolved = aimed
            } else if let delegate = NSApp.delegate as? NSObject {
                resolved = delegate
            } else {
                resolved = nil
            }
            if let resolved {
                if resolved.responds(to: action) { item.isEnabled = true }
            } else if NSApp.responds(to: action) {
                item.isEnabled = true
            }
        }
    }

    /// Her window's screen when she is on it. Otherwise the display whose
    /// frame contains the point. `NSScreen.main` is whichever display has
    /// the keyboard, which is the wrong one when she stands on the other.
    private func visibleFrame(near anchor: NSPoint, host: NSWindow?) -> NSRect? {
        if let screen = host?.screen {
            return screen.visibleFrame
        }
        return visibleFrame(containing: anchor)
    }

    private func visibleFrame(containing point: NSPoint) -> NSRect? {
        let screens = NSScreen.screens.map { screen in
            MenuPlacement.Display(
                frame: MenuPlacement.Rect(x: Double(screen.frame.minX), y: Double(screen.frame.minY),
                                          width: Double(screen.frame.width), height: Double(screen.frame.height)),
                visible: MenuPlacement.Rect(x: Double(screen.visibleFrame.minX), y: Double(screen.visibleFrame.minY),
                                            width: Double(screen.visibleFrame.width), height: Double(screen.visibleFrame.height)))
        }
        guard let found = MenuPlacement.display(containing: MenuPlacement.Point(x: Double(point.x), y: Double(point.y)),
                                                screens: screens) else { return nil }
        let visible = found.visible
        guard visible.width > 1, visible.height > 1 else { return nil }
        return NSRect(x: CGFloat(visible.x), y: CGFloat(visible.y),
                      width: CGFloat(visible.width), height: CGFloat(visible.height))
    }

    private func layoutPoint(_ point: NSPoint) -> ThoughtLayout.Point {
        ThoughtLayout.Point(x: Double(point.x), y: Double(point.y))
    }

    private func layoutRect(_ rect: NSRect) -> ThoughtLayout.Rect {
        ThoughtLayout.Rect(x: Double(rect.minX), y: Double(rect.minY),
                           width: Double(rect.width), height: Double(rect.height))
    }

    private func nsBox(_ origin: ThoughtLayout.Point, _ size: ThoughtLayout.Size) -> NSRect {
        NSRect(x: CGFloat(origin.x), y: CGFloat(origin.y),
               width: CGFloat(size.width), height: CGFloat(size.height))
    }

    deinit { removeMonitors() }
}

// MARK: - Windows

private final class ThoughtMenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        isMovable = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        isReleasedWhenClosed = false
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

private final class ThoughtPuffPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(center: NSPoint, diameter: CGFloat) {
        let side = diameter + 10
        let frame = NSRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hidesOnDeactivate = false
        isFloatingPanel = true
        isMovable = false
        ignoresMouseEvents = true
        animationBehavior = .none
        isReleasedWhenClosed = false
        contentView = ThoughtPuffView(frame: NSRect(origin: .zero, size: frame.size))
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

private extension NSWindow {
    func popIn(delay: TimeInterval) {
        contentView?.wantsLayer = true
        layoutIfNeeded()
        guard let view = contentView, let layer = view.layer else {
            orderFront(nil)
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.position = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        CATransaction.commit()

        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = [0.2, ThoughtLayout.popOvershoot, 1.0].map { NSNumber(value: $0) }
        scale.keyTimes = [0, 0.65, 1].map { NSNumber(value: $0) }
        scale.duration = ThoughtLayout.popDuration
        scale.beginTime = CACurrentMediaTime() + delay
        scale.fillMode = .backwards
        scale.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = NSNumber(value: 0)
        fade.toValue = NSNumber(value: 1)
        fade.duration = ThoughtLayout.popDuration * 0.45
        fade.beginTime = scale.beginTime
        fade.fillMode = .backwards

        layer.add(scale, forKey: "thought-pop")
        layer.add(fade, forKey: "thought-fade")
        orderFront(nil)
    }

    func popOut(delay: TimeInterval) {
        guard let layer = contentView?.layer else { return }
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = NSNumber(value: 1)
        scale.toValue = NSNumber(value: 0.15)
        scale.duration = ThoughtLayout.closeDuration
        scale.beginTime = CACurrentMediaTime() + delay
        scale.fillMode = .both
        scale.isRemovedOnCompletion = false
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = NSNumber(value: 1)
        fade.toValue = NSNumber(value: 0)
        fade.duration = ThoughtLayout.closeDuration
        fade.beginTime = scale.beginTime
        fade.fillMode = .both
        fade.isRemovedOnCompletion = false
        layer.add(scale, forKey: "thought-pop")
        layer.add(fade, forKey: "thought-fade")
    }
}

// MARK: - Drawing

private final class ThoughtPuffView: NSView {
    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        let palette = ThoughtPalette.current(effectiveAppearance)
        let path = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        NSGradient(starting: palette.top, ending: palette.bottom)?.draw(in: path, angle: -90)
        palette.edge.setStroke()
        path.lineWidth = 3
        path.stroke()
        palette.hi.setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private final class ThoughtMenuView: NSView {
    var items: [NSMenuItem] = [] {
        didSet {
            if let selection, selection >= items.count { self.selection = nil }
            clampScroll()
            needsDisplay = true
        }
    }
    var disclosureLeft = false
    var onHighlight: ((NSMenuItem?) -> Void)?
    var onActivate: ((NSMenuItem) -> Void)?
    var onExit: (() -> Void)?
    var onEnter: (() -> Void)?

    private var selection: Int?
    private var scroll: Double = 0
    private var pressed: Int?

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var selectedItem: NSMenuItem? {
        guard let selection, items.indices.contains(selection) else { return nil }
        return items[selection]
    }

    func selectDelta(_ delta: Int) {
        let visible = items.enumerated().compactMap { index, item -> Int? in
            if item.isSeparatorItem || (item.action == nil && item.submenu == nil) { return nil }
            return index
        }
        selectIndex(ThoughtLayout.step(selection: selection, visible: visible, delta: delta))
    }

    func selectIndex(_ index: Int?) {
        selection = index
        if let index, let span = ThoughtLayout.contentOffset(of: index, specs: specs) {
            let viewport = Double(bounds.height) - ThoughtLayout.padY * 2
            scroll = ThoughtLayout.reveal(rowMin: span.min, rowMax: span.max,
                                          viewport: viewport, offset: scroll,
                                          content: ThoughtLayout.contentHeight(specs: specs))
        }
        needsDisplay = true
        onHighlight?(selectedItem)
    }

    /// Outer edge of a row, in this view's coordinates. The child bubble
    /// anchors here.
    func disclosurePoint(for index: Int) -> NSPoint? {
        guard let row = rowFrames().first(where: { $0.index == index }) else { return nil }
        let x: CGFloat = disclosureLeft ? 0 : bounds.width
        return NSPoint(x: x, y: CGFloat(row.rect.midY))
    }

    override func layout() {
        super.layout()
        clampScroll()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let existing = trackingAreas
        existing.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let index = hitIndex(event)
        guard index != selection else { return }
        selection = index
        needsDisplay = true
        onHighlight?(item(at: index))
    }

    override func mouseEntered(with event: NSEvent) { onEnter?() }

    override func mouseExited(with event: NSEvent) { onExit?() }

    override func mouseDown(with event: NSEvent) {
        let index = hitIndex(event)
        pressed = index
        selection = index
        needsDisplay = true
        guard let item = item(at: index) else { return }
        onHighlight?(item)
        if item.submenu != nil { onActivate?(item) }
    }

    override func mouseUp(with event: NSEvent) {
        let index = hitIndex(event)
        if let pressed, pressed == index, let item = item(at: index), item.submenu == nil {
            onActivate?(item)
        }
        self.pressed = nil
    }

    override func scrollWheel(with event: NSEvent) {
        let content = ThoughtLayout.contentHeight(specs: specs)
        let viewport = Double(bounds.height) - ThoughtLayout.padY * 2
        scroll = ThoughtLayout.clampScroll(scroll - Double(event.scrollingDeltaY),
                                           content: content, viewport: viewport)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let palette = ThoughtPalette.current(effectiveAppearance)
        let body = bounds.insetBy(dx: 2, dy: 2)
        let radius = min(ThoughtChrome.cornerRadius, body.height / 2)
        let path = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
        NSGradient(starting: palette.top, ending: palette.bottom)?.draw(in: path, angle: -90)
        palette.edge.setStroke()
        path.lineWidth = 3
        path.stroke()
        palette.hi.setStroke()
        path.lineWidth = 1.5
        path.stroke()

        for row in rowFrames() {
            guard items.indices.contains(row.index) else { continue }
            let item = items[row.index]
            let rect = nsRect(row.rect)
            if item.isSeparatorItem {
                drawSeparator(at: rect.midY, palette: palette)
                continue
            }
            if row.index == selection {
                let bar = NSRect(x: 8, y: rect.minY + 1, width: bounds.width - 16, height: rect.height - 2)
                palette.highlight.setFill()
                NSBezierPath(rect: bar).fill()
            }
            if item.state == .on { drawMark(in: rect, palette: palette) }
            let actionable = item.isEnabled && (item.action != nil || item.submenu != nil)
            let color = actionable ? palette.text : palette.dim
            let key = ThoughtChrome.keyLabel(item)
            let keyWidth = key.isEmpty
                ? CGFloat(0)
                : (key as NSString).size(withAttributes: [.font: ThoughtChrome.keyFont]).width
            let reserve = keyWidth + (item.submenu == nil ? 6 : 22)
            let text = NSRect(x: rect.minX + 18, y: rect.minY,
                              width: max(CGFloat(0), rect.width - 18 - reserve), height: rect.height)
            draw(item.title, in: text, font: ThoughtChrome.font, color: color,
                 align: .left, shadow: palette.shadow)
            if !key.isEmpty {
                let keyRect = NSRect(x: rect.maxX - reserve, y: rect.minY,
                                     width: keyWidth, height: rect.height)
                draw(key, in: keyRect, font: ThoughtChrome.keyFont, color: palette.dim,
                     align: .right, shadow: nil)
            }
            if item.submenu != nil { drawArrow(in: rect, palette: palette) }
        }
        drawNotches(palette: palette)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var specs: [ThoughtLayout.ItemSpec] {
        items.map {
            ThoughtLayout.ItemSpec(separator: $0.isSeparatorItem, enabled: $0.isEnabled,
                                   submenu: $0.submenu != nil)
        }
    }

    private func rowFrames() -> [ThoughtLayout.RowFrame] {
        let bubble = ThoughtLayout.Size(width: Double(bounds.width), height: Double(bounds.height))
        return ThoughtLayout.rows(specs: specs, bubble: bubble, scroll: scroll)
    }

    private func clampScroll() {
        let content = ThoughtLayout.contentHeight(specs: specs)
        let viewport = Double(bounds.height) - ThoughtLayout.padY * 2
        scroll = ThoughtLayout.clampScroll(scroll, content: content, viewport: viewport)
    }

    private func hitIndex(_ event: NSEvent) -> Int? {
        let local = convert(event.locationInWindow, from: nil)
        let bubble = ThoughtLayout.Size(width: Double(bounds.width), height: Double(bounds.height))
        let point = ThoughtLayout.Point(x: Double(local.x), y: Double(local.y))
        return ThoughtLayout.hit(point: point, rows: rowFrames(),
                                 viewport: ThoughtLayout.viewport(bubble: bubble), specs: specs)
    }

    private func item(at index: Int?) -> NSMenuItem? {
        guard let index, items.indices.contains(index) else { return nil }
        return items[index]
    }

    private func nsRect(_ rect: ThoughtLayout.Rect) -> NSRect {
        NSRect(x: CGFloat(rect.x), y: CGFloat(rect.y),
               width: CGFloat(rect.width), height: CGFloat(rect.height))
    }

    private func draw(_ text: String, in rect: NSRect, font: NSFont, color: NSColor,
                      align: NSTextAlignment, shadow: NSColor?) {
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = .byTruncatingTail
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        if let shadow {
            let drop = NSShadow()
            drop.shadowColor = shadow
            drop.shadowOffset = NSSize(width: 1, height: -1)
            drop.shadowBlurRadius = 0
            attributes[.shadow] = drop
        }
        let drawn = NSAttributedString(string: text, attributes: attributes)
        let height = drawn.size().height
        drawn.draw(in: NSRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height))
    }

    private func drawSeparator(at y: CGFloat, palette: ThoughtPalette) {
        palette.edge.setStroke()
        let line = NSBezierPath()
        line.move(to: NSPoint(x: 12, y: y))
        line.line(to: NSPoint(x: bounds.width - 12, y: y))
        line.lineWidth = 2
        line.stroke()
        palette.hi.setStroke()
        let hi = NSBezierPath()
        hi.move(to: NSPoint(x: 12, y: y + 1))
        hi.line(to: NSPoint(x: bounds.width - 12, y: y + 1))
        hi.lineWidth = 1
        hi.stroke()
    }

    private func drawMark(in rect: NSRect, palette: ThoughtPalette) {
        let mark = NSRect(x: rect.minX, y: rect.midY - 4, width: 8, height: 8)
        palette.edge.setFill()
        NSBezierPath(rect: mark.offsetBy(dx: 1, dy: -1)).fill()
        palette.mark.setFill()
        NSBezierPath(rect: mark).fill()
    }

    private func drawArrow(in rect: NSRect, palette: ThoughtPalette) {
        let mid = rect.midY
        let path = NSBezierPath()
        if disclosureLeft {
            path.move(to: NSPoint(x: rect.maxX - 8, y: mid))
            path.line(to: NSPoint(x: rect.maxX, y: mid + 4))
            path.line(to: NSPoint(x: rect.maxX, y: mid - 4))
        } else {
            path.move(to: NSPoint(x: rect.maxX, y: mid))
            path.line(to: NSPoint(x: rect.maxX - 8, y: mid + 4))
            path.line(to: NSPoint(x: rect.maxX - 8, y: mid - 4))
        }
        path.close()
        palette.text.setFill()
        path.fill()
    }

    private func drawNotches(palette: ThoughtPalette) {
        let content = ThoughtLayout.contentHeight(specs: specs)
        let viewport = Double(bounds.height) - ThoughtLayout.padY * 2
        if scroll > 0.5 { notch(up: true, palette: palette) }
        if scroll + viewport < content - 0.5 { notch(up: false, palette: palette) }
    }

    private func notch(up: Bool, palette: ThoughtPalette) {
        let path = NSBezierPath()
        let mid = bounds.midX
        let y: CGFloat = up ? bounds.height - 8 : 7
        let tip: CGFloat = up ? 4 : -4
        path.move(to: NSPoint(x: mid - 4, y: y))
        path.line(to: NSPoint(x: mid + 4, y: y))
        path.line(to: NSPoint(x: mid, y: y + tip))
        path.close()
        palette.hi.setFill()
        path.fill()
    }
}
