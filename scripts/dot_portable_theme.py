#!/usr/bin/env python3
"""Check exact palette source's contrast and local fallback without SwiftUI."""
from pathlib import Path
import tempfile
import shutil
import subprocess

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="main-palette-") as tmp:
    path = Path(tmp)
    shutil.copyfile(root / "app/Sources/MainApp/ThemePalette.swift", path / "ThemePalette.swift")
    (path / "main.swift").write_text("""
import Foundation
var assertions = 0
for palette in ThemePalette.allCases {
    let c = palette.colors
    for surface in [c.background, c.rail, c.panel] {
        for foreground in [c.accent, c.signal, c.secondary, c.warning, ThemePalette.success] {
            precondition(ThemePalette.contrast(foreground, surface) >= 4.5, "Text contrast failed: \\(palette)")
            assertions += 1
        }
    }
    precondition(ThemePalette.contrast(c.signal, c.background) >= 4.5)
    precondition(ThemePalette.contrast(0xFFFFFF, c.control) >= 4.5)
    assertions += 2
}
precondition(Set(ThemePalette.allCases.map(\\.colors.background)).count == 4)
precondition(ThemePalette.resolve(nil) == .cyan)
precondition(ThemePalette.resolve("unknown") == .cyan)
assertions += 3
print("PASS", assertions, "palette checks")
""")
    subprocess.run(["swiftc", "ThemePalette.swift", "main.swift", "-o", "palette-test"], cwd=path, check=True)
    subprocess.run([str(path / "palette-test")], cwd=path, check=True)
