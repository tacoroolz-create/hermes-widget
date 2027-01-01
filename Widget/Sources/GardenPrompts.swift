import Foundation

/// Per-character system prompts for the Vera City garden roster.
/// SceneKit-free so persistence and persona switching can be unit tested.
enum GardenPrompts {
    static func key(for character: GardenRoster.Character) -> String {
        "veraCity.prompt.\(character.rawValue)"
    }

    static func load(_ character: GardenRoster.Character,
                     defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: key(for: character)) ?? ""
    }

    static func save(_ prompt: String,
                     for character: GardenRoster.Character,
                     defaults: UserDefaults = .standard) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: key(for: character))
        } else {
            defaults.set(trimmed, forKey: key(for: character))
        }
    }

    /// Garden picker name maps onto the existing `characters.json` persona ids.
    static func personaID(for character: GardenRoster.Character) -> String {
        character.rawValue
    }

    static func visibleName(_ character: GardenRoster.Character) -> String {
        character.menuTitle
    }

    static func replaceVera(_ text: String, with character: GardenRoster.Character) -> String {
        guard character != .vera else { return text }
        return text.replacingOccurrences(of: "Vera", with: character.menuTitle)
    }

    static func inputPlaceholder(_ character: GardenRoster.Character) -> String {
        "Ask \(character.menuTitle)…"
    }

    static func windowTitle(_ character: GardenRoster.Character) -> String {
        "\(character.menuTitle) City"
    }

    static func senderLabel(_ character: GardenRoster.Character) -> String {
        character.menuTitle
    }
}
