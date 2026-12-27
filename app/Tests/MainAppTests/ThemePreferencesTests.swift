import Foundation
import Testing
@testable import MainApp

struct ThemePreferencesTests {
    @Test func allPaletteTextRolesRemainReadable() {
        for palette in ThemePalette.allCases {
            let c = palette.colors
            for surface in [c.background, c.rail, c.panel] {
                for foreground in [c.accent, c.signal, c.secondary, c.warning, ThemePalette.success] {
                    #expect(ThemePalette.contrast(foreground, surface) >= 4.5)
                }
            }
            #expect(ThemePalette.contrast(c.signal, c.background) >= 4.5)
            #expect(ThemePalette.contrast(0xFFFFFF, c.control) >= 4.5)
        }
        #expect(Set(ThemePalette.allCases.map(\.colors.background)).count == 4)
    }

    @MainActor @Test func persistenceAndUnknownPaletteFallbackAreLocal() {
        let suite = "main.visual.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ThemePreferences(defaults: defaults)
        #expect(preferences.palette == .cyan)
        #expect(preferences.decoration && preferences.animate)
        preferences.palette = .matrix
        preferences.decoration = false
        preferences.animate = false
        let restored = ThemePreferences(defaults: defaults)
        #expect(restored.palette == .matrix)
        #expect(!restored.decoration && !restored.animate)
        defaults.set("unknown", forKey: "main.appearance.palette.v1")
        #expect(ThemePreferences(defaults: defaults).palette == .cyan)
    }
}
