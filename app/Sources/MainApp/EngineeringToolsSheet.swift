import SwiftUI
import MainCore

/// Use explicit, naturally sized buttons rather than the macOS TabView
/// selector, which can collapse its labels to "Л…" and "С…" even in a wide
/// sheet. At smaller widths these labels wrap in a vertical button group.
@MainActor struct EngineeringToolsSheet: View {
    enum Section: String, CaseIterable {
        case overview
        case simulation

        var title: String {
            switch self {
            case .overview: "Локальный обзор"
            case .simulation: "Симуляция поручений"
            }
        }

        var icon: String {
            switch self {
            case .overview: "folder"
            case .simulation: "hammer"
            }
        }
    }

    let main: Client
    let close: () -> Void
    @State private var section: Section

    init(main: Client, initialSection: Section = .overview, close: @escaping () -> Void) {
        self.main = main
        self.close = close
        _section = State(initialValue: initialSection)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("Инженерные инструменты")
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button("Готово", action: close)
                    .keyboardShortcut(.cancelAction)
                    .fixedSize()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)

            if let space = main.workspace, !main.confidential, !main.inLab, !space.networked {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Section.allCases, id: \.self) { item in
                            sectionButton(item).fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Section.allCases, id: \.self) { item in
                            sectionButton(item, expand: true)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Раздел инженерных инструментов")
                Divider()

                // Mount only the selected destination. The inspector's
                // onDisappear revokes its temporary real-file scope.
                switch section {
                case .overview:
                    EngineeringReadInspectorView(space: space, confidential: main.confidential,
                        reviewer: main.engineeringReviewer, selectedModel: { main.local.model })
                case .simulation:
                    EngineeringDashboardView(space: space, confidential: main.confidential)
                }
            } else {
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
    }

    private func sectionButton(_ item: Section, expand: Bool = false) -> some View {
        let selected = section == item
        return Button {
            section = item
        } label: {
            HStack(spacing: 7) {
                Image(systemName: item.icon)
                    .accessibilityHidden(true)
                Text(item.title)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(selected ? Theme.accent : Theme.secondary)
            .frame(maxWidth: expand ? .infinity : nil, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(selected ? Theme.accent.opacity(0.13) : Theme.panel)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(selected ? Theme.accent.opacity(0.55) : Theme.stroke)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("engineering-tools-" + item.rawValue)
    }
}
