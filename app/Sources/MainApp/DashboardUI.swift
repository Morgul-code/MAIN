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
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 14).fill(
                    LinearGradient(colors: [emphasized ? tint.opacity(0.12) : Theme.panel,
                                            Theme.panel.opacity(0.78)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(emphasized ? tint.opacity(0.40) : Theme.stroke)
            }
    }
}

struct DashboardTitle: View {
    let title: String
    let subtitle: String
    let icon: String
    var tint: Color = Theme.accent

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 18, weight: .medium))
                    .foregroundStyle(tint).accessibilityHidden(true)
                Text(title).font(.system(size: 28, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            Text(subtitle).font(.callout).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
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
            HStack(alignment: .top, spacing: 6) {
                Text(title).font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: icon).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(tint).accessibilityHidden(true)
            }
            Text(value).font(.system(size: 29, weight: .semibold))
                .monospacedDigit().foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.65)
            if let footnote {
                Text(footnote).foregroundStyle(Theme.secondary).font(.caption2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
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
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: icon).font(.system(size: 20, weight: .medium))
                .foregroundStyle(Theme.accent).frame(width: 32, height: 32)
                .background(Theme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(subtitle).font(.callout).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .combine)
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
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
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

/// One measure for narrative pages: keep controls and readable text out of
/// excessively wide lines without assuming a fixed window or split pane.
extension View {
    func workspacePage(maxWidth: CGFloat = 840) -> some View {
        self.frame(maxWidth: maxWidth, alignment: .leading)
            .padding(.horizontal, 22).padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .top)
    }
}

/// Keep primary action at its natural width. Narrow panes stack it under
/// the page title rather than stretching an oversized call-to-action.
struct WorkspaceHeading: View {
    let title: String
    let subtitle: String
    let icon: String
    var tint: Color = Theme.accent
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                DashboardTitle(title: title, subtitle: subtitle, icon: icon, tint: tint)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                create
            }
            VStack(alignment: .leading, spacing: 12) {
                DashboardTitle(title: title, subtitle: subtitle, icon: icon, tint: tint)
                create
            }
        }
    }

    private var create: some View {
        Button(action: action) {
            Label(actionTitle, systemImage: "plus").fixedSize()
        }.buttonStyle(PlanActionStyle(primary: true))
    }
}

/// Preserves a real Button (keyboard and accessibility) with a generous
/// hit region; offloading hover here avoids nesting tap gestures.
struct WorkspaceRowButtonStyle: ButtonStyle {
    var selected = false
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let active = hovered && enabled
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(Theme.accent.opacity(configuration.isPressed && enabled ? 0.22 :
                        selected ? (active ? 0.18 : 0.13) : active ? 0.10 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(selected || active ? Theme.accent.opacity(selected ? 0.42 : 0.25) : .clear)
            }
            .onHover { hovered = $0 }
            .opacity(enabled ? 1 : 0.49)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: configuration.isPressed)
    }
}
