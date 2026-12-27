import SwiftUI
import Observation

/// Appearance is the only persistent data here, stored as three ordinary
/// defaults. No model, profile, credentials or conversations are accessed.
@MainActor @Observable final class ThemePreferences {
    private static let auditSuite = CommandLine.arguments.contains("--ux-audit")
        ? "main.visual.audit." + UUID().uuidString : nil
    static let shared = ThemePreferences(defaults: auditSuite.flatMap { UserDefaults(suiteName: $0) } ?? .standard)
    private let defaults: UserDefaults

    static func clearSyntheticAudit() {
        guard let auditSuite else { return }
        shared.defaults.removePersistentDomain(forName: auditSuite)
    }

    var palette: ThemePalette {
        didSet { defaults.set(palette.rawValue, forKey: "main.appearance.palette.v1") }
    }
    var decoration: Bool {
        didSet { defaults.set(decoration, forKey: "main.appearance.decoration.v1") }
    }
    var animate: Bool {
        didSet { defaults.set(animate, forKey: "main.appearance.motion.v1") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.palette = ThemePalette.resolve(defaults.string(forKey: "main.appearance.palette.v1"))
        self.decoration = defaults.object(forKey: "main.appearance.decoration.v1") as? Bool ?? true
        self.animate = defaults.object(forKey: "main.appearance.motion.v1") as? Bool ?? true
    }
}

struct AppearanceSettingsView: View {
    @Bindable private var appearance = ThemePreferences.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DashboardSection("Внешний вид")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 8)], spacing: 8) {
                ForEach(ThemePalette.allCases) { palette in
                    Button { appearance.palette = palette } label: { swatch(palette) }
                        .buttonStyle(WorkspaceRowButtonStyle(selected: appearance.palette == palette))
                        .accessibilityLabel(palette.title)
                        .accessibilityAddTraits(appearance.palette == palette ? .isSelected : [])
                }
            }
            Toggle("Декоративный фон", isOn: $appearance.decoration)
            Toggle("Плавная анимация фона", isOn: $appearance.animate)
                .disabled(!appearance.decoration)
            Text("При уменьшении движения в macOS рисунок остаётся неподвижным. Настройки оформления не влияют на чаты или подключения.")
                .font(.caption).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func swatch(_ palette: ThemePalette) -> some View {
        let c = palette.colors
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: "square.grid.2x2").foregroundStyle(Theme.color(c.accent))
                Spacer(minLength: 0)
                if appearance.palette == palette { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.color(c.signal)) }
            }
            HStack(alignment: .bottom, spacing: 4) {
                Rectangle().fill(Theme.color(c.rail)).frame(width: 20, height: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(Theme.color(c.accent)).frame(width: 24, height: 3)
                    Capsule().fill(Theme.color(c.secondary).opacity(0.7)).frame(height: 3)
                    RoundedRectangle(cornerRadius: 2).fill(Theme.color(c.panel)).frame(height: 17)
                }
                Circle().strokeBorder(Theme.color(c.signal), lineWidth: 1).frame(width: 20, height: 20)
            }
            Text(palette.title).font(.caption.weight(.semibold))
                .foregroundStyle(Theme.color(c.secondary)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(9).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.color(c.background), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.color(appearance.palette == palette ? c.signal : c.stroke))
        }
        .contentShape(Rectangle())
    }
}
