import Foundation

/// Pure design values, independent of SwiftUI and profile data.
/// RGBs are sRGB; control is a darker surface under ordinary light text.
enum ThemePalette: String, CaseIterable, Identifiable, Sendable {
    case cyan, violet, crimson, matrix
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cyan: "Cyan / Deep Slate"
        case .violet: "Magenta / Violet"
        case .crimson: "Crimson / Obsidian"
        case .matrix: "Matrix / Onyx"
        }
    }

    struct Colors: Equatable, Sendable {
        let background, rail, panel, stroke, accent, signal, control, secondary, warning: UInt32
    }

    var colors: Colors {
        switch self {
        case .cyan:
            .init(background: 0x090D16, rail: 0x0C1422, panel: 0x111827, stroke: 0x1E293B,
                  accent: 0x38BDF8, signal: 0x00F0FF, control: 0x075985, secondary: 0xA8B6CA, warning: 0xFBBF72)
        case .violet:
            .init(background: 0x0B0719, rail: 0x100A25, panel: 0x150E2E, stroke: 0x2E1D59,
                  accent: 0xC286FF, signal: 0xFF66BC, control: 0x6B21A8, secondary: 0xB5A9D2, warning: 0xFBBF72)
        case .crimson:
            .init(background: 0x0A0A0C, rail: 0x101014, panel: 0x141417, stroke: 0x27272A,
                  accent: 0xFF637D, signal: 0xFF637D, control: 0x9F1239, secondary: 0xB8B8BF, warning: 0xFBBF24)
        case .matrix:
            .init(background: 0x060D09, rail: 0x091710, panel: 0x0D1912, stroke: 0x1A3324,
                  accent: 0x6EE7B7, signal: 0x00FF66, control: 0x11613D, secondary: 0xA3CEB3, warning: 0xFBBF72)
        }
    }

    static let success: UInt32 = 0x86EFAC

    static func resolve(_ raw: String?) -> Self {
        raw.flatMap(Self.init(rawValue:)) ?? .cyan
    }

    static func contrast(_ first: UInt32, _ second: UInt32) -> Double {
        func luminance(_ rgb: UInt32) -> Double {
            func component(_ shift: UInt32) -> Double {
                let v = Double((rgb >> shift) & 0xFF) / 255
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * component(16) + 0.7152 * component(8) + 0.0722 * component(0)
        }
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
