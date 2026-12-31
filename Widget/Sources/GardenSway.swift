import Foundation

/// Music-responsive gentle sway. Vera only dances while she is standing idle.
enum GardenSway {
    static let defaultsKey = "veraCity.swayToMusic"
    static let defaultOn = true
    static let clipID = "dance"
    static let clipFile = "vera_emote_dance.usdz"
    static let fallbackClip = "idle"

    struct Context: Equatable, Sendable {
        var enabled: Bool
        var musicPlaying: Bool
        var standingIdle: Bool
        var lockedToChair: Bool
        var focusActive: Bool
        var chatting: Bool
        var clipAvailable: Bool
    }

    static func shouldSway(_ context: Context) -> Bool {
        context.enabled
            && context.musicPlaying
            && context.standingIdle
            && !context.lockedToChair
            && !context.focusActive
            && !context.chatting
    }

    static func clip(available: Bool) -> String {
        available ? clipID : fallbackClip
    }
}
