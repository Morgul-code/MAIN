# M7 — selectable cyberpunk appearance

Four independent dark palettes are selectable in Settings → Appearance. Cyan/deep slate is the default, with violet/magenta, crimson/obsidian and Matrix/onyx alternatives. All use their own background, rail, panel, borders and accent; warning is separately amber. Bright accents are adjusted from the reference colors where needed for readability. Ordinary primary text continues using macOS dark appearance.

The selection is observed by the SwiftUI view that reads it; no application, chat, model, profile or editor is recreated on a theme change. Three appearance-only preferences (palette, backdrop enabled, motion enabled) are persisted using local UserDefaults. Unknown palette identifiers use Cyan. No personal data is saved or transmitted.

Backdrop: existing corner circuitry plus subdued grid and edge arcs and a slow signal. No geometry changes, hit testing, images or network. Animation capped at 5 Hz while present, static if OS Reduce Motion or local motion toggle is enabled; completely removed with decoration disabled. Chat and library use it behind content. Form rows/cards remain opaque enough for contrast.

Portable exact-palette checks: python3 scripts/dot_portable_theme.py (contrast/fallback/distinctness; not a visual test). Native tests cover independent defaults restore, and contrast. Native screenshot audit: MAIN.app/Contents/MacOS/MAIN --ux-audit --themes (8 synthetic chat/planner images, verifies conversation identity and unsent draft unchanged during palette changes). This audit uses a disposable appearance defaults suite, not the owner's ordinary configuration. Report actual build and screenshot generation separately from any human visual inspection.
