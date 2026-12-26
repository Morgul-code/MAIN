import SwiftUI

enum Theme {
    static let background = Color(red: 0.051, green: 0.059, blue: 0.106)
    static let rail = Color(red: 0.082, green: 0.086, blue: 0.137)
    static let panel = Color(red: 0.123, green: 0.133, blue: 0.207)
    static let accent = Color(red: 0.74, green: 0.65, blue: 1)
    static let control = Color(red: 0.39, green: 0.28, blue: 0.76)
    static let signal = Color(red: 1, green: 0.86, blue: 0.33)
    static let secondary = Color(red: 0.73, green: 0.76, blue: 0.85)
    static let stroke = Color.white.opacity(0.13)
    static let warning = Color(red: 1, green: 0.71, blue: 0.48)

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
            .background(highlighted ? Theme.signal : Color.white.opacity(0.065), in: Circle())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Circle())
    }
}
