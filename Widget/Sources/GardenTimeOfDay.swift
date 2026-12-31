import Foundation

/// Continuous time-of-day scrubber. Live Clock stays on by default so the
/// garden still follows the Mac clock until the slider is dragged.
struct GardenTimeOfDay: Equatable, Sendable {
    static let liveClockKey = "veraCity.lighting.liveClock"
    static let sliderHourKey = "veraCity.lighting.sliderHour"
    static let minHour = 0.0
    static let maxHour = 24.0

    var liveClock: Bool = true
    var sliderHour: Double = 12

    static func clampHour(_ hour: Double) -> Double {
        GardenMath.clamp(hour, minHour, maxHour)
    }

    static func hourValue(from date: Date, calendar: Calendar = .current) -> Double {
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let second = calendar.component(.second, from: date)
        return Double(hour) + Double(minute) / 60.0 + Double(second) / 3600.0
    }

    mutating func setLiveClock(_ on: Bool) {
        liveClock = on
    }

    mutating func scrub(_ hour: Double) {
        sliderHour = Self.clampHour(hour)
        liveClock = false
    }

    func resolvedHour(now: Date = Date(), calendar: Calendar = .current) -> Double {
        liveClock ? Self.hourValue(from: now, calendar: calendar) : sliderHour
    }

    func label(now: Date = Date(), calendar: Calendar = .current) -> String {
        let hour = resolvedHour(now: now, calendar: calendar)
        if liveClock { return "Live" }
        return "\(periodName(hour: hour)) · \(clockText(hour: hour))"
    }

    func periodName(hour: Double) -> String {
        let h = wrapped(hour)
        switch h {
        case 5..<7: return "Dawn"
        case 7..<11: return "Morning"
        case 11..<15: return "Noon"
        case 15..<18.75: return "Golden Hour"
        case 18.75..<20: return "Dusk"
        default: return "Night"
        }
    }

    func clockText(hour: Double) -> String {
        let wrappedHour = wrapped(hour)
        var hours = Int(wrappedHour)
        var minutes = Int(((wrappedHour - Double(hours)) * 60.0).rounded())
        if minutes == 60 {
            minutes = 0
            hours = (hours + 1) % 24
        }
        let suffix = hours >= 12 ? "PM" : "AM"
        let twelve = hours % 12 == 0 ? 12 : hours % 12
        return String(format: "%d:%02d %@", twelve, minutes, suffix)
    }

    /// Soft atmospheric fog. Night stays thin so the approved lantern mood
    /// is not washed out.
    static func fogDensity(hour: Double, evenLight: Bool) -> Double {
        if evenLight { return 0.002 }
        let h = wrapped(hour)
        switch h {
        case 5..<7: return 0.012
        case 7..<16: return 0.004
        case 16..<18: return 0.010
        case 18..<20: return 0.014
        default: return 0.008
        }
    }

    static func fogStart(hour: Double, evenLight: Bool) -> Double {
        evenLight ? 18 : (wrapped(hour) >= 20 || wrapped(hour) < 6 ? 8.5 : 12)
    }

    static func fogEnd(hour: Double, evenLight: Bool) -> Double {
        evenLight ? 42 : (wrapped(hour) >= 20 || wrapped(hour) < 6 ? 28 : 36)
    }

    private func wrapped(_ hour: Double) -> Double {
        var value = hour.truncatingRemainder(dividingBy: 24)
        if value < 0 { value += 24 }
        return value
    }

    private static func wrapped(_ hour: Double) -> Double {
        var value = hour.truncatingRemainder(dividingBy: 24)
        if value < 0 { value += 24 }
        return value
    }
}
