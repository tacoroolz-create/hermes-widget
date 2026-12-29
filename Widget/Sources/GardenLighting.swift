import Foundation

/// Real-time garden lighting, interpolated across the local clock.
/// SceneKit-free: the controller copies these numbers onto SCNLight nodes.
enum GardenLighting {
    enum Mode: String, CaseIterable, Sendable {
        case auto, morning, day, sunset, night

        var menuTitle: String {
            switch self {
            case .auto: return "Lighting: Auto (Real-Time)"
            case .morning: return "Lighting: Morning"
            case .day: return "Lighting: Day"
            case .sunset: return "Lighting: Sunset"
            case .night: return "Lighting: Night"
            }
        }
    }

    struct RGB: Equatable, Sendable {
        var r: Double
        var g: Double
        var b: Double

        static func lerp(_ a: RGB, _ b: RGB, t: Double) -> RGB {
            RGB(r: GardenMath.lerp(a.r, b.r, t),
                g: GardenMath.lerp(a.g, b.g, t),
                b: GardenMath.lerp(a.b, b.b, t))
        }
    }

    struct Sample: Equatable, Sendable {
        var hour: Double
        var period: Mode
        var sunElevation: Double
        var sunAzimuth: Double
        var sunColor: RGB
        var sunIntensity: Double
        var ambientColor: RGB
        var ambientIntensity: Double
        var sky: RGB
        var lantern: Bool
        var radioGlowAllowed: Bool
    }

    /// Keyframes at the named hours. Minutes blend toward the next key.
    private struct Key {
        var hour: Double
        var period: Mode
        var elev: Double
        var azim: Double
        var sun: RGB
        var sunI: Double
        var amb: RGB
        var ambI: Double
        var sky: RGB
        var lantern: Bool
    }

    private static let keys: [Key] = [
        Key(hour: 0, period: .night, elev: 55, azim: 30,
            sun: RGB(r: 0.55, g: 0.65, b: 0.95), sunI: 220,
            amb: RGB(r: 0.22, g: 0.27, b: 0.45), ambI: 160,
            sky: RGB(r: 0.07, g: 0.09, b: 0.20), lantern: true),
        Key(hour: 6, period: .morning, elev: 15, azim: -70,
            sun: RGB(r: 1.0, g: 0.82, b: 0.62), sunI: 750,
            amb: RGB(r: 0.75, g: 0.72, b: 0.72), ambI: 350,
            sky: RGB(r: 0.98, g: 0.80, b: 0.68), lantern: false),
        Key(hour: 10, period: .day, elev: 65, azim: -20,
            sun: RGB(r: 1.0, g: 0.98, b: 0.94), sunI: 1100,
            amb: RGB(r: 0.85, g: 0.88, b: 0.95), ambI: 450,
            sky: RGB(r: 0.62, g: 0.80, b: 0.95), lantern: false),
        Key(hour: 16, period: .sunset, elev: 8, azim: 75,
            sun: RGB(r: 1.0, g: 0.55, b: 0.32), sunI: 650,
            amb: RGB(r: 0.62, g: 0.45, b: 0.45), ambI: 280,
            sky: RGB(r: 0.93, g: 0.52, b: 0.38), lantern: false),
        Key(hour: 20, period: .night, elev: 55, azim: 30,
            sun: RGB(r: 0.55, g: 0.65, b: 0.95), sunI: 220,
            amb: RGB(r: 0.22, g: 0.27, b: 0.45), ambI: 160,
            sky: RGB(r: 0.07, g: 0.09, b: 0.20), lantern: true),
        Key(hour: 24, period: .night, elev: 55, azim: 30,
            sun: RGB(r: 0.55, g: 0.65, b: 0.95), sunI: 220,
            amb: RGB(r: 0.22, g: 0.27, b: 0.45), ambI: 160,
            sky: RGB(r: 0.07, g: 0.09, b: 0.20), lantern: true),
    ]

    static func period(hour: Int) -> Mode {
        let h = ((hour % 24) + 24) % 24
        switch h {
        case 6..<10: return .morning
        case 10..<16: return .day
        case 16..<20: return .sunset
        default: return .night
        }
    }

    static func hourValue(hour: Int, minute: Int) -> Double {
        Double(((hour % 24) + 24) % 24) + Double(max(0, min(59, minute))) / 60.0
    }

    static func sample(hour: Int, minute: Int, mode: Mode = .auto) -> Sample {
        switch mode {
        case .auto:
            return interpolate(hour: hourValue(hour: hour, minute: minute))
        case .morning:
            return interpolate(hour: 8)
        case .day:
            return interpolate(hour: 13)
        case .sunset:
            return interpolate(hour: 18)
        case .night:
            return interpolate(hour: 22)
        }
    }

    static func interpolate(hour raw: Double) -> Sample {
        var hour = raw.truncatingRemainder(dividingBy: 24)
        if hour < 0 { hour += 24 }
        var i = 0
        while i + 1 < keys.count && keys[i + 1].hour < hour { i += 1 }
        let a = keys[i]
        let b = keys[min(i + 1, keys.count - 1)]
        let span = max(0.0001, b.hour - a.hour)
        let t = GardenMath.clamp((hour - a.hour) / span, 0, 1)
        let periodHour = Int(hour) % 24
        return Sample(
            hour: hour,
            period: period(hour: periodHour),
            sunElevation: GardenMath.lerp(a.elev, b.elev, t),
            sunAzimuth: GardenMath.lerp(a.azim, b.azim, t),
            sunColor: RGB.lerp(a.sun, b.sun, t: t),
            sunIntensity: GardenMath.lerp(a.sunI, b.sunI, t),
            ambientColor: RGB.lerp(a.amb, b.amb, t: t),
            ambientIntensity: GardenMath.lerp(a.ambI, b.ambI, t),
            sky: RGB.lerp(a.sky, b.sky, t: t),
            lantern: t < 0.5 ? a.lantern : b.lantern,
            radioGlowAllowed: period(hour: periodHour) == .night
                || period(hour: periodHour) == .sunset
                || hour >= 19)
    }
}
