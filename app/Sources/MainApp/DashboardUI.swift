import SwiftUI

/// Shared presentation for the read-only module summaries and editing cards.
/// Width is determined by the containing pane, not by the full window.
struct DashboardCard<Content: View>: View {
    var tint: Color = Theme.accent
    var emphasized = false
    let content: () -> Content

    init(tint: Color = Theme.accent, emphasized: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.tint = tint
        self.emphasized = emphasized
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content() }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Theme.panel)
                    .overlay(alignment: .top) {
                        RoundedRectangle(cornerRadius: 16).fill(
                            LinearGradient(colors: [tint.opacity(emphasized ? 0.14 : 0.045), .clear],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(emphasized ? tint.opacity(0.35) : Theme.stroke)
            }
    }
}

struct DashboardTitle: View {
    let title: String
    let subtitle: String
    let icon: String
    var tint: Color = Theme.accent

    var body: some View {
        HStack(alignment: .center, spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.bold())
                Text(subtitle).font(.callout).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DashboardMetric: View {
    let title: String
    let value: String
    let icon: String
    var tint: Color = Theme.accent
    var footnote: String? = nil

    var body: some View {
        DashboardCard(tint: tint) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(value).font(.system(size: 26, weight: .bold, design: .rounded))
                .monospacedDigit().foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.65)
            Text(title).font(.caption.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            if let footnote {
                Text(footnote).foregroundStyle(Theme.secondary).font(.caption2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct DashboardTag: View {
    let title: String
    var icon: String? = nil
    var tint: Color = Theme.accent

    var body: some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon).accessibilityHidden(true) }
            Text(title).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}

struct DashboardEmpty: View {
    let title: String
    let subtitle: String
    let icon: String

    var body: some View {
        DashboardCard {
            Image(systemName: icon).font(.system(size: 26)).foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Text(subtitle).font(.callout).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct DashboardBar: View {
    let fraction: Double
    var tint: Color = Theme.accent
    var height: CGFloat = 7

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.background.opacity(0.8))
                Capsule().fill(tint).frame(width: geo.size.width * CGFloat(min(1, max(0, fraction))))
            }
        }.frame(height: height).accessibilityHidden(true)
    }
}

struct DashboardSection: View {
    let title: String
    let count: Int?

    init(_ title: String, count: Int? = nil) {
        self.title = title
        self.count = count
    }

    var body: some View {
        HStack {
            Text(title).font(.headline)
            Spacer(minLength: 0)
            if let count {
                Text(String(count)).font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(Theme.secondary)
            }
        }
    }
}

// Keep the entire header (including blank space, counts and card padding)
// a real accessible button; expanded controls are outside its hit target.
struct FullWidthDisclosureStyle: DisclosureGroupStyle {
    var cardColor: Color? = nil
    var cardPadding: CGFloat = 12
    var cornerRadius: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 13)
                        .accessibilityHidden(true)
                    configuration.label
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, cardColor == nil ? 3 : cardPadding)
                .padding(.vertical, cardColor == nil ? 5 : cardPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(DisclosureHeaderButtonStyle())
            .accessibilityValue(configuration.isExpanded ? "Развёрнуто" : "Свёрнуто")
            if configuration.isExpanded {
                configuration.content
                    .padding(.horizontal, cardColor == nil ? 0 : cardPadding)
                    .padding(.bottom, cardColor == nil ? 0 : cardPadding)
                    .disclosureGroupStyle(FullWidthDisclosureStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if let cardColor {
                RoundedRectangle(cornerRadius: cornerRadius).fill(cardColor)
            }
        }
    }
}

private struct DisclosureHeaderButtonStyle: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(Theme.accent.opacity(configuration.isPressed ? 0.15 : hovered ? 0.07 : 0))
            }
            .onHover { hovered = $0 }
    }
}
