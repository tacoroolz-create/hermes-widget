// Where the thought-bubble menu sits, which row a click hits, and how the
// keyboard walks the rows. No AppKit. ThoughtLayout.swift is the only source
// this file needs, so the app's Character enum is not in the module.
//
//   swiftc -o /tmp/test_thought tests/thought/main.swift \
//       Widget/Sources/ThoughtLayout.swift && /tmp/test_thought
import Foundation

func near(_ a: Double, _ b: Double, _ name: String) {
    assert(abs(a - b) < 0.02, "\(name): \(a) != \(b)")
}

func inside(_ place: ThoughtLayout.Placement, _ screen: ThoughtLayout.Rect, _ name: String) {
    let margin = ThoughtLayout.margin
    assert(place.origin.x >= screen.x + margin - 0.02, "\(name) x")
    assert(place.origin.y >= screen.y + margin - 0.02, "\(name) y")
    assert(place.origin.x + place.size.width <= screen.maxX - margin + 0.02, "\(name) right")
    assert(place.origin.y + place.size.height <= screen.maxY - margin + 0.02, "\(name) bottom")
}

let desktop = ThoughtLayout.Rect(x: 0, y: 0, width: 1440, height: 900)
let bubble = ThoughtLayout.Size(width: 220, height: 180)

// Room on her right. The bubble sits a trail-gap past her head.
let right = ThoughtLayout.place(anchor: ThoughtLayout.Point(x: 200, y: 400), bubble: bubble, screen: desktop)
assert(right.side == .right, "side")
near(right.origin.x, 200 + ThoughtLayout.trailGap, "right x")
near(right.origin.y, 400 - 180 * 0.42, "right y")
inside(right, desktop, "right")
assert(right.trail.count == 3, "puff count")
assert(right.trail[0].x < right.trail[1].x && right.trail[1].x < right.trail[2].x, "trail walks out")
for puff in right.trail {
    assert(puff.x > 200 && puff.x < right.origin.x, "puff stays in the gap")
}

// Not enough room on the right: the bubble flips, and the trail comes back
// toward her from the bubble's near edge.
let left = ThoughtLayout.place(anchor: ThoughtLayout.Point(x: 1300, y: 400), bubble: bubble, screen: desktop)
assert(left.side == .left, "flip")
near(left.origin.x, 1300 - ThoughtLayout.trailGap - 220, "left x")
inside(left, desktop, "left")
assert(left.trail[0].x > left.trail[1].x && left.trail[1].x > left.trail[2].x, "trail walks back")
for puff in left.trail {
    assert(puff.x < 1300 && puff.x > left.origin.x + left.size.width, "puff between bubble and head")
}

// Parked on the left edge. The left side cannot hold the bubble.
let edge = ThoughtLayout.place(anchor: ThoughtLayout.Point(x: 40, y: 400), bubble: bubble, screen: desktop)
assert(edge.side == .right, "left edge")
near(edge.origin.x, 40 + ThoughtLayout.trailGap, "edge x")
inside(edge, desktop, "edge")

// Equal room on both sides prefers the right.
let mid = ThoughtLayout.place(anchor: ThoughtLayout.Point(x: 720, y: 400), bubble: bubble, screen: desktop)
assert(mid.side == .right, "tie goes right")

// Near the top and the bottom of the screen the bubble is pulled back in.
let high = ThoughtLayout.place(anchor: ThoughtLayout.Point(x: 400, y: 880), bubble: bubble, screen: desktop)
near(high.origin.y, 900 - ThoughtLayout.margin - 180, "top clamp")
inside(high, desktop, "high")
let low = ThoughtLayout.place(anchor: ThoughtLayout.Point(x: 400, y: 20), bubble: bubble, screen: desktop)
near(low.origin.y, ThoughtLayout.margin, "bottom clamp")
inside(low, desktop, "low")

// A bubble bigger than the screen sticks to the margin instead of going negative.
let tiny = ThoughtLayout.Rect(x: 0, y: 0, width: 100, height: 80)
let cramped = ThoughtLayout.place(anchor: ThoughtLayout.Point(x: 50, y: 40), bubble: bubble, screen: tiny)
near(cramped.origin.x, ThoughtLayout.margin, "cramped x")
near(cramped.origin.y, ThoughtLayout.margin, "cramped y")
assert(cramped.trail.count == 3, "cramped trail")

// The middle puff lifts off the straight line.
let anchor = ThoughtLayout.Point(x: 200, y: 400)
let edgePoint = ThoughtLayout.Point(x: right.origin.x, y: anchor.y)
let startY = anchor.y + ThoughtLayout.trailStartRise
let t = ThoughtLayout.trailFractions[1]
let linear = startY + (edgePoint.y - startY) * t
assert(right.trail[1].y > linear + 1, "arc")

assert(ThoughtLayout.puffDiameters.count == 3, "three puffs")
assert(ThoughtLayout.puffDiameters[0] < ThoughtLayout.puffDiameters[1]
    && ThoughtLayout.puffDiameters[1] < ThoughtLayout.puffDiameters[2], "puffs grow")
assert(ThoughtLayout.puffStagger >= 0.06 && ThoughtLayout.puffStagger <= 0.09, "stagger")
assert(ThoughtLayout.popOvershoot > 1 && ThoughtLayout.popOvershoot < 1.25, "overshoot")
near(ThoughtLayout.closeDelay(stepFromBubble: 0), 0, "close now")
near(ThoughtLayout.closeDelay(stepFromBubble: 1), ThoughtLayout.closeStagger, "close next")
near(ThoughtLayout.closeDelay(stepFromBubble: 3), ThoughtLayout.closeStagger * 3, "close last")

assert(ThoughtLayout.submenuMove(side: .right, arrow: .right) == .open, "right opens")
assert(ThoughtLayout.submenuMove(side: .right, arrow: .left) == .close, "left closes")
assert(ThoughtLayout.submenuMove(side: .left, arrow: .left) == .open, "flipped opens")
assert(ThoughtLayout.submenuMove(side: .left, arrow: .right) == .close, "flipped closes")

let wide = ThoughtLayout.bubbleSize(contentWidth: 10, contentHeight: 65, maxHeight: 400)
near(wide.width, ThoughtLayout.minWidth, "min width")
near(wide.height, 65 + ThoughtLayout.padY * 2, "natural height")
let capped = ThoughtLayout.bubbleSize(contentWidth: 5000, contentHeight: 5000, maxHeight: 400)
near(capped.width, ThoughtLayout.maxWidth, "max width")
near(capped.height, 400, "max height")

let item = ThoughtLayout.ItemSpec(separator: false, enabled: true, submenu: false)
let rule = ThoughtLayout.ItemSpec(separator: true, enabled: false, submenu: false)
let specs = [item, rule, item]
near(ThoughtLayout.contentHeight(specs: specs), 65, "content")
let row0 = ThoughtLayout.contentOffset(of: 0, specs: specs)!
let ruleSpan = ThoughtLayout.contentOffset(of: 1, specs: specs)!
let row2 = ThoughtLayout.contentOffset(of: 2, specs: specs)!
near(row0.min, 0, "row 0 min")
near(row0.max, 28, "row 0 max")
near(ruleSpan.min, 28, "rule min")
near(ruleSpan.max, 37, "rule max")
near(row2.min, 37, "row 2 min")
near(row2.max, 65, "row 2 max")
assert(ThoughtLayout.contentOffset(of: 3, specs: specs) == nil, "past end")

let box = ThoughtLayout.Size(width: 200, height: 100)
let rows = ThoughtLayout.rows(specs: specs, bubble: box, scroll: 0)
assert(rows.count == 3, "rows")
near(rows[0].rect.y, 60, "row 0 y")
near(rows[0].rect.height, 28, "row 0 h")
near(rows[1].rect.y, 51, "rule y")
near(rows[2].rect.y, 23, "row 2 y")
assert(rows[0].rect.maxY > rows[1].rect.maxY && rows[1].rect.maxY > rows[2].rect.maxY, "top to bottom")
let scrolled = ThoughtLayout.rows(specs: specs, bubble: box, scroll: 10)
near(scrolled[0].rect.y, 70, "scrolled")

let view = ThoughtLayout.viewport(bubble: box)
assert(ThoughtLayout.hit(point: ThoughtLayout.Point(x: 100, y: 74), rows: rows, viewport: view, specs: specs) == 0,
       "hit row")
assert(ThoughtLayout.hit(point: ThoughtLayout.Point(x: 100, y: 55), rows: rows, viewport: view, specs: specs) == nil,
       "separator is not a row")
assert(ThoughtLayout.hit(point: ThoughtLayout.Point(x: 100, y: 30), rows: rows, viewport: view, specs: specs) == 2,
       "hit lower")
assert(ThoughtLayout.hit(point: ThoughtLayout.Point(x: 2, y: 74), rows: rows, viewport: view, specs: specs) == nil,
       "padding misses")

let visible = [0, 2, 4]
assert(ThoughtLayout.step(selection: nil, visible: visible, delta: 1) == 0, "first")
assert(ThoughtLayout.step(selection: nil, visible: visible, delta: -1) == 4, "last")
assert(ThoughtLayout.step(selection: 0, visible: visible, delta: -1) == 0, "stay at top")
assert(ThoughtLayout.step(selection: 4, visible: visible, delta: 1) == 4, "stay at end")
assert(ThoughtLayout.step(selection: 0, visible: visible, delta: 1) == 2, "skip separator")
assert(ThoughtLayout.step(selection: 2, visible: visible, delta: 1) == 4, "forward")
assert(ThoughtLayout.step(selection: nil, visible: [], delta: 1) == nil, "empty")

near(ThoughtLayout.reveal(rowMin: 180, rowMax: 200, viewport: 50, offset: 0, content: 200), 150, "reveal below")
near(ThoughtLayout.reveal(rowMin: 0, rowMax: 20, viewport: 50, offset: 150, content: 200), 0, "reveal above")
near(ThoughtLayout.reveal(rowMin: 30, rowMax: 50, viewport: 50, offset: 40, content: 200), 30, "nudge up")
near(ThoughtLayout.clampScroll(-4, content: 100, viewport: 40), 0, "scroll floor")
near(ThoughtLayout.clampScroll(80, content: 100, viewport: 40), 60, "scroll ceiling")

let titles = ["Show Chat", "Show Sprite", "Voice"]
assert(ThoughtLayout.match(prefix: "s", titles: titles) == 0, "first s")
assert(ThoughtLayout.match(prefix: "show s", titles: titles) == 1, "second show")
assert(ThoughtLayout.match(prefix: "V", titles: titles) == 2, "voice")
assert(ThoughtLayout.match(prefix: "", titles: titles) == nil, "empty prefix")
assert(ThoughtLayout.match(prefix: "z", titles: titles) == nil, "miss")

assert(ThoughtLayout.submenuOverlap >= 2 && ThoughtLayout.submenuOverlap <= 4, "submenu overlap")
assert(ThoughtLayout.submenuExitGrace >= 0.35 && ThoughtLayout.submenuExitGrace <= 0.45, "submenu grace")

let parentMenu = ThoughtLayout.Rect(x: 100, y: 200, width: 220, height: 180)
let childBubble = ThoughtLayout.Size(width: 200, height: 140)
let childPlace = ThoughtLayout.placeSubmenu(
    parent: parentMenu, anchor: ThoughtLayout.Point(x: 320, y: 300),
    bubble: childBubble, screen: desktop, side: .right)
near(childPlace.origin.x, parentMenu.maxX - ThoughtLayout.submenuOverlap, "submenu flush right")
assert(childPlace.origin.x < parentMenu.maxX, "submenu overlaps parent")
assert(childPlace.trail.isEmpty, "submenu has no trail gap")
let seam = ThoughtLayout.Point(x: parentMenu.maxX + 1, y: 300)
assert(ThoughtLayout.seamContains(parentMenu,
                                  ThoughtLayout.Rect(x: childPlace.origin.x, y: childPlace.origin.y,
                                                     width: childPlace.size.width, height: childPlace.size.height),
                                  point: seam), "seam stays inside the hover bridge")

let leftParent = ThoughtLayout.Rect(x: 400, y: 200, width: 220, height: 180)
let leftChild = ThoughtLayout.placeSubmenu(
    parent: leftParent, anchor: ThoughtLayout.Point(x: 400, y: 300),
    bubble: childBubble, screen: desktop, side: .left)
near(leftChild.origin.x + leftChild.size.width, leftParent.x + ThoughtLayout.submenuOverlap, "submenu flush left")

print("thought menu ok")
