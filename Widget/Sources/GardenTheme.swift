import Foundation

/// Stage-themed UI tokens. SceneKit-free so colors, type, and button shape
/// can be unit tested without AppKit.
enum GardenTheme {
    enum FontKind: String, Equatable, Sendable {
        case rounded
        case tech
    }

    struct RGB: Equatable, Sendable {
        var r: Double
        var g: Double
        var b: Double
    }

    struct Tokens: Equatable, Sendable {
        var background: RGB
        var card: RGB
        var accent: RGB
        var accentAlt: RGB
        var text: RGB
        var mutedText: RGB
        var border: RGB
        var buttonFill: RGB
        var buttonActive: RGB
        var fontKind: FontKind
        var cornerRadius: Double
        var usesPillButtons: Bool
    }

    static func tokens(for stage: GardenRoster.Stage) -> Tokens {
        switch stage {
        case .teaGarden:
            return Tokens(
                background: rgb(0xF3F7F1),
                card: rgb(0xE4EFE1),
                accent: rgb(0x4A7C59),
                accentAlt: rgb(0xD9899A),
                text: rgb(0x1F2D24),
                mutedText: rgb(0x6B4A54),
                border: rgb(0xD9899A),
                buttonFill: rgb(0xF6EEF0),
                buttonActive: rgb(0xF3D5DC),
                fontKind: .rounded,
                cornerRadius: 14,
                usesPillButtons: true)
        case .synthwaveApartment:
            return Tokens(
                background: rgb(0x0B0B14),
                card: rgb(0x131324),
                accent: rgb(0x00E5FF),
                accentAlt: rgb(0xB967FF),
                text: rgb(0xEAF8FF),
                mutedText: rgb(0x00E5FF),
                border: rgb(0x00E5FF),
                buttonFill: rgb(0x131324),
                buttonActive: rgb(0xB967FF),
                fontKind: .tech,
                cornerRadius: 2,
                usesPillButtons: false)
        }
    }

    static func rgb(_ hex: Int) -> RGB {
        RGB(r: Double((hex >> 16) & 0xFF) / 255.0,
            g: Double((hex >> 8) & 0xFF) / 255.0,
            b: Double(hex & 0xFF) / 255.0)
    }
}

/// Mutually exclusive button groups. Action buttons never stay selected.
enum GardenButtonHighlight {
    static let exclusiveGroups: [String: [String]] = [
        "character": ["vera", "mia"],
        "stage": ["teaGarden", "synthwaveApartment"],
        "camera": GardenCamera.Preset.allCases.map(\.rawValue),
        "dress": GardenWardrobe.Preset.allCases.map(\.rawValue),
        "musicSource": ["radio", "spotify"],
        "lockSpot": ["center", "teaChair", "chaiseLounge", "vintageRadio"],
        "lighting": GardenLighting.Mode.allCases.map(\.rawValue),
        "backend": ["hermes", "claude", "direct"],
    ]

    static let actionButtons = [
        "Reset Camera", "Laugh", "Shrug", "Sad", "Bow", "Sunrise Salutation",
        "Chin Rub", "Straighten Dress", "Look Around", "Check Nails", "Stretch", "Yawn",
        "Send", "Mic", "Play / Pause", "Prev", "Next", "Stop",
    ]

    static func highlight(group: String, selected: String) -> [String: Bool] {
        let options = exclusiveGroups[group] ?? []
        var states: [String: Bool] = [:]
        for option in options {
            states[option] = option == selected
        }
        return states
    }

    static func actionRemainsHighlighted(_ title: String) -> Bool {
        false && actionButtons.contains(title)
    }
}
