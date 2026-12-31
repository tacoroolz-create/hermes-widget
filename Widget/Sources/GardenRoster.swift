import Foundation

/// Independent character and stage selection. SceneKit-free so the pickers,
/// reading-prop rule, and atmosphere flags can be unit tested.
enum GardenRoster {
    static let characterKey = "veraCity.character"
    static let stageKey = "veraCity.stage"

    enum Character: String, CaseIterable, Sendable {
        case vera
        case mia

        var menuTitle: String {
            switch self {
            case .vera: return "Vera"
            case .mia: return "Mia"
            }
        }

        var clipPrefix: String { rawValue }
        var dressPickerEnabled: Bool { self == .vera }
        var readingPropFile: String {
            self == .mia ? "prop_tablet.usdz" : "prop_hinged_book.usdz"
        }
        var readingPropID: String {
            self == .mia ? "prop_tablet" : "prop_hinged_book"
        }
        var usesBookHinge: Bool { self == .vera }
    }

    enum Stage: String, CaseIterable, Sendable {
        case teaGarden
        case synthwaveApartment

        var menuTitle: String {
            switch self {
            case .teaGarden: return "Tea Garden"
            case .synthwaveApartment: return "Synthwave Apartment"
            }
        }

        var layoutFile: String {
            switch self {
            case .teaGarden: return "garden_layout.json"
            case .synthwaveApartment: return "mia/scene/apartment_layout.json"
            }
        }

        var isOutdoor: Bool { self == .teaGarden }
        var showsLanterns: Bool { isOutdoor }
        var showsFireflies: Bool { isOutdoor }
        var showsDayLife: Bool { isOutdoor }
        var showsRainStreaks: Bool { isOutdoor }
    }

    struct Selection: Equatable, Sendable {
        var character: Character = .vera
        var stage: Stage = .teaGarden
    }

    static func character(raw: String?) -> Character {
        Character(rawValue: raw ?? "") ?? .vera
    }

    static func stage(raw: String?) -> Stage {
        Stage(rawValue: raw ?? "") ?? .teaGarden
    }

    static func restore(defaults: UserDefaults = .standard) -> Selection {
        Selection(
            character: character(raw: defaults.string(forKey: characterKey)),
            stage: stage(raw: defaults.string(forKey: stageKey)))
    }

    static func persist(_ selection: Selection, defaults: UserDefaults = .standard) {
        defaults.set(selection.character.rawValue, forKey: characterKey)
        defaults.set(selection.stage.rawValue, forKey: stageKey)
    }

    /// Vera clips stay `vera_*.usdz`. Mia uses the same suffix with a `mia_` prefix.
    static func clipFile(character: Character, veraFile: String) -> String {
        let name = URL(fileURLWithPath: veraFile).lastPathComponent
        if name.hasPrefix("vera_") {
            return character.clipPrefix + String(name.dropFirst(4))
        }
        return name
    }

    static func idleAsset(character: Character) -> String {
        switch character {
        case .vera: return "usdz/animations/vera_idle.usdz"
        case .mia: return "mia/animations/usdz/mia_idle.usdz"
        }
    }

    static let miaAnimationFiles = [
        "mia_idle.usdz", "mia_walk.usdz", "mia_sit_chair_tea.usdz",
        "mia_sit_chair_tea_sip.usdz", "mia_sit_lounge_read.usdz", "mia_turn_radio.usdz",
        "mia_emote_sunrise_salutation.usdz", "mia_emote_look_around.usdz",
        "mia_emote_dance.usdz", "mia_emote_laugh.usdz", "mia_emote_shrug.usdz",
        "mia_emote_sad.usdz", "mia_emote_bow.usdz",
        "mia_idle_chin_rub.usdz", "mia_idle_dress_straighten.usdz",
        "mia_idle_look_around.usdz", "mia_idle_nail_check.usdz",
        "mia_idle_stretch.usdz", "mia_idle_yawn.usdz",
    ]

    static let apartmentSceneFiles = [
        "apartment_stage.usdz", "prop_scifi_table.usdz", "prop_scifi_chair.usdz",
        "prop_scifi_lounge.usdz", "prop_scifi_side_table.usdz", "prop_boombox.usdz",
        "prop_scifi_carafe.usdz", "prop_scifi_mug.usdz", "prop_tablet.usdz",
    ]
}

extension GardenLighting {
    /// Cozy indoor synthwave lighting. Time of day and Even Light still move
    /// the fill, but the apartment never goes pitch black or washed out.
    static func indoorSample(from outdoor: Sample, evenLight: Bool) -> Sample {
        var sample = outdoor
        if evenLight {
            sample.sunColor = RGB(r: 0.78, g: 0.86, b: 1.0)
            sample.sunIntensity = 420
            sample.ambientColor = RGB(r: 0.72, g: 0.70, b: 0.82)
            sample.ambientIntensity = 380
            sample.sky = RGB(r: 0.18, g: 0.16, b: 0.28)
            sample.exposureOffset = 0
        } else {
            let night = outdoor.period == .night
            sample.sunColor = RGB(r: 0.42, g: 0.78, b: 0.92)
            sample.sunIntensity = night ? 180 : max(260, outdoor.sunIntensity * 0.38)
            sample.ambientColor = RGB(r: 0.46, g: 0.34, b: 0.58)
            sample.ambientIntensity = night ? 160 : max(220, outdoor.ambientIntensity * 0.55)
            sample.sky = night
                ? RGB(r: 0.08, g: 0.07, b: 0.16)
                : RGB(r: 0.16, g: 0.14, b: 0.26)
            sample.exposureOffset = night ? -0.18 : 0
        }
        sample.lantern = false
        sample.lanternIntensity = 0
        sample.lanternEmission = 0
        sample.lampIntensity = 0
        sample.fireflyOpacity = 0
        sample.environmentIntensity = evenLight ? 0.55 : 0.28
        sample.radioGlowAllowed = true
        return sample
    }
}
