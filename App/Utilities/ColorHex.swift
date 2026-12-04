import SwiftUI

/// Subtle accent colors selectable in Onboarding and Settings.
/// Used sparingly for small active dots, toggles, sliders, and focus indicators
/// across the matte dark-gray interface.
enum AppAccentColor: String, CaseIterable, Identifiable, Codable {
    case amber
    case ice
    case signal
    case cobalt
    case vermilion
    case bone

    var id: String { rawValue }

    var name: String {
        switch self {
        case .amber: return "Amber"
        case .ice: return "Ice"
        case .signal: return "Signal"
        case .cobalt: return "Cobalt"
        case .vermilion: return "Vermilion"
        case .bone: return "Bone"
        }
    }

    var hex: String {
        switch self {
        case .amber: return "#F5A524"
        case .ice: return "#67D4F1"
        case .signal: return "#84CC16"
        case .cobalt: return "#5B8CFF"
        case .vermilion: return "#F05438"
        case .bone: return "#E6E4DD"
        }
    }

    var color: Color { Color(hex: hex) }

    var onAccentForeground: Color {
        switch self {
        case .cobalt, .vermilion:
            return .white
        case .amber, .ice, .signal, .bone:
            return Color(hex: "#15171A")
        }
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (23, 24, 27)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: 1.0
        )
    }

    // Backend source brand colors
    static let gfnGreen = Color(hex: "#76B900")
    static let moonlightGrey = Color(hex: "#383C46")
    static let cellwarpTeal = Color(hex: "#3FB6C9")

    // Matte charcoal / dark-gray surfaces (soft tonal depth, zero stark black, zero glass)
    static let deckBlack = Color(hex: "#17181B")
    static let deckSurface = Color(hex: "#202227")
    static let deckElevated = Color(hex: "#2B2E35")
    static let deckRule = Color.white.opacity(0.06)

    // Soft off-white & muted slate inks
    static let matteInk = Color(hex: "#F1F2F5")
    static let matteMuted = Color(hex: "#9499A4")
}

/// Clean, approachable handheld typography (no aggressive all-caps stencils).
enum ConsoleType {
    static func display(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static func label(_ size: CGFloat = 11, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static func mono(_ size: CGFloat = 12, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// Soft pill controller keycap hint.
struct KeycapTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.matteInk.opacity(0.85))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.deckElevated, in: Capsule())
    }
}
