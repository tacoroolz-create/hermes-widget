import Foundation

/// Procedural Synthwave Apartment dressing. SceneKit-free specs so tests can
/// check placement, counts, and stage visibility without loading a scene.
enum GardenApartmentFiller {
    static let rootName = "apartmentRoot"
    static let rugName = "apartmentRug"
    static let lavaLampName = "apartmentLavaLamp"
    static let circuitName = "apartmentCircuit"

    static let rugY = 0.004
    static let rugWidth = 3.2
    static let rugDepth = 2.2
    static let rugCenter = GardenVec3(x: -0.15, y: rugY, z: 0.15)

    static let lavaY = 0.73
    static let lavaPosition = GardenVec3(x: -1.52, y: lavaY, z: -0.38)
    static let lavaBlobCount = 5
    static let lavaLightIntensity = 145.0
    static let lavaAttenuationStart = 0.35
    static let lavaAttenuationEnd = 4.5

    static let circuitY = 0.003
    static let circuitWidth = 0.020
    static let pulseCount = 7

    struct CircuitSegment: Equatable, Sendable {
        var start: GardenVec3
        var end: GardenVec3
        var violet: Bool
    }

    static let circuitSegments: [CircuitSegment] = [
        CircuitSegment(start: GardenVec3(x: -4.4, y: circuitY, z: 4.2),
                       end: GardenVec3(x: 4.4, y: circuitY, z: 4.2), violet: false),
        CircuitSegment(start: GardenVec3(x: 4.4, y: circuitY, z: 4.2),
                       end: GardenVec3(x: 4.4, y: circuitY, z: -4.2), violet: true),
        CircuitSegment(start: GardenVec3(x: 4.4, y: circuitY, z: -4.2),
                       end: GardenVec3(x: -4.4, y: circuitY, z: -4.2), violet: false),
        CircuitSegment(start: GardenVec3(x: -4.4, y: circuitY, z: -4.2),
                       end: GardenVec3(x: -4.4, y: circuitY, z: 4.2), violet: true),
        CircuitSegment(start: GardenVec3(x: -3.6, y: circuitY, z: 3.4),
                       end: GardenVec3(x: -1.2, y: circuitY, z: 3.4), violet: false),
        CircuitSegment(start: GardenVec3(x: 1.4, y: circuitY, z: -3.4),
                       end: GardenVec3(x: 3.6, y: circuitY, z: -3.4), violet: true),
    ]

    static func isVisible(stage: GardenRoster.Stage) -> Bool {
        stage == .synthwaveApartment
    }
}
