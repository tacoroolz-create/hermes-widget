import Foundation

/// Which character is drawn — the desktop sprite and the chat window's portrait.
///
/// The roster comes from the bundled `characters.json`, the same file app.js
/// reads, so adding a character is a manifest edit and never a Swift edit.
enum Character {
    struct Entry {
        let name: String, label: String
        /// Where Swift loads the eight PNGs from — inside the bundle for the
        /// characters that ship, inside `Support.characters` for added ones.
        let artwork: URL?
        /// The same folder as a path the *page* can fetch, since app.js reaches
        /// the artwork over HTTP through serve.py rather than off disk.
        let webDir: String
        /// The head sheet. Not derivable from `artwork` — the built-in
        /// character's portrait sits beside the sprite folder rather than in it,
        /// which is why the manifest names it separately.
        let portrait: URL?
        let glow: Sprite.Glow?, idle: Sprite.Idle?
        /// Her voice: an `AVSpeechSynthesisVoice` identifier, or a
        /// `voicebox:<profile>`. Empty means "no opinion, use the global one".
        let voice: String
        /// False for the four that ship — they live in the bundle and cannot be
        /// deleted from the menu.
        let removable: Bool
        /// The label the manifest shipped, before any user edit — the Character
        /// Settings name field's placeholder, and what deleting a custom name
        /// falls back to.
        let defaultLabel: String
        /// Per-character overrides: the manifest's optional `settings` block
        /// (label, backend, model, prompt) laid UNDER the CharacterSettings
        /// overlay — the user's edits win when set. Empty means "whatever is
        /// already answering keeps answering".
        let backend: String, model: String, prompt: String
        /// This entry as the Character Settings window's form sees it: the
        /// effective values in the overlay's shape, with the label blanked when
        /// it is just the default. Compared against the form on save, so an
        /// untouched field never writes the overlay file.
        var fields: CharacterSettings.Fields {
            var f = CharacterSettings.Fields()
            f.label = label == defaultLabel ? "" : label
            f.backend = backend
            f.model = model
            f.prompt = prompt
            return f
        }
    }

    /// Resolve manifest `settings` + the CharacterSettings overlay into the
    /// effective tuple. The overlay (a user edit made in the Character Settings
    /// window) beats the manifest whenever it says anything at all.
    private static func settings(_ name: String, manifest: [String: Any]?)
        -> (label: String?, backend: String, model: String, prompt: String) {
        let mLabel = manifest?["label"] as? String
        let o = CharacterSettings.of(name)
        func pick(_ key: String, _ overlay: String) -> String {
            overlay.isEmpty ? (manifest?[key] as? String ?? "") : overlay
        }
        return (o.label.isEmpty ? mLabel : o.label,
                pick("backend", o.backend), pick("model", o.model), pick("prompt", o.prompt))
    }

    /// Recomputed rather than a `let`, because adding a character has to show up
    /// in the menu without a relaunch.
    static private(set) var all: [Entry] = load()

    static func reload() {
        all = load()
    }

    static var saved: String {
        get { UserDefaults.standard.string(forKey: "character") ?? fallback }
        set { UserDefaults.standard.set(newValue, forKey: "character") }
    }

    /// Resolve the saved name against the roster. A character deleted from the
    /// manifest since it was chosen would otherwise leave the sprite pointed at
    /// a directory that is not in the bundle, and every PNG would fail to load.
    static var current: Entry? {
        all.first { $0.name == saved } ?? all.first { $0.name == fallback } ?? all.first
    }

    static func apply() {
        guard let c = current else { return }
        Sprite.use(directory: c.artwork, glow: c.glow, idle: c.idle)
    }

    private static var fallback = "hermes"

    private static func load() -> [Entry] {
        var entries = bundled()
        if entries.isEmpty {
            // No manifest in the bundle: keep the built-in character working
            // rather than showing a sprite with no artwork.
            entries = [Entry(name: "hermes", label: "Hermes",
                             artwork: Bundle.main.url(forResource: "body_sprites",
                                                      withExtension: nil, subdirectory: "web"),
                             webDir: "body_sprites",
                             portrait: Bundle.main.url(forResource: "portrait",
                                                       withExtension: "png",
                                                       subdirectory: "web"),
                             glow: nil, idle: nil, voice: "", removable: false,
                             defaultLabel: "Hermes", backend: "", model: "", prompt: "")]
        }
        // A user character whose folder name collides with a bundled one would
        // give the menu two identical rows and `current` a coin toss. The
        // bundled one wins — it is the one the artwork in the app belongs to.
        let taken = Set(entries.map(\.name))
        entries += user().filter { !taken.contains($0.name) }

        // JSON objects have no order. Put the default first, then alphabetical,
        // so the menu does not reshuffle itself between launches.
        return entries.sorted {
            $0.name == fallback ? true
                : $1.name == fallback ? false
                : $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
    }

    /// The four that ship, read from the bundled `characters.json` — the same
    /// file app.js reads, so the roster cannot disagree between the two.
    private static func bundled() -> [Entry] {
        guard let url = Bundle.main.url(forResource: "characters", withExtension: "json",
                                        subdirectory: "web"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dict = root["characters"] as? [String: [String: Any]]
        else { return [] }
        if let d = root["default"] as? String { fallback = d }

        let web = Bundle.main.url(forResource: "web", withExtension: nil)
        return dict.map { key, value in
            let dir = value["dir"] as? String ?? "body_sprites"
            let s = settings(key, manifest: value["settings"] as? [String: Any])
            let manifestLabel = value["label"] as? String ?? key
            return Entry(name: key,
                         label: s.label ?? manifestLabel,
                         artwork: web?.appendingPathComponent(dir),
                         webDir: dir,
                         portrait: (value["portrait"] as? String)
                             .flatMap { web?.appendingPathComponent($0) },
                         glow: Sprite.Glow(value["glow"] as? [String: Any]),
                         idle: Sprite.Idle(value["idle"] as? [String: Any]),
                         voice: value["voice"] as? String ?? "",
                         removable: false,
                         defaultLabel: manifestLabel,
                         backend: s.backend, model: s.model, prompt: s.prompt)
        }
    }

    /// Characters the user added, one folder each under `Support.characters`,
    /// described by a `character.json` in the same shape as one entry of the
    /// bundled manifest. A folder with no manifest is still loaded — the name
    /// and the eight PNGs are all that is actually required — so dropping a
    /// folder in by hand works without writing any JSON.
    private static func user() -> [Entry] {
        Support.characterDirectories().compactMap { dir in
            let name = dir.lastPathComponent
            let json = (try? Data(contentsOf: dir.appendingPathComponent("character.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            // Without at least one expression PNG there is nothing to draw, and
            // a menu entry that renders an empty sprite is worse than no entry.
            guard FileManager.default.fileExists(
                atPath: dir.appendingPathComponent("idle_strip.png").path) else { return nil }
            let s = settings(name, manifest: json["settings"] as? [String: Any])
            let manifestLabel = json["label"] as? String ?? name.capitalized
            return Entry(name: name,
                         label: s.label ?? manifestLabel,
                         artwork: dir,
                         webDir: "user-characters/\(name)",
                         portrait: dir.appendingPathComponent("portrait.png"),
                         glow: Sprite.Glow(json["glow"] as? [String: Any]),
                         idle: Sprite.Idle(json["idle"] as? [String: Any]),
                         voice: json["voice"] as? String ?? "",
                         removable: true,
                         defaultLabel: manifestLabel,
                         backend: s.backend, model: s.model, prompt: s.prompt)
        }
    }
}
