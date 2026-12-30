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
        var exposureOffset: Double
        var bloomIntensity: Double
        var bloomThreshold: Double
        var fireflyOpacity: Double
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
        var exposure: Double
        var bloomI: Double
        var bloomT: Double
        var firefly: Double
    }

    /// Camera tone mapping. Auto-exposure is off so a dark night cannot
    /// blow itself out into harsh daylight.
    static let wantsHDR = true
    static let wantsExposureAdaptation = false
    static let dayExposureOffset = 0.0
    static let nightExposureOffset = -0.65
    static let dayBloomIntensity = 0.12
    static let nightBloomIntensity = 0.28
    static let dayBloomThreshold = 0.90
    static let nightBloomThreshold = 0.72

    /// Intimate lantern pools. The garden is about 8 m across, so a 9 m
    /// falloff used to light every corner at once.
    static let lanternAttenuationStart = 0.35
    static let lanternAttenuationEnd = 4.6
    static let lampAttenuationEnd = 4.2
    static let attenuationFalloffExponent = 2.0

    private static let keys: [Key] = [
        Key(hour: 0, period: .night, elev: 18, azim: 28,
            sun: RGB(r: 0.55, g: 0.65, b: 0.88), sunI: 50,
            amb: RGB(r: 0.14, g: 0.18, b: 0.34), ambI: 40,
            sky: RGB(r: 0.03, g: 0.04, b: 0.09), lantern: true, lanternI: 165, lanternE: 0.45,
            lampI: 120, envI: 0.04, exposure: -0.65, bloomI: 0.28, bloomT: 0.72, firefly: 1),
        Key(hour: 6, period: .morning, elev: 15, azim: -70,
            sun: RGB(r: 1.0, g: 0.82, b: 0.62), sunI: 750,
            amb: RGB(r: 0.75, g: 0.72, b: 0.72), ambI: 350,
            sky: RGB(r: 0.98, g: 0.80, b: 0.68), lantern: false, lanternI: 12, lanternE: 0.03,
            lampI: 0, envI: 0.7, exposure: 0, bloomI: 0.12, bloomT: 0.90, firefly: 0),
        Key(hour: 10, period: .day, elev: 65, azim: -20,
            sun: RGB(r: 1.0, g: 0.98, b: 0.94), sunI: 1100,
            amb: RGB(r: 0.85, g: 0.88, b: 0.95), ambI: 450,
            sky: RGB(r: 0.62, g: 0.80, b: 0.95), lantern: false, lanternI: 0, lanternE: 0,
            lampI: 0, envI: 1.0, exposure: 0, bloomI: 0.12, bloomT: 0.90, firefly: 0),
        Key(hour: 15.5, period: .day, elev: 40, azim: 20,
            sun: RGB(r: 1.0, g: 0.90, b: 0.78), sunI: 980,
            amb: RGB(r: 0.80, g: 0.78, b: 0.82), ambI: 400,
            sky: RGB(r: 0.70, g: 0.78, b: 0.90), lantern: false, lanternI: 0, lanternE: 0,
            lampI: 0, envI: 0.9, exposure: 0, bloomI: 0.12, bloomT: 0.90, firefly: 0),
        Key(hour: 16, period: .sunset, elev: 8, azim: 75,
            sun: RGB(r: 1.0, g: 0.55, b: 0.32), sunI: 620,
            amb: RGB(r: 0.58, g: 0.42, b: 0.42), ambI: 160,
            sky: RGB(r: 0.93, g: 0.52, b: 0.38), lantern: true, lanternI: 70, lanternE: 0.22,
            lampI: 50, envI: 0.16, exposure: -0.22, bloomI: 0.20, bloomT: 0.80, firefly: 0.35),
        Key(hour: 20, period: .night, elev: 18, azim: 28,
            sun: RGB(r: 0.55, g: 0.65, b: 0.88), sunI: 50,
            amb: RGB(r: 0.14, g: 0.18, b: 0.34), ambI: 40,
            sky: RGB(r: 0.03, g: 0.04, b: 0.09), lantern: true, lanternI: 165, lanternE: 0.45,
            lampI: 120, envI: 0.04, exposure: -0.65, bloomI: 0.28, bloomT: 0.72, firefly: 1),
        Key(hour: 24, period: .night, elev: 18, azim: 28,
            sun: RGB(r: 0.55, g: 0.65, b: 0.88), sunI: 50,
            amb: RGB(r: 0.14, g: 0.18, b: 0.34), ambI: 40,
            sky: RGB(r: 0.03, g: 0.04, b: 0.09), lantern: true, lanternI: 165, lanternE: 0.45,
            lampI: 120, envI: 0.04, exposure: -0.65, bloomI: 0.28, bloomT: 0.72, firefly: 1),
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
        exposureOffset: 0,
        bloomIntensity: 0.12,
        bloomThreshold: 0.90,
        fireflyOpacity: 0,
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

    /// Fractional-hour sample used by the Time of Day slider.
    static func sample(hourValue: Double, mode: Mode = .auto, evenLight: Bool = false) -> Sample {
        if evenLight { return evenStudio }
        switch mode {
        case .auto:
            let hour = hourValue >= 24 ? 0 : GardenTimeOfDay.clampHour(hourValue)
            return readable(interpolate(hour: hour))
        case .morning:
            return sample(hour: 8, minute: 0, mode: .morning)
        case .day:
            return sample(hour: 13, minute: 0, mode: .day)
        case .sunset:
            return sample(hour: 18, minute: 0, mode: .sunset)
        case .night:
            return sample(hour: 22, minute: 0, mode: .night)
        }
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
            exposureOffset: GardenMath.lerp(a.exposure, b.exposure, t),
            bloomIntensity: GardenMath.lerp(a.bloomI, b.bloomI, t),
            bloomThreshold: GardenMath.lerp(a.bloomT, b.bloomT, t),
            fireflyOpacity: GardenMath.lerp(a.firefly, b.firefly, t),
            radioGlowAllowed: period(hour: periodHour) == .night
                || period(hour: periodHour) == .sunset
                || hour >= 19)
    }
}
