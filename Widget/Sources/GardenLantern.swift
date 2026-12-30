import Foundation

/// Trellis lantern placement. The warm night light belongs inside the hanging
/// lantern, never at the middle of the lawn.
enum GardenLantern {
    static let anchorID = "trellis_lantern"
    static let propID = "prop_trellis_lantern"
    static let fallbackPosition = GardenVec3(x: 0.0, y: 2.64, z: -3.75)
    static let fallbackBulbOffset = GardenVec3(x: 0.0, y: -0.30, z: 0.0)

    static func position(in layout: GardenLayout) -> GardenVec3 {
        layout.anchors[anchorID]?.position
            ?? layout.prop(id: propID)?.position
            ?? fallbackPosition
    }

    static func bulbOffset(in layout: GardenLayout) -> GardenVec3 {
        layout.anchors[anchorID]?.bulbOffset ?? fallbackBulbOffset
    }

    static func bulbWorld(in layout: GardenLayout) -> GardenVec3 {
        let origin = position(in: layout)
        let bulb = bulbOffset(in: layout)
        return GardenVec3(x: origin.x + bulb.x, y: origin.y + bulb.y, z: origin.z + bulb.z)
    }

    /// A light sitting over the lawn near the origin is the old center hotspot.
    static func isCenterStage(_ point: GardenVec3) -> Bool {
        abs(point.x) < 0.75 && abs(point.z) < 0.75 && point.y < 2.0
    }
}
