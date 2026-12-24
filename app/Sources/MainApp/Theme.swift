import SwiftUI

enum Theme {
    static let background = Color(red: 0.058, green: 0.066, blue: 0.079)
    static let panel = Color(red: 0.102, green: 0.114, blue: 0.133)
    static let accent = Color(red: 0.51, green: 0.92, blue: 0.79)
    static let secondary = Color(red: 0.66, green: 0.70, blue: 0.74)
    static let stroke = Color.white.opacity(0.10)
    static let warning = Color(red: 1.0, green: 0.72, blue: 0.49)
}

struct Mark: View {
    var body: some View {
        Canvas { context, size in
            let unit = min(size.width, size.height) / 100
            for (i, opacity) in [0.26, 0.52, 1.0].enumerated() {
                let y = CGFloat(2 - i) * 11
                var path = Path()
                for (n, p) in [(7, 62), (28, 17), (50, 49), (72, 17), (93, 62)].enumerated() {
                    let point = CGPoint(x: CGFloat(p.0) * unit, y: (CGFloat(p.1) + y) * unit)
                    if n == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .color(Theme.accent.opacity(opacity)),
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
            .background(highlighted ? Theme.accent : Color.white.opacity(0.065), in: Circle())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Circle())
    }
}
