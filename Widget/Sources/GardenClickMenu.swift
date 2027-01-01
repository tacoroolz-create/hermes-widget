import Foundation

/// Native click-on-Vera menu. SceneKit-free so the item list and lock
/// checkmarks can be tested without AppKit.
enum GardenClickMenu {
    enum Action: Equatable, Sendable {
        case emote(String)
        case lock(GardenLock.Spot)
        case stayPut
        case resumeRoutine
    }

    struct Item: Equatable, Sendable {
        var title: String
        var action: Action?
        var checked: Bool
        var enabled: Bool
        var children: [Item]
    }

    static let emotes: [(title: String, id: String)] = [
        ("Sunrise Salutation", "sunrise"),
        ("Look Around", "look_around"),
        ("Gentle Sway (Dance)", "dance"),
        ("Laugh", "laugh"),
        ("Shrug", "shrug"),
        ("Sad", "sad"),
        ("Bow", "bow"),
    ]

    static let idleActions: [(title: String, id: String)] = GardenEmotes.spriteIdleActions

    static func items(lock: GardenLock, character: GardenRoster.Character = .vera) -> [Item] {
        [
            Item(title: character.menuTitle, action: nil, checked: false, enabled: false, children: []),
            Item(title: "Emotes", action: nil, checked: false, enabled: true,
                 children: emotes.map {
                     Item(title: $0.title, action: .emote($0.id), checked: false,
                          enabled: true, children: [])
                 }),
            Item(title: "Idle Actions", action: nil, checked: false, enabled: true,
                 children: idleActions.map {
                     Item(title: $0.title, action: .emote($0.id), checked: false,
                          enabled: true, children: [])
                 }),
            Item(title: "Move & Lock Here", action: nil, checked: false, enabled: true,
                 children: [GardenLock.Spot.center, .teaChair, .chaiseLounge, .vintageRadio].map {
                     Item(title: $0.menuTitle, action: .lock($0),
                          checked: lock.locked && lock.spot == $0,
                          enabled: true, children: [])
                 }),
            Item(title: lock.locked ? "Stay Put Here ✓" : "Stay Put Here",
                 action: .stayPut, checked: lock.locked && lock.spot == .here,
                 enabled: true, children: []),
            Item(title: "Resume Calm Routine", action: .resumeRoutine,
                 checked: !lock.locked, enabled: lock.locked, children: []),
        ]
    }
}
