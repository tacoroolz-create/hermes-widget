import Foundation

/// Where a menu opens, in AppKit screen coordinates (origin at the bottom
/// left of the global desktop, y increasing upward). No AppKit types, so
/// the harness can compile this file alone.
///
/// A status item drawn on every display's menu bar must open on the display
/// whose button was clicked. Reflecting the button across the desktop puts
/// that menu on the other screen.
enum MenuPlacement {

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

        /// Half-open, matching `NSRect.contains`.
        func contains(_ point: Point) -> Bool {
            point.x >= x && point.x < maxX && point.y >= y && point.y < maxY
        }

        /// 0 when `point` is inside. Otherwise the squared distance to the
        /// nearest point on the rectangle.
        func distanceSquared(to point: Point) -> Double {
            let dx = Swift.max(x - point.x, Swift.max(0, point.x - maxX))
            let dy = Swift.max(y - point.y, Swift.max(0, point.y - maxY))
            return dx * dx + dy * dy
        }
    }

    struct Display: Equatable {
        var frame: Rect
        /// Below the menu bar and above the dock.
        var visible: Rect
    }

    /// The display whose full frame contains `point`. Screens may be listed
    /// in any order, sit at a negative origin, or differ in height. A point
    /// in a gap between displays uses the nearest frame, not "the main one".
    static func display(containing point: Point, screens: [Display]) -> Display? {
        if let hit = screens.first(where: { $0.frame.contains(point) }) {
            return hit
        }
        return screens.min { $0.frame.distanceSquared(to: point) < $1.frame.distanceSquared(to: point) }
    }

    /// Top-left of a status menu, in screen coordinates. The menu hangs
    /// down from the bottom of the status button and is clamped into that
    /// button's display only, so it cannot cross onto the other menu bar.
    static func statusMenuTopLeft(button: Rect, menu: Size, display: Display) -> Point {
        let visible = display.visible
        var x = button.x
        if menu.width > 1 {
            if x + menu.width > visible.maxX {
                x = Swift.max(visible.x, visible.maxX - menu.width)
            }
            if x < visible.x { x = visible.x }
        }
        var top = button.y
        if top > visible.maxY { top = visible.maxY }
        if menu.height > 1 {
            var bottom = top - menu.height
            if bottom < visible.y { bottom = visible.y }
            top = bottom + menu.height
            if top > visible.maxY { top = visible.maxY }
        }
        return Point(x: x, y: top)
    }
}
