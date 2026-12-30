import Foundation

/// Runtime dress color presets. Classic Cream restores the bundled texture.
enum GardenWardrobe {
    static let defaultsKey = "veraCity.wardrobe.dress"

    enum Preset: String, CaseIterable, Sendable {
        case classicCream
        case sageGarden
        case dustyRose
        case midnightVelvet
        case terracottaLinen

        var menuTitle: String {
            switch self {
            case .classicCream: return "Classic Cream"
            case .sageGarden: return "Sage Garden"
            case .dustyRose: return "Dusty Rose"
            case .midnightVelvet: return "Midnight Velvet"
            case .terracottaLinen: return "Terracotta Linen"
            }
        }

        var textureFile: String? {
            switch self {
            case .classicCream: return nil
            case .sageGarden: return "vera_dress_sage.png"
            case .dustyRose: return "vera_dress_rose.png"
            case .midnightVelvet: return "vera_dress_midnight.png"
            case .terracottaLinen: return "vera_dress_terracotta.png"
            }
        }

        /// Fallback tint when a masked PNG is not bundled yet.
        var fallbackRGB: GardenLighting.RGB {
            switch self {
            case .classicCream: return GardenLighting.RGB(r: 0.93, g: 0.88, b: 0.78)
            case .sageGarden: return GardenLighting.RGB(r: 0.62, g: 0.72, b: 0.58)
            case .dustyRose: return GardenLighting.RGB(r: 0.78, g: 0.58, b: 0.60)
            case .midnightVelvet: return GardenLighting.RGB(r: 0.22, g: 0.20, b: 0.32)
            case .terracottaLinen: return GardenLighting.RGB(r: 0.72, g: 0.46, b: 0.34)
            }
        }
    }

    static let textureFiles = Preset.allCases.compactMap(\.textureFile)

    static func preset(raw: String?) -> Preset {
        Preset(rawValue: raw ?? "") ?? .classicCream
    }

    static func textureURL(file: String, root: URL) -> URL {
        root.appendingPathComponent("textures").appendingPathComponent(file)
    }
}
