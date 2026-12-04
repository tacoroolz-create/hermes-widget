import Foundation

/// Short one-shot poses Vera plays while she is standing idle.
///
/// The clips live next to her other art and are listed in a manifest, so
/// another clip is a folder plus a JSON entry and not a Swift change.
///
///     characters/vera/idles/manifest.json
///     characters/vera/idles/look_around/look_around_000.png
///
/// Cells are 296×444, the same size as one idle-strip cell, framed like
/// `neutral.png` (contain, center bottom). They are not the idle strip:
/// strip cell 0 sits about 15px left of `neutral.png`, and these frames
/// line up with `neutral.png`. The sprite fades across that gap.
///
/// A clip whose folder is missing or empty is skipped. The rest still play.
enum IdleFidgets {

    struct Clip: Equatable {
        var name: String
        var frames: Int
        var seconds: Double
        var loops: Bool
        var optional: Bool
    }

    struct Manifest: Equatable {
        var fps: Double
        var cellWidth: Int
        var cellHeight: Int
        var clips: [Clip]
    }

    /// A clip that actually has frames on disk, in manifest order.
    struct Ready: Equatable {
        var name: String
        var fps: Double
        var urls: [URL]
    }

    static let defaultGapMin = 20.0
    static let defaultGapMax = 60.0

    static func manifest(from data: Data) -> Manifest? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let cell = json["cell"] as? [Int] ?? []
        let fps = json["fps"] as? Double ?? 12
        let raw = json["clips"] as? [String: Any] ?? [:]
        let clips = raw.compactMap { name, value -> Clip? in
            guard let body = value as? [String: Any] else { return nil }
            let frames = body["frames"] as? Int ?? 0
            guard frames > 0 else { return nil }
            return Clip(name: name,
                        frames: frames,
                        seconds: body["seconds"] as? Double ?? Double(frames) / fps,
                        loops: body["loop"] as? Bool ?? false,
                        optional: body["optional"] as? Bool ?? false)
        }.sorted { $0.name < $1.name }
        return Manifest(fps: fps,
                        cellWidth: cell.count == 2 ? cell[0] : 296,
                        cellHeight: cell.count == 2 ? cell[1] : 444,
                        clips: clips)
    }

    /// Clips under `artwork/idles` whose frame folders are non-empty.
    static func load(artwork: URL) -> [Ready] {
        let root = artwork.appendingPathComponent("idles", isDirectory: true)
        guard let data = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
              let manifest = manifest(from: data) else { return [] }
        return manifest.clips.compactMap { clip in
            let urls = FocusFrames.frames(in: root.appendingPathComponent(clip.name, isDirectory: true))
            guard !urls.isEmpty else { return nil }
            return Ready(name: clip.name, fps: manifest.fps, urls: urls)
        }
    }

    /// A clip other than `previous` when there is one. A single clip may
    /// repeat; an empty list plays nothing.
    static func pick(from names: [String], avoiding previous: String?,
                     random index: (Int) -> Int) -> String? {
        guard !names.isEmpty else { return nil }
        let others = names.filter { $0 != previous }
        let pool = others.isEmpty ? names : others
        let choice = index(pool.count)
        if pool.indices.contains(choice) { return pool[choice] }
        return pool[0]
    }

    /// A wait in `[min, max]`. `unit` is 0...1. Swapped bounds are sorted,
    /// and a unit outside that range is clamped, so a bad random source
    /// cannot schedule a negative timer.
    static func delay(min: Double, max: Double, unit: Double) -> Double {
        let lo = Swift.min(min, max)
        let hi = Swift.max(min, max)
        let t = Swift.min(1, Swift.max(0, unit))
        return lo + (hi - lo) * t
    }
}
