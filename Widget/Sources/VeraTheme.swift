import AppKit
import SwiftUI

/// User-selectable theme mode. Persisted in UserDefaults.
enum VeraThemeMode: String, CaseIterable, Identifiable, Sendable {
    case auto
    case garden
    case futureY2K
    case robot
    case gigachad

    static let defaultsKey = "veraCity.theme.mode"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto (Match Character)"
        case .garden: return "Garden"
        case .futureY2K: return "Future Y2K"
        case .robot: return "Robot"
        case .gigachad: return "Gigachad"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .garden: return "Garden"
        case .futureY2K: return "Future Y2K"
        case .robot: return "Robot"
        case .gigachad: return "Gigachad"
        }
    }

    static func restore(defaults: UserDefaults = .standard) -> VeraThemeMode {
        VeraThemeMode(rawValue: defaults.string(forKey: defaultsKey) ?? "") ?? .auto
    }

    func persist(defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// Resolved concrete theme driving all SwiftUI and AppKit chrome in VeraCity.app.
enum VeraThemeID: String, CaseIterable, Identifiable, Sendable {
    case garden
    case futureY2K
    case robot
    case gigachad

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .garden: return "Garden"
        case .futureY2K: return "Future / Y2K"
        case .robot: return "Robot"
        case .gigachad: return "Gigachad"
        }
    }

    var subtitle: String {
        switch self {
        case .garden: return "Warm ivory botanical glass"
        case .futureY2K: return "Chrome glass, cyan & lilac"
        case .robot: return "Gunmetal HUD & safety gold"
        case .gigachad: return "Obsidian & brushed bronze"
        }
    }

    static func resolve(mode: VeraThemeMode, character: GardenRoster.Character, activeSlot: String? = nil) -> VeraThemeID {
        switch mode {
        case .garden: return .garden
        case .futureY2K: return .futureY2K
        case .robot: return .robot
        case .gigachad: return .gigachad
        case .auto:
            if let slot = activeSlot?.lowercased() {
                if slot == "pip" { return .robot }
                if slot == "mike" { return .gigachad }
            }
            switch character {
            case .vera: return .garden
            case .mia: return .futureY2K
            case .pip: return .robot
            case .mike: return .gigachad
            }
        }
    }
}

/// Centralized palette and geometry tokens for all 4 VeraCity themes.
struct VeraThemePalette: Sendable {
    let id: VeraThemeID
    let isDark: Bool

    // Surfaces
    let panelBackground: Color
    let panelBackgroundSecondary: Color
    let cardBackground: Color
    let cardElevated: Color
    let inputBackground: Color
    let bubbleUser: Color
    let bubbleAssistant: Color
    let bubbleSystem: Color

    // Borders & chrome
    let border: Color
    let borderStrong: Color
    let innerHairline: Color

    // Accents
    let accent: Color
    let accentSecondary: Color
    let accentText: Color
    let glow: Color

    // Typography colors
    let textPrimary: Color
    let textSecondary: Color
    let textMuted: Color

    // LED status pips
    let ledGreen: Color
    let ledAmber: Color
    let ledRed: Color

    // Geometry & type style
    let cardRadius: CGFloat
    let pillRadius: CGFloat
    let bubbleRadius: CGFloat
    let borderWidth: CGFloat
    let headerTracking: CGFloat
    let uppercaseHeaders: Bool
    let usesMonospaceHeaders: Bool
    let usesSerifTitle: Bool
    let usesHUDCorners: Bool
    let usesChromeBevel: Bool

    var colorScheme: ColorScheme { isDark ? .dark : .light }

    var nsAppearance: NSAppearance? {
        NSAppearance(named: isDark ? .darkAqua : .aqua)
    }

    func titleFont(_ size: CGFloat = 18) -> Font {
        if usesSerifTitle {
            return .system(size: size, weight: .semibold, design: .serif)
        }
        if usesMonospaceHeaders {
            return .system(size: size - 1, weight: .bold, design: .monospaced)
        }
        return .system(size: size, weight: .semibold, design: .rounded)
    }

    func sectionFont(_ size: CGFloat = 10.5) -> Font {
        if usesMonospaceHeaders {
            return .system(size: size, weight: .bold, design: .monospaced)
        }
        if usesSerifTitle && uppercaseHeaders {
            return .system(size: size + 0.5, weight: .bold, design: .serif)
        }
        return .system(size: size, weight: .semibold, design: .default)
    }

    func bodyFont(_ size: CGFloat = 12.5, weight: Font.Weight = .regular) -> Font {
        switch id {
        case .garden:
            return .system(size: size, weight: weight, design: .rounded)
        case .futureY2K:
            return .system(size: size, weight: weight, design: .default)
        case .robot:
            return .system(size: size, weight: weight, design: .default)
        case .gigachad:
            return .system(size: size, weight: weight, design: .default)
        }
    }

    func monoFont(_ size: CGFloat = 11) -> Font {
        .system(size: size, weight: .medium, design: .monospaced)
    }

    static func palette(for id: VeraThemeID) -> VeraThemePalette {
        switch id {
        case .garden:
            return VeraThemePalette(
                id: .garden,
                isDark: false,
                panelBackground: Color(hex: 0xFAF6EE),
                panelBackgroundSecondary: Color(hex: 0xF3ECE0),
                cardBackground: Color(hex: 0xFFFFFF, opacity: 0.78),
                cardElevated: Color(hex: 0xF5EFE2),
                inputBackground: Color(hex: 0xFFFDF8),
                bubbleUser: Color(hex: 0x6E8A63, opacity: 0.16),
                bubbleAssistant: Color(hex: 0xFFFFFF, opacity: 0.88),
                bubbleSystem: Color(hex: 0xEAE1D1, opacity: 0.75),
                border: Color(hex: 0xD8CDB8),
                borderStrong: Color(hex: 0xC7B89A),
                innerHairline: Color(hex: 0xFFFFFF, opacity: 0.65),
                accent: Color(hex: 0x6E8A63),
                accentSecondary: Color(hex: 0x7A946E),
                accentText: Color(hex: 0xFAF6EE),
                glow: Color(hex: 0x6E8A63, opacity: 0.18),
                textPrimary: Color(hex: 0x2E2A24),
                textSecondary: Color(hex: 0x6B655B),
                textMuted: Color(hex: 0x8F877B),
                ledGreen: Color(hex: 0x5E8B52),
                ledAmber: Color(hex: 0xC98A3A),
                ledRed: Color(hex: 0xB8544B),
                cardRadius: 15,
                pillRadius: 12,
                bubbleRadius: 16,
                borderWidth: 1,
                headerTracking: 1.0,
                uppercaseHeaders: true,
                usesMonospaceHeaders: false,
                usesSerifTitle: true,
                usesHUDCorners: false,
                usesChromeBevel: false
            )

        case .futureY2K:
            return VeraThemePalette(
                id: .futureY2K,
                isDark: true,
                panelBackground: Color(hex: 0x0E131F),
                panelBackgroundSecondary: Color(hex: 0x131A2B),
                cardBackground: Color(hex: 0x151D2E, opacity: 0.88),
                cardElevated: Color(hex: 0x1B263B, opacity: 0.92),
                inputBackground: Color(hex: 0x0B101B),
                bubbleUser: Color(hex: 0x38BDF8, opacity: 0.18),
                bubbleAssistant: Color(hex: 0x172136, opacity: 0.92),
                bubbleSystem: Color(hex: 0x1E2942, opacity: 0.7),
                border: Color(hex: 0x3A4C68),
                borderStrong: Color(hex: 0x5A7499),
                innerHairline: Color(hex: 0x93C5FD, opacity: 0.16),
                accent: Color(hex: 0x38BDF8),
                accentSecondary: Color(hex: 0xA855F7),
                accentText: Color(hex: 0x06101B),
                glow: Color(hex: 0x4CE0FF, opacity: 0.30),
                textPrimary: Color(hex: 0xECF7FF),
                textSecondary: Color(hex: 0x9AB2CE),
                textMuted: Color(hex: 0x6B82A1),
                ledGreen: Color(hex: 0x34D399),
                ledAmber: Color(hex: 0xFBBF24),
                ledRed: Color(hex: 0xF87171),
                cardRadius: 12,
                pillRadius: 10,
                bubbleRadius: 12,
                borderWidth: 1,
                headerTracking: 1.5,
                uppercaseHeaders: true,
                usesMonospaceHeaders: false,
                usesSerifTitle: false,
                usesHUDCorners: false,
                usesChromeBevel: true
            )

        case .robot:
            return VeraThemePalette(
                id: .robot,
                isDark: true,
                panelBackground: Color(hex: 0x121417),
                panelBackgroundSecondary: Color(hex: 0x171A1F),
                cardBackground: Color(hex: 0x1B1E23),
                cardElevated: Color(hex: 0x22262C),
                inputBackground: Color(hex: 0x0E1013),
                bubbleUser: Color(hex: 0xE5A924, opacity: 0.17),
                bubbleAssistant: Color(hex: 0x1B1E23),
                bubbleSystem: Color(hex: 0x23272E, opacity: 0.85),
                border: Color(hex: 0x323740),
                borderStrong: Color(hex: 0xE5A924, opacity: 0.72),
                innerHairline: Color(hex: 0xF5B82E, opacity: 0.14),
                accent: Color(hex: 0xE5A924),
                accentSecondary: Color(hex: 0xF5B82E),
                accentText: Color(hex: 0x121417),
                glow: Color(hex: 0xF5B82E, opacity: 0.25),
                textPrimary: Color(hex: 0xE8ECF0),
                textSecondary: Color(hex: 0x9BA3AE),
                textMuted: Color(hex: 0x6D7580),
                ledGreen: Color(hex: 0x34D399),
                ledAmber: Color(hex: 0xF5B82E),
                ledRed: Color(hex: 0xEF4444),
                cardRadius: 5,
                pillRadius: 4,
                bubbleRadius: 5,
                borderWidth: 1,
                headerTracking: 1.8,
                uppercaseHeaders: true,
                usesMonospaceHeaders: true,
                usesSerifTitle: false,
                usesHUDCorners: true,
                usesChromeBevel: false
            )

        case .gigachad:
            return VeraThemePalette(
                id: .gigachad,
                isDark: true,
                panelBackground: Color(hex: 0x0B0B0D),
                panelBackgroundSecondary: Color(hex: 0x11100F),
                cardBackground: Color(hex: 0x141312),
                cardElevated: Color(hex: 0x1C1A18),
                inputBackground: Color(hex: 0x09090B),
                bubbleUser: Color(hex: 0xC59B5F, opacity: 0.18),
                bubbleAssistant: Color(hex: 0x151412),
                bubbleSystem: Color(hex: 0x1D1B18, opacity: 0.85),
                border: Color(hex: 0x332A1F),
                borderStrong: Color(hex: 0xC59B5F),
                innerHairline: Color(hex: 0xC59B5F, opacity: 0.18),
                accent: Color(hex: 0xC59B5F),
                accentSecondary: Color(hex: 0xB88A4C),
                accentText: Color(hex: 0x0B0B0D),
                glow: Color(hex: 0xC59B5F, opacity: 0.22),
                textPrimary: Color(hex: 0xF2EDE4),
                textSecondary: Color(hex: 0xA89F91),
                textMuted: Color(hex: 0x736B60),
                ledGreen: Color(hex: 0x6BBF7A),
                ledAmber: Color(hex: 0xC59B5F),
                ledRed: Color(hex: 0xC75B5B),
                cardRadius: 5,
                pillRadius: 4,
                bubbleRadius: 5,
                borderWidth: 1,
                headerTracking: 1.9,
                uppercaseHeaders: true,
                usesMonospaceHeaders: false,
                usesSerifTitle: true,
                usesHUDCorners: false,
                usesChromeBevel: false
            )
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

// MARK: - Shared Themed Primitives

enum VeraLEDStatus {
    case connected
    case warning
    case offline
    case accent
}

struct VeraLEDPip: View {
    let status: VeraLEDStatus
    let palette: VeraThemePalette
    var size: CGFloat = 7

    private var dotColor: Color {
        switch status {
        case .connected: return palette.ledGreen
        case .warning: return palette.ledAmber
        case .offline: return palette.textMuted.opacity(0.6)
        case .accent: return palette.accent
        }
    }

    var body: some View {
        Circle()
            .fill(dotColor)
            .frame(width: size, height: size)
            .shadow(color: status == .offline ? .clear : dotColor.opacity(0.75), radius: 3)
    }
}

struct VeraSectionHeader: View {
    let title: String
    let palette: VeraThemePalette
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            if palette.usesHUDCorners {
                Rectangle()
                    .fill(palette.accent)
                    .frame(width: 3, height: 10)
            }
            Text(palette.uppercaseHeaders ? title.uppercased() : title)
                .font(palette.sectionFont())
                .tracking(palette.headerTracking)
                .foregroundStyle(palette.textSecondary)
            Spacer(minLength: 4)
            if let trailing, !trailing.isEmpty {
                Text(trailing)
                    .font(palette.monoFont(10))
                    .foregroundStyle(palette.textMuted)
            }
        }
    }
}

struct VeraCardModifier: ViewModifier {
    let palette: VeraThemePalette
    var highlighted: Bool = false
    var padding: CGFloat = 10

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                    .fill(highlighted ? palette.cardElevated : palette.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                    .strokeBorder(
                        highlighted ? palette.borderStrong : palette.border,
                        lineWidth: palette.borderWidth
                    )
            )
            .overlay(
                Group {
                    if palette.usesChromeBevel || palette.usesHUDCorners {
                        RoundedRectangle(cornerRadius: max(1, palette.cardRadius - 1), style: .continuous)
                            .strokeBorder(palette.innerHairline, lineWidth: 0.5)
                            .padding(1)
                    }
                }
            )
    }
}

extension View {
    func veraCard(_ palette: VeraThemePalette, highlighted: Bool = false, padding: CGFloat = 10) -> some View {
        modifier(VeraCardModifier(palette: palette, highlighted: highlighted, padding: padding))
    }
}

struct VeraToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    let palette: VeraThemePalette
    var useSecondaryAccent: Bool = false

    private var trackColor: Color {
        isOn ? (useSecondaryAccent ? palette.accentSecondary : palette.accent) : palette.border.opacity(0.65)
    }

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                isOn.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(palette.bodyFont(12, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(palette.bodyFont(10.5))
                            .foregroundStyle(palette.textMuted)
                    }
                }
                Spacer(minLength: 8)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    RoundedRectangle(cornerRadius: palette.usesHUDCorners ? 3 : 10, style: .continuous)
                        .fill(trackColor)
                        .frame(width: 34, height: 18)
                        .overlay(
                            RoundedRectangle(cornerRadius: palette.usesHUDCorners ? 3 : 10, style: .continuous)
                                .strokeBorder(isOn ? trackColor.opacity(0.9) : palette.borderStrong.opacity(0.4), lineWidth: 0.8)
                        )
                    RoundedRectangle(cornerRadius: palette.usesHUDCorners ? 2 : 7, style: .continuous)
                        .fill(isOn ? palette.accentText : palette.textPrimary.opacity(0.85))
                        .frame(width: 14, height: 14)
                        .padding(2)
                }
                .shadow(color: isOn ? palette.glow : .clear, radius: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct VeraPillButton: View {
    let title: String
    var icon: String? = nil
    var active: Bool = false
    var disabled: Bool = false
    var badge: String? = nil
    let palette: VeraThemePalette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(palette.bodyFont(11.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                if let badge {
                    Text(badge)
                        .font(palette.monoFont(9))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(active ? palette.accentText.opacity(0.18) : palette.border.opacity(0.5))
                        )
                }
            }
            .foregroundStyle(active ? palette.accentText : (disabled ? palette.textMuted : palette.textPrimary))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                    .fill(active ? palette.accent : palette.cardElevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: palette.pillRadius, style: .continuous)
                    .strokeBorder(active ? palette.accent : palette.border, lineWidth: palette.borderWidth)
            )
            .shadow(color: active ? palette.glow : .clear, radius: 6)
            .opacity(disabled ? 0.6 : 1.0)
        }
        .buttonStyle(.plain)
    }
}
