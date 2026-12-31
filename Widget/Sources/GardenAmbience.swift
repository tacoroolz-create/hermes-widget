import Foundation

/// Garden ambience mixer state. Levels default to silent and persist as 0...1.
struct GardenAmbience: Equatable, Sendable {
    static let rainKey = "veraCity.ambience.rain"
    static let breezeKey = "veraCity.ambience.breeze"
    static let wildlifeKey = "veraCity.ambience.wildlife"

    var rain: Double = 0
    var breeze: Double = 0
    var wildlife: Double = 0

    var isSilent: Bool { rain <= 0.001 && breeze <= 0.001 && wildlife <= 0.001 }
    var showsRain: Bool { rain > 0.01 }

    static func clampLevel(_ value: Double) -> Double {
        GardenMath.clamp(value, 0, 1)
    }

    mutating func setRain(_ value: Double) { rain = Self.clampLevel(value) }
    mutating func setBreeze(_ value: Double) { breeze = Self.clampLevel(value) }
    mutating func setWildlife(_ value: Double) { wildlife = Self.clampLevel(value) }

    /// Daytime birds, dusk-and-night crickets. Even Light keeps the daytime bed.
    static func wildlifeIsNight(hour: Double, evenLight: Bool) -> Bool {
        if evenLight { return false }
        var h = hour.truncatingRemainder(dividingBy: 24)
        if h < 0 { h += 24 }
        return h >= 18.5 || h < 6
    }

    static func rainVisualOpacity(_ rain: Double) -> Double {
        clampLevel(rain) * 0.42
    }
}
