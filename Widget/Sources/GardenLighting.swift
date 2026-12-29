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
            sun: RGB(r: 0.62, g: 0.70, b: 0.95), sunI: 380,
            amb: RGB(r: 0.40, g: 0.43, b: 0.55), ambI: 340,
            sky: RGB(r: 0.12, g: 0.14, b: 0.26), lantern: true),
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
            sun: RGB(r: 0.62, g: 0.70, b: 0.95), sunI: 380,
            amb: RGB(r: 0.40, g: 0.43, b: 0.55), ambI: 340,
            sky: RGB(r: 0.12, g: 0.14, b: 0.26), lantern: true),
        Key(hour: 24, period: .night, elev: 55, azim: 30,
            sun: RGB(r: 0.62, g: 0.70, b: 0.95), sunI: 380,
            amb: RGB(r: 0.40, g: 0.43, b: 0.55), ambI: 340,
            sky: RGB(r: 0.12, g: 0.14, b: 0.26), lantern: true),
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

    /// Bright, soft studio daylight. Used when Even Light is on, regardless of
    /// the clock or the selected time-of-day preset.
    static let evenStudio = Sample(
        hour: 13,
        period: .day,
        sunElevation: 68,
        sunAzimuth: -18,
        sunColor: RGB(r: 1.0, g: 0.99, b: 0.96),
        sunIntensity: 980,
        ambientColor: RGB(r: 0.93, g: 0.94, b: 0.96),
        ambientIntensity: 820,
        sky: RGB(r: 0.74, g: 0.85, b: 0.95),
        lantern: false,
        radioGlowAllowed: false)

    static func sample(hour: Int, minute: Int, mode: Mode = .auto, evenLight: Bool = false) -> Sample {
        if evenLight { return evenStudio }
        let raw: Sample
        switch mode {
        case .auto:
            raw = interpolate(hour: hourValue(hour: hour, minute: minute))
        case .morning:
            raw = interpolate(hour: 8)
        case .day:
            raw = interpolate(hour: 13)
        case .sunset:
            raw = interpolate(hour: 18)
        case .night:
            raw = interpolate(hour: 22)
        }
        return readable(raw)
    }

    /// Night and predawn stay atmospheric, but Vera has to remain readable
    /// when Even Light is off. Raise the fill floor without flattening noon.
    static func readable(_ sample: Sample) -> Sample {
        let dark = sample.period == .night || sample.hour < 6.25 || sample.hour >= 20
        guard dark else { return sample }
        var lit = sample
        lit.sunIntensity = max(sample.sunIntensity, 460)
        lit.ambientIntensity = max(sample.ambientIntensity, 400)
        lit.ambientColor = RGB(
            r: max(sample.ambientColor.r, 0.42),
            g: max(sample.ambientColor.g, 0.44),
            b: max(sample.ambientColor.b, 0.52))
        lit.sky = RGB(
            r: max(sample.sky.r, 0.16),
            g: max(sample.sky.g, 0.18),
            b: max(sample.sky.b, 0.28))
        return lit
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
