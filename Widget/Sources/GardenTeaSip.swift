import Foundation

/// Occasional tea sip while Vera is seated in the tea chair.
enum GardenTeaSip {
    static let clipID = "sit_chair_tea_sip"
    static let clipFile = "vera_sit_chair_tea_sip.usdz"
    static let restClip = "sit_chair_tea"
    static let intervalMin = 45.0
    static let intervalMax = 90.0
    static let duration = 4.2

    static func isSeatedTea(clip: String) -> Bool {
        clip == restClip || clip == clipID
    }

    static func shouldSchedule(clip: String, sipping: Bool, clipAvailable: Bool) -> Bool {
        clipAvailable && !sipping && clip == restClip
    }

    static func delay(pick: Int) -> Double {
        let span = intervalMax - intervalMin
        return intervalMin + Double(abs(pick) % Int(span + 1))
    }

    static func wallDuration(speed: Double = GardenLocomotion.playbackTempo) -> Double {
        GardenLocomotion.wallDuration(clipDuration: duration, speed: speed)
    }
}
