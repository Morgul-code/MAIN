import SwiftUI

/// A quiet circuit-etching motif at the room edges. Slow, low-frequency
/// motion never changes the geometry or contrast of the message bubbles.
struct CyberBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if !ThemePreferences.shared.decoration {
                Theme.background
            } else if reduceMotion || !ThemePreferences.shared.animate {
                artwork(phase: 0.35)
            } else {
                TimelineView(.periodic(from: .now, by: 0.20)) { context in
                    let fraction = context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 26) / 26
                    artwork(phase: fraction)
                }
            }
        }
        .background {
            if ThemePreferences.shared.decoration {
                RadialGradient(colors: [Theme.accent.opacity(0.055), Theme.background],
                               center: .topTrailing, startRadius: 0, endRadius: 580)
            } else { Theme.background }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func artwork(phase: Double) -> some View {
        let accent = Theme.accent
        let signal = Theme.signal
        return Canvas { context, size in
            let w = size.width, h = size.height
            guard w > 80, h > 80 else { return }
            let span = min(110.0, w * 0.21), rise = min(96.0, h * 0.19)
            func trace(_ points: [CGPoint], opacity: Double) {
                guard let first = points.first else { return }
                var path = Path()
                path.move(to: first)
                for point in points.dropFirst() { path.addLine(to: point) }
                context.stroke(path, with: .color(accent.opacity(opacity)),
                               style: StrokeStyle(lineWidth: 0.75, lineCap: .round, lineJoin: .round))
            }
            // Low contrast, edge-bound grid and status arcs.
            let step: CGFloat = 24
            var grid = Path()
            let gridWidth = min(7 * step, w * 0.25), gridHeight = min(6 * step, h * 0.26)
            for x in stride(from: w - gridWidth, through: w, by: step) {
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: gridHeight))
            }
            for y in stride(from: CGFloat(0), through: gridHeight, by: step) {
                grid.move(to: CGPoint(x: w - gridWidth, y: y))
                grid.addLine(to: CGPoint(x: w, y: y))
            }
            context.stroke(grid, with: .color(accent.opacity(0.035)), lineWidth: 0.5)
            let radius = min(42.0, gridWidth / 3)
            let center = CGPoint(x: w - 24, y: 24)
            for index in 0..<2 {
                var arc = Path()
                arc.addArc(center: center, radius: max(1, radius - CGFloat(index * 7)),
                           startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
                context.stroke(arc, with: .color(accent.opacity(index == 0 ? 0.12 : 0.05)), lineWidth: 0.8)
            }
            // Only the perimeter, leaving the central reading area clean.
            trace([CGPoint(x: w - span, y: 1), CGPoint(x: w - 25, y: 1),
                   CGPoint(x: w - 10, y: 17), CGPoint(x: w - 10, y: rise)], opacity: 0.16)
            trace([CGPoint(x: w - span * 0.7, y: 9), CGPoint(x: w - 30, y: 9),
                   CGPoint(x: w - 19, y: 21), CGPoint(x: w - 19, y: rise * 0.62)], opacity: 0.075)
            trace([CGPoint(x: 10, y: h - rise), CGPoint(x: 10, y: h - 17),
                   CGPoint(x: 25, y: h - 1), CGPoint(x: span, y: h - 1)], opacity: 0.13)
            trace([CGPoint(x: 19, y: h - rise * 0.6), CGPoint(x: 19, y: h - 21),
                   CGPoint(x: 30, y: h - 9), CGPoint(x: span * 0.7, y: h - 9)], opacity: 0.07)
            // A barely visible signal glides along the right edge, fades at the ends.
            let p = CGFloat(phase)
            let y = 18 + max(0, rise - 18) * p
            let opacity = 0.12 + 0.13 * sin(Double.pi * phase)
            let dot = CGRect(x: w - 11.5, y: y - 1.5, width: 3, height: 3)
            context.fill(Path(ellipseIn: dot), with: .color(signal.opacity(opacity)))
        }
    }
}
