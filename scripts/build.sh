#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
bin="$(swift build -c release --show-bin-path)"
swift scripts/icon.swift
bundle="MAIN.app/Contents"
# A persistent local Code Signing / Apple Development identity gives macOS a
# stable designated requirement across builds. Explicit opt-in; never create,
# trust, export, or alter a certificate or Keychain ACL automatically.
identity="${MAIN_SIGN_IDENTITY:-}"
if [[ -z "$identity" && -f private/main-signing-identity ]]; then
    IFS= read -r identity < private/main-signing-identity || true
fi
identity="${identity:--}"
if [[ "$identity" != "-" ]]; then
    if ! security find-identity -v -p codesigning | grep -F -- "$identity" >/dev/null; then
        echo "MAIN_SIGN_IDENTITY is not an available valid code-signing identity." >&2
        exit 1
    fi
fi
mkdir -p "$bundle/MacOS" "$bundle/Resources" "$bundle/Helpers"
iconutil -c icns .build/MAIN.iconset -o "$bundle/Resources/MAIN.icns"
cp app/Info.plist "$bundle/Info.plist"
install -m 755 "$bin/MAIN" "$bundle/MacOS/MAIN"
install -m 755 "$bin/MAINServer" "$bundle/Helpers/MAINServer"
codesign --force --sign "$identity" --timestamp=none "$bundle/Helpers/MAINServer"
plutil -lint "$bundle/Info.plist"
codesign --force --sign "$identity" --timestamp=none MAIN.app
codesign --verify --deep --strict MAIN.app
echo "MAIN.app ready"
