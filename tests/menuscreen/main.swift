// Which display a menu belongs to, and where a status menu hangs.
// Two screens, side by side, in both orders, including a shorter one
// whose origin is not zero. No AppKit.
//
//   swiftc -o /tmp/test_menuscreen tests/menuscreen/main.swift \
//       Widget/Sources/MenuPlacement.swift Widget/Sources/ThoughtLayout.swift \
//       && /tmp/test_menuscreen
import Foundation

func near(_ a: Double, _ b: Double, _ name: String) {
    assert(abs(a - b) < 0.01, "\(name): \(a) != \(b)")
}

let left = MenuPlacement.Display(
    frame: MenuPlacement.Rect(x: 0, y: 0, width: 1440, height: 900),
    visible: MenuPlacement.Rect(x: 0, y: 0, width: 1440, height: 876))
let right = MenuPlacement.Display(
    frame: MenuPlacement.Rect(x: 1440, y: 0, width: 1440, height: 900),
    visible: MenuPlacement.Rect(x: 1440, y: 0, width: 1440, height: 876))
let menu = MenuPlacement.Size(width: 280, height: 420)

// Click the icon on the right menu bar. The menu stays on the right.
let rightButton = MenuPlacement.Rect(x: 2500, y: 876, width: 22, height: 24)
let onRight = MenuPlacement.statusMenuTopLeft(button: rightButton, menu: menu, display: right)
near(onRight.x, 2500, "right x")
near(onRight.y, 876, "right top")
assert(onRight.x >= right.frame.x && onRight.x + menu.width <= right.frame.maxX, "stays on right")
// A mirror across the combined desktop would land this on the left screen.
let mirrored = (left.frame.width + right.frame.width) - rightButton.x - menu.width
assert(onRight.x != mirrored, "not mirrored")
assert(mirrored < left.frame.maxX, "mirror would be on the left")

// The same point is the right screen even when that screen is listed first.
let rightHit = MenuPlacement.display(containing: MenuPlacement.Point(x: 2500, y: 880),
                                     screens: [right, left])
assert(rightHit?.frame.x == 1440, "right listed first")
let leftHit = MenuPlacement.display(containing: MenuPlacement.Point(x: 100, y: 880),
                                    screens: [right, left])
assert(leftHit?.frame.x == 0, "left when right is listed first")

// Secondary display on the left, taller, and not sitting on y = 0.
let side = MenuPlacement.Display(
    frame: MenuPlacement.Rect(x: -1920, y: 80, width: 1920, height: 1200),
    visible: MenuPlacement.Rect(x: -1920, y: 80, width: 1920, height: 1176))
let primary = MenuPlacement.Display(
    frame: MenuPlacement.Rect(x: 0, y: 0, width: 1512, height: 982),
    visible: MenuPlacement.Rect(x: 0, y: 0, width: 1512, height: 958))
let sideButton = MenuPlacement.Rect(x: -400, y: 1256, width: 22, height: 24)
let onSide = MenuPlacement.statusMenuTopLeft(button: sideButton, menu: menu, display: side)
near(onSide.x, -400, "negative x")
near(onSide.y, 1256, "side top")
assert(onSide.x < 0, "stays on the left-hand display")
assert(side.frame.contains(MenuPlacement.Point(x: onSide.x + 8, y: onSide.y - 8)), "body on side")
assert(MenuPlacement.display(containing: MenuPlacement.Point(x: -400, y: 1260),
                             screens: [primary, side])?.frame.x == -1920, "side screen")
assert(MenuPlacement.display(containing: MenuPlacement.Point(x: 40, y: 400),
                             screens: [side, primary])?.frame.x == 0, "primary still wins its own pixels")

// Button flush with the right edge: shift left, but do not cross to the other display.
let edgeButton = MenuPlacement.Rect(x: 2800, y: 876, width: 22, height: 24)
let edge = MenuPlacement.statusMenuTopLeft(button: edgeButton, menu: menu, display: right)
near(edge.x, 2880 - 280, "clamped x")
assert(edge.x >= right.frame.x, "clamp stays on the right")

// A shorter display whose origin is below the other one. A menu taller than
// the visible area pins its top to that display's menu-bar edge.
let short = MenuPlacement.Display(
    frame: MenuPlacement.Rect(x: 1440, y: -200, width: 1280, height: 800),
    visible: MenuPlacement.Rect(x: 1440, y: -80, width: 1280, height: 656))
let shortButton = MenuPlacement.Rect(x: 1600, y: 576, width: 22, height: 24)
let tall = MenuPlacement.Size(width: 200, height: 900)
let onShort = MenuPlacement.statusMenuTopLeft(button: shortButton, menu: tall, display: short)
near(onShort.x, 1600, "short x")
near(onShort.y, short.visible.maxY, "pinned to this menu bar")
assert(onShort.x >= short.frame.x && onShort.x < short.frame.maxX, "short screen")
assert(MenuPlacement.display(containing: MenuPlacement.Point(x: 1600, y: 100),
                             screens: [left, short])?.frame.y == -200, "y-offset screen")

// Her right-click bubble uses the display that contains her head, then
// ThoughtLayout keeps the bubble inside that display.
let head = ThoughtLayout.Point(x: 1800, y: 200)
let chosen = MenuPlacement.display(containing: MenuPlacement.Point(x: head.x, y: head.y),
                                   screens: [left, short])
assert(chosen?.frame.x == short.frame.x, "bubble screen")
let bubble = ThoughtLayout.place(
    anchor: head,
    bubble: ThoughtLayout.Size(width: 220, height: 180),
    screen: ThoughtLayout.Rect(x: short.visible.x, y: short.visible.y,
                               width: short.visible.width, height: short.visible.height))
assert(bubble.origin.x >= short.visible.x, "bubble not on the left screen")
assert(bubble.origin.x + bubble.size.width <= short.visible.maxX + 0.01, "bubble inside short")
assert(bubble.origin.y >= short.visible.y - 0.01, "bubble above the short dock")

print("menu screen ok")
