import Foundation

/// Now Playing card and radio/Spotify source for the Vera City right pane.
enum GardenMusicPanel {
    enum Source: String, CaseIterable, Sendable {
        case radio
        case spotify

        var menuTitle: String {
            switch self {
            case .radio: return "Radio"
            case .spotify: return "Spotify"
            }
        }
    }

    static let sourceKey = "veraCity.music.source"
    static let volumeKey = "veraCity.music.volume"

    struct StationPill: Equatable, Sendable {
        var id: String
        var name: String
    }

    struct Snapshot: Equatable, Sendable {
        var title: String
        var active: Bool
        var source: Source
        var volume: Int
        var stations: [StationPill]
    }

    static func clampVolume(_ value: Int) -> Int {
        max(0, min(100, value))
    }

    static func nowPlayingTitle(_ snapshot: Snapshot) -> String {
        snapshot.active ? snapshot.title : "Nothing playing"
    }

    static func pills(from names: [(id: String, name: String)]) -> [StationPill] {
        names.map { StationPill(id: $0.id, name: $0.name) }
    }
}
