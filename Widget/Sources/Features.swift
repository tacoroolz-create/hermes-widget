import Foundation

/// The optional half of Vera Agent — Spotify, radio, reading, and the APIs the
/// user wires up herself.
///
/// Two things live here because they are the same idea: what the Features menu
/// shows, and what it shows *of*. A toggle is one bool in UserDefaults; a
/// custom command is one line in a JSON file both front ends read. Neither
/// earns a class.
enum Features {
    enum Kind: String, CaseIterable {
        case spotify, radio, reading, apis

        var label: String {
            switch self {
            case .spotify: return "Spotify"
            case .radio:   return "Radio & Podcasts"
            case .reading: return "Reading"
            case .apis:    return "Custom API Commands"
            }
        }
    }

    /// On unless turned off — a fresh install shows everything, and hiding is
    /// the deliberate act.
    static func on(_ kind: Kind) -> Bool {
        UserDefaults.standard.object(forKey: "feature.\(kind.rawValue)") as? Bool ?? true
    }

    static func set(_ kind: Kind, _ value: Bool) {
        UserDefaults.standard.set(value, forKey: "feature.\(kind.rawValue)")
    }
}

/// A command the user made: a name, a phrase to say, and a URL to GET.
///
/// The URL carries `{}` where the argument goes ("/wiki ada lovelace" →
/// `.../summary/ada%20lovelace`). No placeholder means the command takes no
/// argument and the URL is fetched as written.
struct CustomCommand: Codable, Equatable {
    var name: String        // slash name, no slash: "wiki"
    var phrase: String      // spoken prefix: "wiki" → "wiki ada lovelace"
    var url: String         // "https://…/{}"
}

/// `commands.json` in the support directory — written here, read by serve.py
/// so the chat window's slash commands and the spoken ones are one list.
enum CustomCommands {
    static let file = Support.root.appendingPathComponent("commands.json")

    static func all() -> [CustomCommand] {
        guard let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode([CustomCommand].self, from: data)
        else { return [] }
        return list
    }

    static func save(_ list: [CustomCommand]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(list).write(to: file)
    }

    /// Add or replace by name. Names are the identity: two `/wiki` would be
    /// one command with a coin toss deciding which.
    static func add(_ cmd: CustomCommand) {
        var list = all().filter { $0.name != cmd.name }
        list.append(cmd)
        save(list.sorted { $0.name < $1.name })
    }

    static func remove(named name: String) {
        save(all().filter { $0.name != name })
    }

    /// The spoken half: "wiki ada lovelace" → (the wiki command, "ada lovelace").
    /// nil when nothing the user made starts this phrase.
    static func match(_ normalized: String) -> (CustomCommand, String)? {
        guard Features.on(.apis) else { return nil }
        // Longest phrase first, so "book search X" wins over a "book" command.
        for cmd in all().sorted(by: { $0.phrase.count > $1.phrase.count }) {
            let phrase = cmd.phrase.lowercased()
            guard !phrase.isEmpty else { continue }
            if normalized == phrase { return (cmd, "") }
            if normalized.hasPrefix(phrase + " ") {
                return (cmd, String(normalized.dropFirst(phrase.count + 1)))
            }
        }
        return nil
    }
}
