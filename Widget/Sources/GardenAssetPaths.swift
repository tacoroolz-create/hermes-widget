import Foundation

/// Where Vera City looks for `garden_layout.json` and the USDZ meshes.
/// Bundle resources win, then a checkout's `assets/vera-city/`.
enum GardenAssetPaths {
    static let layoutFile = "garden_layout.json"
    static let apartmentLayoutFile = "mia/scene/apartment_layout.json"

    static let sceneFiles = [
        "garden_stage.usdz", "prop_tea_table.usdz", "prop_garden_chair.usdz",
        "prop_chaise_lounge.usdz", "prop_side_stool.usdz", "prop_vintage_radio.usdz",
        "prop_teapot.usdz", "prop_teacup.usdz", "prop_hinged_book.usdz",
        "prop_trellis_lantern.usdz", "prop_garden_lamppost.usdz", "prop_garden_cat.usdz",
    ]

    static let animationFiles = [
        "vera_idle.usdz", "vera_walk.usdz", "vera_sit_chair_tea.usdz",
        "vera_turn_radio.usdz", "vera_sit_lounge_read.usdz", "vera_stretch.usdz",
        "vera_emote_yoga.usdz", "vera_emote_stretch_yawn.usdz", "vera_emote_look_around.usdz",
        "vera_emote_laugh.usdz", "vera_emote_shrug.usdz", "vera_emote_sad.usdz",
        "vera_emote_bow.usdz", "vera_emote_sunrise_salutation.usdz",
        "vera_emote_dance.usdz", "vera_sit_chair_tea_sip.usdz",
        "vera_idle_chin_rub.usdz", "vera_idle_dress_straighten.usdz",
        "vera_idle_look_around.usdz", "vera_idle_nail_check.usdz",
        "vera_idle_stretch.usdz", "vera_idle_yawn.usdz",
    ]

    static let textureFiles = [
        "vera_dress_sage.png", "vera_dress_rose.png",
        "vera_dress_midnight.png", "vera_dress_terracotta.png",
    ]

    static func resolveTexture(_ file: String, root: URL, fileManager: FileManager = .default) -> URL? {
        let guesses = [
            root.appendingPathComponent("textures").appendingPathComponent(file),
            root.appendingPathComponent(file),
        ]
        return guesses.first { fileManager.fileExists(atPath: $0.path) }
    }

    static func candidateRoots(bundleResource: URL?,
                               cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)) -> [URL] {
        var roots: [URL] = []
        if let bundleResource {
            roots.append(bundleResource.appendingPathComponent("vera-city"))
        }
        roots.append(cwd.appendingPathComponent("assets/vera-city"))
        roots.append(cwd.appendingPathComponent("vera-city"))
        return roots
    }

    static func firstExistingRoot(bundleResource: URL?,
                                  cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                                  fileManager: FileManager = .default) -> URL? {
        for root in candidateRoots(bundleResource: bundleResource, cwd: cwd) {
            let layout = root.appendingPathComponent(layoutFile)
            if fileManager.fileExists(atPath: layout.path) { return root }
        }
        return candidateRoots(bundleResource: bundleResource, cwd: cwd).first
    }

    static func layoutURL(bundleResource: URL?,
                          cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                          fileManager: FileManager = .default) -> URL? {
        layoutURL(stage: .teaGarden, bundleResource: bundleResource, cwd: cwd, fileManager: fileManager)
    }

    static func layoutURL(stage: GardenRoster.Stage,
                          bundleResource: URL?,
                          cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                          fileManager: FileManager = .default) -> URL? {
        let relative = stage.layoutFile
        for root in candidateRoots(bundleResource: bundleResource, cwd: cwd) {
            let url = root.appendingPathComponent(relative)
            if fileManager.fileExists(atPath: url.path) { return url }
        }
        if stage == .synthwaveApartment {
            return layoutURL(stage: .teaGarden, bundleResource: bundleResource, cwd: cwd, fileManager: fileManager)
        }
        return nil
    }

    /// Resolve a layout `asset` path (`usdz/garden_stage.usdz`) against the
    /// on-disk convention (`usdz/scene/` and `usdz/animations/`).
    static func resolveUSDZ(_ asset: String, root: URL, fileManager: FileManager = .default) -> URL? {
        let name = URL(fileURLWithPath: asset).lastPathComponent
        let guesses = [
            root.appendingPathComponent(asset),
            root.appendingPathComponent("usdz/scene").appendingPathComponent(name),
            root.appendingPathComponent("usdz/animations").appendingPathComponent(name),
            root.appendingPathComponent("usdz/outfits").appendingPathComponent(name),
            root.appendingPathComponent("usdz").appendingPathComponent(name),
            root.appendingPathComponent("mia/scene/usdz").appendingPathComponent(name),
            root.appendingPathComponent("mia/animations/usdz").appendingPathComponent(name),
            root.appendingPathComponent("mia/scene").appendingPathComponent(name),
            root.appendingPathComponent("mia/animations").appendingPathComponent(name),
            root.appendingPathComponent("mia/outfits").appendingPathComponent(name),
            root.appendingPathComponent("pip/animations/usdz").appendingPathComponent(name),
            root.appendingPathComponent("pip/animations").appendingPathComponent(name),
            root.appendingPathComponent("mike/animations/usdz").appendingPathComponent(name),
            root.appendingPathComponent("mike/animations").appendingPathComponent(name),
            root.appendingPathComponent("mike/outfits").appendingPathComponent(name),
            root.appendingPathComponent(name),
        ]
        return guesses.first { fileManager.fileExists(atPath: $0.path) }
    }
}
