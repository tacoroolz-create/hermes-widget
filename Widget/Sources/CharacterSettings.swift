import Foundation

/// What the user changed about a character, for characters whose own manifest
/// is not a place anything can be written.
///
/// A bundled character's entry lives in `characters.json` inside the app
/// bundle, which every build and every Sparkle update replaces wholesale; an
/// imported character's `character.json` is the pack as it arrived, and
/// overwriting it would quietly fork the pack. So edits land in one overlay
/// file beside `commands.json`, and both readers lay it over the roster they
/// built — `Character.load()` here, `merged_characters()` in serve.py.
///
/// Everything the *page* needs is in here, because the page is what acts on it:
/// the label it shows, the backend and model it switches to, the prompt it
/// sends. The voice is deliberately not — only the Swift side speaks, and the
/// voice already has a home in UserDefaults with a fallback that predates the
/// roster (`Voice.voiceKey`).
enum CharacterSettings {
    static let file = Support.root.appendingPathComponent("character-settings.json")

    /// Empty means "no opinion": the manifest's value shows through, and for
    /// backend and model that means whatever is already answering keeps
    /// answering.
    struct Fields: Codable, Equatable {
        var label = "", backend = "", model = "", prompt = ""

        var isEmpty: Bool { self == Fields() }

        init() {}

        /// Written by hand because Swift's synthesised decoder throws on a
        /// missing key rather than using the property's default, and an overlay
        /// written by an older build will be missing whichever field came last.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func string(_ key: CodingKeys) -> String {
                ((try? c.decode(String.self, forKey: key)) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            label = string(.label)
            backend = string(.backend)
            model = string(.model)
            prompt = string(.prompt)
        }
    }

    static func all() -> [String: Fields] {
        guard let data = try? Data(contentsOf: file),
              let map = try? JSONDecoder().decode([String: Fields].self, from: data)
        else { return [:] }
        return map
    }

    static func of(_ name: String) -> Fields { all()[name] ?? Fields() }

    /// A character edited back to its defaults is removed rather than stored
    /// empty, so the file describes edits and not every character that has ever
    /// been opened in the settings window.
    static func set(_ name: String, _ fields: Fields) {
        var map = all()
        if fields.isEmpty { map.removeValue(forKey: name) } else { map[name] = fields }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(map).write(to: file)
    }

    /// Removing a character has to take its settings with it, or a later
    /// character built under the same name inherits a stranger's prompt.
    static func forget(_ name: String) {
        set(name, Fields())
    }
}
