import Foundation

/// Parsed `garden_layout.json`. SceneKit-free so unit tests can load the
/// same file the app bundles.
struct GardenLayout: Equatable, Sendable {
    struct Prop: Equatable, Sendable {
        var id: String
        var asset: String
        var position: GardenVec3
        var rotationY: Double
        var scale: Double
    }

    struct Anchor: Equatable, Sendable {
        var id: String
        var position: GardenVec3
        var rotationY: Double
        var scale: Double
        var seatHeight: Double?
        var bulbOffset: GardenVec3?
    }

    struct Waypoint: Equatable, Sendable {
        var id: String
        var position: GardenVec3
    }

    struct Camera: Equatable, Sendable {
        var position: GardenVec3
        var lookAt: GardenVec3
        var fovDegrees: Double
    }

    struct Lamppost: Equatable, Sendable {
        var id: String
        var position: GardenVec3
        var rotationY: Double
        var scale: Double
        var bulbOffset: GardenVec3
    }

    var version: Int
    var veraHeightMeters: Double
    var veraPosition: GardenVec3
    var veraRotationY: Double
    var camera: Camera
    var props: [Prop]
    var anchors: [String: Anchor]
    var waypoints: [String: Waypoint]
    var edges: [(String, String)]
    var lampposts: [Lamppost]

    static let fallbackLampposts: [Lamppost] = [
        Lamppost(id: "lamp_west", position: GardenVec3(x: -3.2, y: 0, z: 2.2),
                 rotationY: 0, scale: 1, bulbOffset: GardenVec3(x: 0, y: 1.85, z: 0)),
        Lamppost(id: "lamp_east", position: GardenVec3(x: 3.2, y: 0, z: 2.2),
                 rotationY: 0, scale: 1, bulbOffset: GardenVec3(x: 0, y: 1.85, z: 0)),
        Lamppost(id: "lamp_back", position: GardenVec3(x: 3.3, y: 0, z: -2.6),
                 rotationY: 0, scale: 1, bulbOffset: GardenVec3(x: 0, y: 1.85, z: 0)),
    ]

    static let requiredProps = [
        "garden_stage", "prop_tea_table", "chair_vera", "chair_guest",
        "prop_chaise_lounge", "prop_side_stool", "prop_vintage_radio",
        "prop_teapot", "prop_teacup", "prop_hinged_book",
    ]
    static let requiredAnchors = [
        "chair_seat", "radio_stand", "lounge_seat", "teacup_rest", "book_rest",
    ]
    static let requiredWaypoints = [
        "wp_center", "wp_chair", "wp_radio", "wp_lounge", "wp_flowers", "wp_path",
    ]

    enum ParseError: Error, Equatable {
        case notObject
        case missing(String)
        case badNumber(String)
    }

    static func load(from url: URL) throws -> GardenLayout {
        let data = try Data(contentsOf: url)
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> GardenLayout {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParseError.notObject
        }
        let version = int(root["version"]) ?? 1
        let reference = root["reference"] as? [String: Any] ?? [:]
        let cameraObj = root["camera"] as? [String: Any] ?? [:]
        let camera = Camera(
            position: vec(cameraObj["position"], name: "camera.position"),
            lookAt: vec(cameraObj["lookAt"], name: "camera.lookAt"),
            fovDegrees: double(cameraObj["fovDegrees"]) ?? 50.7)

        var props: [Prop] = []
        for item in root["props"] as? [[String: Any]] ?? [] {
            guard let id = item["id"] as? String, let asset = item["asset"] as? String else {
                throw ParseError.missing("prop id/asset")
            }
            props.append(Prop(
                id: id,
                asset: asset,
                position: vec(item["position"], name: "prop.\(id).position"),
                rotationY: double(item["rotationY"]) ?? 0,
                scale: double(item["scale"]) ?? 1))
        }

        var anchors: [String: Anchor] = [:]
        let anchorObj = root["anchors"] as? [String: Any] ?? [:]
        for (id, raw) in anchorObj {
            guard let item = raw as? [String: Any] else { throw ParseError.missing("anchor \(id)") }
            let bulb: GardenVec3?
            if item["bulb_offset"] != nil {
                bulb = vec(item["bulb_offset"], name: "anchor.\(id).bulb_offset")
            } else {
                bulb = nil
            }
            anchors[id] = Anchor(
                id: id,
                position: vec(item["position"], name: "anchor.\(id).position"),
                rotationY: double(item["rotationY"]) ?? 0,
                scale: double(item["scale"]) ?? 1,
                seatHeight: double(item["seatHeight"]),
                bulbOffset: bulb)
        }

        let wpRoot = root["waypoints"] as? [String: Any] ?? [:]
        var waypoints: [String: Waypoint] = [:]
        for item in wpRoot["nodes"] as? [[String: Any]] ?? [] {
            guard let id = item["id"] as? String else { throw ParseError.missing("waypoint id") }
            waypoints[id] = Waypoint(id: id, position: vec(item["position"], name: "waypoint.\(id)"))
        }
        var edges: [(String, String)] = []
        for raw in wpRoot["edges"] as? [Any] ?? [] {
            guard let pair = raw as? [Any], pair.count == 2,
                  let a = pair[0] as? String, let b = pair[1] as? String else {
                throw ParseError.missing("edge")
            }
            edges.append((a, b))
        }

        return GardenLayout(
            version: version,
            veraHeightMeters: double(reference["veraHeightMeters"]) ?? 1.7,
            veraPosition: vec(reference["veraPosition"], name: "reference.veraPosition"),
            veraRotationY: double(reference["veraRotationY"]) ?? 0,
            camera: camera,
            props: props,
            anchors: anchors,
            waypoints: waypoints,
            edges: edges,
            lampposts: parseLampposts(root["garden_lampposts"]))
    }

    static func parseLampposts(_ raw: Any?) -> [Lamppost] {
        let items: [[String: Any]]
        if let typed = raw as? [[String: Any]] {
            items = typed
        } else if let anyItems = raw as? [Any] {
            items = anyItems.compactMap { $0 as? [String: Any] }
        } else {
            items = []
        }
        if raw == nil { return fallbackLampposts }
        guard !items.isEmpty else { return [] }
        return items.enumerated().map { index, item in
            let bulb = item["bulb_offset"] == nil
                ? GardenVec3(x: 0, y: 1.85, z: 0)
                : vec(item["bulb_offset"], name: "lamppost.bulb_offset")
            return Lamppost(
                id: item["id"] as? String ?? "lamp_\(index)",
                position: vec(item["position"], name: "lamppost.position"),
                rotationY: double(item["rotationY"]) ?? 0,
                scale: double(item["scale"]) ?? 1,
                bulbOffset: bulb)
        }
    }

    func validate() -> [String] {
        var issues: [String] = []
        let propIDs = Set(props.map(\.id))
        for id in Self.requiredProps where !propIDs.contains(id) {
            issues.append("missing prop \(id)")
        }
        for id in Self.requiredAnchors where anchors[id] == nil {
            issues.append("missing anchor \(id)")
        }
        for id in Self.requiredWaypoints where waypoints[id] == nil {
            issues.append("missing waypoint \(id)")
        }
        for (a, b) in edges {
            if waypoints[a] == nil { issues.append("edge endpoint \(a) is not a waypoint") }
            if waypoints[b] == nil { issues.append("edge endpoint \(b) is not a waypoint") }
        }
        let graph = GardenPath.adjacency(waypoints: Array(waypoints.keys), edges: edges)
        if let start = Self.requiredWaypoints.first, waypoints[start] != nil {
            let reached = GardenPath.reachable(from: start, graph: graph)
            for id in Self.requiredWaypoints where !reached.contains(id) {
                issues.append("waypoint \(id) is unreachable from \(start)")
            }
        }
        return issues
    }

    func prop(id: String) -> Prop? { props.first { $0.id == id } }

    private static func vec(_ raw: Any?, name: String) -> GardenVec3 {
        if let nums = raw as? [Double] { return GardenVec3(nums) }
        if let nums = raw as? [NSNumber] { return GardenVec3(nums.map(\.doubleValue)) }
        if let nums = raw as? [Any] {
            return GardenVec3(nums.compactMap { double($0) })
        }
        return .zero
    }

    private static func double(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let i = raw as? Int { return Double(i) }
        return nil
    }

    private static func int(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        return nil
    }
}

extension GardenLayout {
    static func == (lhs: GardenLayout, rhs: GardenLayout) -> Bool {
        lhs.version == rhs.version
            && lhs.props == rhs.props
            && lhs.anchors == rhs.anchors
            && lhs.waypoints == rhs.waypoints
            && lhs.edges.map { "\($0.0)-\($0.1)" } == rhs.edges.map { "\($0.0)-\($0.1)" }
    }
}
