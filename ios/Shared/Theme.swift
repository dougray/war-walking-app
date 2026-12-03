import SwiftUI

/// "Night Radar": WarWalker's look, shared by the iPhone app, the watch and the
/// Mac stand-in scanner (and mirrored by the Android app's theme). Every colour
/// lives here; views use these tokens rather than system colours.
public enum Theme {
    // Backgrounds
    public static let bgTop = Color(hex: 0x070B14)
    public static let bgBottom = Color(hex: 0x0B1424)
    public static let surface = Color(hex: 0x111A2E)
    public static let surfaceRaised = Color(hex: 0x16213A)
    public static let stroke = Color(hex: 0x1F2B45)

    // Accents
    public static let green = Color(hex: 0x3DFFA2)
    public static let cyan = Color(hex: 0x36D6FF)
    public static let danger = Color(hex: 0xFF4D6D)
    public static let dangerEnd = Color(hex: 0xFF8A5B)
    public static let gold = Color(hex: 0xFFD84D)
    public static let amber = Color(hex: 0xFFB547)

    // Text
    public static let text = Color(hex: 0xEAF2FF)
    public static let textSecondary = Color(hex: 0x8A9BB8)

    // Bands
    public static let band24 = Color(hex: 0x4DA3FF)
    public static let band5 = Color(hex: 0x2EE6C9)
    public static let band6 = Color(hex: 0xB57BFF)
    public static let bandBLE = Color(hex: 0xFF9F43)

    // Map layers
    public static let mapScanned = Color(hex: 0x3DFFA2)
    public static let mapFresh = Color(hex: 0xFF4D6D)
    public static let mapRoute = Color(hex: 0xFFC94D)

    public static let cornerRadius: CGFloat = 18

    public static var background: LinearGradient {
        LinearGradient(colors: [bgTop, bgBottom], startPoint: .top, endPoint: .bottom)
    }

    public static var primaryGradient: LinearGradient {
        LinearGradient(colors: [green, cyan], startPoint: .leading, endPoint: .trailing)
    }

    public static var dangerGradient: LinearGradient {
        LinearGradient(colors: [danger, dangerEnd], startPoint: .leading, endPoint: .trailing)
    }

    /// Big numbers: SF Rounded, heavy, fixed-width digits.
    public static func number(_ style: Font.TextStyle, weight: Font.Weight = .heavy) -> Font {
        .system(style, design: .rounded).weight(weight).monospacedDigit()
    }
}

public extension Color {
    /// 0xRRGGBB
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

public extension RadioBand {
    var tint: Color {
        switch self {
        case .ghz24: return Theme.band24
        case .ghz5: return Theme.band5
        case .ghz6: return Theme.band6
        case .ble: return Theme.bandBLE
        }
    }

    var symbol: String { self == .ble ? "dot.radiowaves.left.and.right" : "wifi" }

    /// Short chip text: "2.4", "5", "6", "BLE".
    var shortLabel: String { self == .ble ? "BLE" : rawValue }
}

/// Section header in the small-caps style: uppercase, tracked, secondary colour.
public struct SectionLabel: View {
    let text: String
    var color: Color = Theme.textSecondary
    public init(_ text: String, color: Color = Theme.textSecondary) { self.text = text; self.color = color }
    public var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.bold))
            .tracking(1.4)
            .foregroundStyle(color)
            .accessibilityAddTraits(.isHeader)
    }
}
