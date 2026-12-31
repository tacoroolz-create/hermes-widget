import Foundation

/// Where Vera's thought-bubble menu sits, and where the little bubbles that
/// lead up to it sit. Screen coordinates, origin at the bottom left, matching
/// AppKit. No AppKit types, so the harness compiles this file by itself.
///
/// Tweak the look here:
///   trailGap          space between her head and the menu
///   puffDiameters     the two or three leading bubbles, small to large
///   puffStagger       delay between those bubbles (kept inside 60–90ms)
///   popOvershoot      how far the pop grows past full size before settling
///   popDuration       length of one pop
///   closeDuration     how fast a bubble shrinks away
///   closeStagger      delay between bubbles on the way out
///   padX / padY       room inside the bubble around the rows
///   rowHeight         one menu row
///   corner-radius and colours live in ThoughtMenuWindow.swift
enum ThoughtLayout {

    struct Point: Equatable {
        var x: Double
        var y: Double
    }

    struct Size: Equatable {
        var width: Double
        var height: Double
    }

    struct Rect: Equatable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        var maxX: Double { x + width }
        var maxY: Double { y + height }
        var midY: Double { y + height / 2 }

        func contains(_ point: Point) -> Bool {
            point.x >= x && point.x < maxX && point.y >= y && point.y < maxY
        }
    }

    struct ItemSpec: Equatable {
        var separator: Bool
        var enabled: Bool
        var submenu: Bool
    }

    struct RowFrame: Equatable {
        var index: Int
        var rect: Rect
    }

    enum Side: Equatable {
        case left
        case right
    }

    struct Placement: Equatable {
        var origin: Point
        var size: Size
        var side: Side
        /// Centers of the small bubbles, nearest her head first.
        var trail: [Point]
    }

    enum Arrow: Equatable {
        case left
        case right
    }

    enum SubmenuMove: Equatable {
        case open
        case close
    }

    static let margin = 8.0
    static let trailGap = 46.0
    static let trailStartOutset = 18.0
    static let trailStartRise = 10.0
    static let trailLift = 18.0
    static let trailFractions = [0.28, 0.56, 0.84]
    static let puffDiameters = [11.0, 16.0, 23.0]
    /// 75ms. The brief asked for the small bubbles 60–90ms apart.
    static let puffStagger = 0.075
    static let popDuration = 0.18
    static let popOvershoot = 1.14
    static let closeDuration = 0.10
    static let closeStagger = 0.045
    static let submenuDelay = 0.18
    /// Child menus overlap the parent by a few points so the pointer never
    /// crosses a dead seam. 3 pt sits inside the requested 2–4 px overlap.
    static let submenuOverlap = 3.0
    /// Keep a submenu open while the pointer crosses from parent to child.
    static let submenuExitGrace = 0.40

    static let padX = 14.0
    static let padY = 12.0
    static let rowHeight = 28.0
    static let separatorHeight = 9.0
    static let minWidth = 196.0
    static let maxWidth = 340.0

    static func contentHeight(specs: [ItemSpec]) -> Double {
        specs.reduce(0) { $0 + ($1.separator ? separatorHeight : rowHeight) }
    }

    /// `contentWidth` is the widest row before padding. `maxHeight` is how
    /// tall the bubble may grow and still fit the screen; past that the rows
    /// scroll.
    static func bubbleSize(contentWidth: Double, contentHeight: Double, maxHeight: Double) -> Size {
        let width = Swift.min(maxWidth, Swift.max(minWidth, contentWidth + padX * 2))
        let natural = contentHeight + padY * 2
        let cap = Swift.max(1, maxHeight)
        let height = Swift.min(Swift.max(natural, 1), cap)
        return Size(width: width, height: height)
    }

    /// Prefer the side of `anchor` with room for the bubble. Clamp into
    /// `screen` afterwards, and point the trail at whichever side she
    /// actually ended up on.
    static func place(anchor: Point, bubble: Size, screen: Rect) -> Placement {
        let roomRight = screen.maxX - margin - (anchor.x + trailGap)
        let roomLeft = (anchor.x - trailGap) - (screen.x + margin)
        let side: Side
        if roomRight >= bubble.width {
            side = roomLeft >= bubble.width && roomLeft > roomRight ? .left : .right
        } else if roomLeft >= bubble.width {
            side = .left
        } else {
            side = roomRight >= roomLeft ? .right : .left
        }
        var x = side == .right ? anchor.x + trailGap : anchor.x - trailGap - bubble.width
        var y = anchor.y - bubble.height * 0.42
        x = clamp(x, screen.x + margin, screen.maxX - margin - bubble.width)
        y = clamp(y, screen.y + margin, screen.maxY - margin - bubble.height)

        let actual: Side = (x + bubble.width / 2) >= anchor.x ? .right : .left
        let inset = Swift.min(28, bubble.height / 2)
        let edgeY = clamp(anchor.y, y + inset, y + bubble.height - inset)
        let edge = Point(x: actual == .right ? x : x + bubble.width, y: edgeY)
        return Placement(origin: Point(x: x, y: y), size: bubble, side: actual,
                         trail: trailPoints(from: anchor, to: edge, side: actual))
    }

    /// Place a child bubble flush against its parent, overlapping the seam.
    static func placeSubmenu(parent: Rect, anchor: Point, bubble: Size,
                             screen: Rect, side: Side) -> Placement {
        var x = side == .right
            ? parent.maxX - submenuOverlap
            : parent.x - bubble.width + submenuOverlap
        var y = anchor.y - bubble.height * 0.42
        x = clamp(x, screen.x + margin, screen.maxX - margin - bubble.width)
        y = clamp(y, screen.y + margin, screen.maxY - margin - bubble.height)
        let actual: Side = (x + bubble.width / 2) >= parent.x + parent.width / 2 ? .right : .left
        return Placement(origin: Point(x: x, y: y), size: bubble, side: actual, trail: [])
    }

    static func seamContains(_ parent: Rect, _ child: Rect, point: Point, pad: Double = 6) -> Bool {
        let grownParent = Rect(x: parent.x - pad, y: parent.y - pad,
                               width: parent.width + pad * 2, height: parent.height + pad * 2)
        let grownChild = Rect(x: child.x - pad, y: child.y - pad,
                              width: child.width + pad * 2, height: child.height + pad * 2)
        return grownParent.contains(point) || grownChild.contains(point)
    }

    static func trailPoints(from anchor: Point, to edge: Point, side: Side) -> [Point] {
        let start = Point(
            x: anchor.x + (side == .right ? trailStartOutset : -trailStartOutset),
            y: anchor.y + trailStartRise)
        return trailFractions.map { t in
            let x = start.x + (edge.x - start.x) * t
            let y = start.y + (edge.y - start.y) * t
            let lift = 4 * t * (1 - t) * trailLift
            return Point(x: x, y: y + lift)
        }
    }

    /// `step` 0 is the main bubble. The puff nearest the bubble is 1, and
    /// the puff nearest her head is the last. Closing runs that way, quickly.
    static func closeDelay(stepFromBubble: Int) -> Double {
        Double(Swift.max(0, stepFromBubble)) * closeStagger
    }

    /// Right opens a submenu that sits to her right. A flipped bubble opens
    /// toward the left, so the left arrow opens it.
    static func submenuMove(side: Side, arrow: Arrow) -> SubmenuMove {
        switch (side, arrow) {
        case (.right, .right), (.left, .left): return .open
        case (.right, .left), (.left, .right): return .close
        }
    }

    static func contentOffset(of index: Int, specs: [ItemSpec]) -> (min: Double, max: Double)? {
        var cursor = 0.0
        for (i, spec) in specs.enumerated() {
            let height = spec.separator ? separatorHeight : rowHeight
            if i == index { return (cursor, cursor + height) }
            cursor += height
        }
        return nil
    }

    /// `offset` is how far the rows have moved up. Returns an offset that
    /// puts the row on screen and stays inside the content.
    static func reveal(rowMin: Double, rowMax: Double, viewport: Double,
                       offset: Double, content: Double) -> Double {
        var next = offset
        if rowMin < next { next = rowMin }
        if rowMax > next + viewport { next = rowMax - viewport }
        return clampScroll(next, content: content, viewport: viewport)
    }

    static func clampScroll(_ offset: Double, content: Double, viewport: Double) -> Double {
        let limit = Swift.max(0, content - Swift.max(0, viewport))
        if offset < 0 { return 0 }
        if offset > limit { return limit }
        return offset
    }

    static func viewport(bubble: Size) -> Rect {
        Rect(x: padX, y: padY,
             width: Swift.max(0, bubble.width - padX * 2),
             height: Swift.max(0, bubble.height - padY * 2))
    }

    /// Row rectangles in bubble coordinates, origin bottom left. Rows that
    /// have scrolled fully out of the padding box are left out.
    static func rows(specs: [ItemSpec], bubble: Size, scroll: Double) -> [RowFrame] {
        let innerTop = bubble.height - padY
        let innerBottom = padY
        var cursor = 0.0
        var frames: [RowFrame] = []
        for (index, spec) in specs.enumerated() {
            let height = spec.separator ? separatorHeight : rowHeight
            let rowTop = innerTop - (cursor - scroll)
            let rowBottom = rowTop - height
            cursor += height
            let rect = Rect(x: padX, y: rowBottom,
                            width: Swift.max(0, bubble.width - padX * 2), height: height)
            if rect.maxY > innerBottom && rect.y < innerTop {
                frames.append(RowFrame(index: index, rect: rect))
            }
        }
        return frames
    }

    static func hit(point: Point, rows: [RowFrame], viewport: Rect, specs: [ItemSpec]) -> Int? {
        guard viewport.contains(point) else { return nil }
        for row in rows {
            guard row.rect.contains(point) else { continue }
            if specs.indices.contains(row.index), specs[row.index].separator { return nil }
            return row.index
        }
        return nil
    }

    /// Keyboard movement across the rows that can be chosen. Separators are
    /// already absent from `visible`. Stays put at the ends.
    static func step(selection: Int?, visible: [Int], delta: Int) -> Int? {
        guard !visible.isEmpty else { return nil }
        guard let selection, let pos = visible.firstIndex(of: selection) else {
            return delta >= 0 ? visible.first : visible.last
        }
        let next = pos + (delta >= 0 ? 1 : -1)
        if next < 0 || next >= visible.count { return selection }
        return visible[next]
    }

    static func match(prefix: String, titles: [String]) -> Int? {
        let needle = prefix.lowercased()
        guard !needle.isEmpty else { return nil }
        for (index, title) in titles.enumerated() {
            if title.lowercased().hasPrefix(needle) { return index }
        }
        return nil
    }

    private static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        if hi < lo { return lo }
        if value < lo { return lo }
        if value > hi { return hi }
        return value
    }
}
