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
        var lanternIntensity: Double
        var lanternEmission: Double
        var lampIntensity: Double
        var environmentIntensity: Double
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
        var lanternI: Double
        var lanternE: Double
        var lampI: Double
        var envI: Double
    }

    /// Camera tone mapping. Auto-exposure is off so a dark night cannot
    /// blow itself out into harsh daylight.
    static let wantsHDR = true
    static let wantsExposureAdaptation = false
    static let exposureOffset = -0.15
    static let bloomIntensity = 0.18
    static let bloomThreshold = 0.85

    private static let keys: [Key] = [
        Key(hour: 0, period: .night, elev: 18, azim: 28,
            sun: RGB(r: 0.48, g: 0.56, b: 0.82), sunI: 130,
            amb: RGB(r: 0.18, g: 0.22, b: 0.38), ambI: 130,
            sky: RGB(r: 0.05, g: 0.07, b: 0.14), lantern: true, lanternI: 360, lanternE: 0.65,
            lampI: 240, envI: 0.18),
        Key(hour: 6, period: .morning, elev: 15, azim: -70,
            sun: RGB(r: 1.0, g: 0.82, b: 0.62), sunI: 750,
            amb: RGB(r: 0.75, g: 0.72, b: 0.72), ambI: 350,
            sky: RGB(r: 0.98, g: 0.80, b: 0.68), lantern: false, lanternI: 20, lanternE: 0.04,
            lampI: 0, envI: 0.7),
        Key(hour: 10, period: .day, elev: 65, azim: -20,
            sun: RGB(r: 1.0, g: 0.98, b: 0.94), sunI: 1100,
            amb: RGB(r: 0.85, g: 0.88, b: 0.95), ambI: 450,
            sky: RGB(r: 0.62, g: 0.80, b: 0.95), lantern: false, lanternI: 0, lanternE: 0,
            lampI: 0, envI: 1.0),
        Key(hour: 15.5, period: .day, elev: 40, azim: 20,
            sun: RGB(r: 1.0, g: 0.90, b: 0.78), sunI: 980,
            amb: RGB(r: 0.80, g: 0.78, b: 0.82), ambI: 400,
            sky: RGB(r: 0.70, g: 0.78, b: 0.90), lantern: false, lanternI: 0, lanternE: 0,
            lampI: 0, envI: 0.9),
        Key(hour: 16, period: .sunset, elev: 8, azim: 75,
            sun: RGB(r: 1.0, g: 0.55, b: 0.32), sunI: 620,
            amb: RGB(r: 0.58, g: 0.42, b: 0.42), ambI: 220,
            sky: RGB(r: 0.93, g: 0.52, b: 0.38), lantern: true, lanternI: 180, lanternE: 0.35,
            lampI: 120, envI: 0.45),
        Key(hour: 20, period: .night, elev: 18, azim: 28,
            sun: RGB(r: 0.48, g: 0.56, b: 0.82), sunI: 130,
            amb: RGB(r: 0.18, g: 0.22, b: 0.38), ambI: 130,
            sky: RGB(r: 0.05, g: 0.07, b: 0.14), lantern: true, lanternI: 360, lanternE: 0.65,
            lampI: 240, envI: 0.18),
        Key(hour: 24, period: .night, elev: 18, azim: 28,
            sun: RGB(r: 0.48, g: 0.56, b: 0.82), sunI: 130,
            amb: RGB(r: 0.18, g: 0.22, b: 0.38), ambI: 130,
            sky: RGB(r: 0.05, g: 0.07, b: 0.14), lantern: true, lanternI: 360, lanternE: 0.65,
            lampI: 240, envI: 0.18),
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
        sunIntensity: 760,
        ambientColor: RGB(r: 0.90, g: 0.91, b: 0.93),
        ambientIntensity: 520,
        sky: RGB(r: 0.74, g: 0.85, b: 0.95),
        lantern: false,
        lanternIntensity: 0,
        lanternEmission: 0,
        lampIntensity: 0,
        environmentIntensity: 1.0,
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

    /// Keep night atmospheric. The trellis lantern carries the warm focal
    /// light; moon and ambient stay soft so the garden is not washed out.
    static func readable(_ sample: Sample) -> Sample {
        sample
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
            lanternIntensity: GardenMath.lerp(a.lanternI, b.lanternI, t),
            lanternEmission: GardenMath.lerp(a.lanternE, b.lanternE, t),
            lampIntensity: GardenMath.lerp(a.lampI, b.lampI, t),
            environmentIntensity: GardenMath.lerp(a.envI, b.envI, t),
            radioGlowAllowed: period(hour: periodHour) == .night
                || period(hour: periodHour) == .sunset
                || hour >= 19)
    }
}
