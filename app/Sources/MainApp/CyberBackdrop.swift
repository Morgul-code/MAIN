import SwiftUI

/// A quiet circuit-etching motif at the room edges. Slow, low-frequency
/// motion never changes the geometry or contrast of the message bubbles.
struct CyberBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                artwork(phase: 0.35)
            } else {
                TimelineView(.periodic(from: .now, by: 0.15)) { context in
                    let fraction = context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 26) / 26
                    artwork(phase: fraction)
                }
            }
        }
        .background {
            RadialGradient(colors: [Color.indigo.opacity(0.13), Theme.background],
                           center: .top, startRadius: 5, endRadius: 620)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func artwork(phase: Double) -> some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            guard w > 80, h > 80 else { return }
            let span = min(110.0, w * 0.21), rise = min(96.0, h * 0.19)
            func trace(_ points: [CGPoint], opacity: Double) {
                guard let first = points.first else { return }
                var path = Path()
                path.move(to: first)
                for point in points.dropFirst() { path.addLine(to: point) }
                context.stroke(path, with: .color(Theme.accent.opacity(opacity)),
                               style: StrokeStyle(lineWidth: 0.75, lineCap: .round, lineJoin: .round))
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
            context.fill(Path(ellipseIn: dot), with: .color(Theme.signal.opacity(opacity)))
        }
    }
}
