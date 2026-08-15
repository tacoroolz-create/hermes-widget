import Foundation

/// Where the widget keeps things the *user* made, as opposed to things the
/// build produced.
///
/// Everything under `Contents/Resources` is the app bundle: it is replaced
/// wholesale by every `./build.sh` and by every Sparkle update, it is read-only
/// once the app is notarised and installed in /Applications, and nothing written
/// there survives. That was fine while the only characters were the four that
/// shipped. It stops being fine the moment someone can add their own.
///
/// So: bundled artwork stays in the bundle, and anything the user adds lands
/// here instead, where an update cannot tread on it.
enum Support {
    /// `~/Library/Application Support/Hermes`. Created on first access.
    static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("Hermes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// One directory per user-added character, each holding the same files a
    /// bundled one does — the eight expression PNGs, `idle_strip.png`,
    /// `portrait.png` — plus a `character.json` describing it.
    static let characters: URL = {
        let dir = root.appendingPathComponent("characters", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Directories inside `characters`, alphabetically. Anything that is not a
    /// directory, and any dotfile the Finder left behind, is skipped.
    static func characterDirectories() -> [URL] {
        let found = (try? FileManager.default.contentsOfDirectory(
            at: characters, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])) ?? []
        return found
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
