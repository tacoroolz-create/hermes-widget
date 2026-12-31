import Foundation

/// Titles the desktop Profile and Model Presets menus always offer, even
/// before the Hermes roster or a saved preset list has loaded.
enum GardenDesktopMenu {
    static let profileExtras = [
        "Vera Prompt…",
        "Mia Prompt…",
        "Character Settings…",
    ]

    static let presetAlways = [
        "Default",
        "Set Up Model…",
        "New Preset…",
    ]

    static func profileTitles(roster: [String]) -> [String] {
        let names = roster.isEmpty ? ["default"] : roster
        return names + profileExtras
    }

    static func presetTitles(saved: [String]) -> [String] {
        ["Default"] + saved + ["Set Up Model…", "New Preset…"]
    }
}
