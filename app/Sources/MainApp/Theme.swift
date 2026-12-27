import SwiftUI

/// Palette reads are observed in SwiftUI bodies, without recreating chat state.
@MainActor enum Theme {
    private static var c: ThemePalette.Colors { ThemePreferences.shared.palette.colors }
    static var background: Color { color(c.background) }
    static var rail: Color { color(c.rail) }
    static var panel: Color { color(c.panel) }
    static var accent: Color { color(c.accent) }
    static var control: Color { color(c.control) }
    static var signal: Color { color(c.signal) }
    static var secondary: Color { color(c.secondary) }
    static var stroke: Color { color(c.stroke) }
    static var warning: Color { color(c.warning) }
    static var success: Color { color(ThemePalette.success) }

    static func color(_ rgb: UInt32) -> Color {
        .init(red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }
}

struct Mark: View {
    var body: some View {
        let accent = Theme.accent
        Canvas { context, size in
            let unit = min(size.width, size.height) / 100
            for (i, opacity) in [0.26, 0.52, 1.0].enumerated() {
                let y = CGFloat(2 - i) * 11
                var path = Path()
                for (n, p) in [(7, 62), (28, 17), (50, 49), (72, 17), (93, 62)].enumerated() {
                    let point = CGPoint(x: CGFloat(p.0) * unit, y: (CGFloat(p.1) + y) * unit)
                    if n == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(accent.opacity(opacity)),
                               style: StrokeStyle(lineWidth: 6 * unit, lineCap: .round, lineJoin: .round))
            }
        }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}

struct RoundButton: ButtonStyle {
    var highlighted = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .medium)).frame(width: 34, height: 34)
            .foregroundStyle(highlighted ? Theme.background : Color.white)
            .background(highlighted ? Theme.signal : Color.white.opacity(0.065), in: Circle())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Circle())
    }
}
