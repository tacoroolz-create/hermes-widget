import Foundation

/// Maps the Vera City garden character onto the desktop sprite roster.
/// Foundation only, so the minimize/restore sync can be unit tested.
enum GardenPetSync {
    static func spriteCharacter(for character: GardenRoster.Character) -> String {
        character.rawValue
    }

    /// Bundled artwork directory relative to the web root.
    /// Mia's desktop sprites live in `body_sprites`; Vera's live in `characters/vera`.
    static func spriteDirectory(for character: GardenRoster.Character) -> String {
        switch character {
        case .vera: return "characters/vera"
        case .mia: return "body_sprites"
        case .pip: return "characters/pip"
        case .mike: return "characters/mike"
        }
    }
}
