#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
bin="$(swift build -c release --show-bin-path)"
swift scripts/icon.swift
bundle="MAIN.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources" "$bundle/Helpers"
iconutil -c icns .build/MAIN.iconset -o "$bundle/Resources/MAIN.icns"
cp app/Info.plist "$bundle/Info.plist"
install -m 755 "$bin/MAIN" "$bundle/MacOS/MAIN"
install -m 755 "$bin/MAINServer" "$bundle/Helpers/MAINServer"
codesign --force --sign - --timestamp=none "$bundle/Helpers/MAINServer"
plutil -lint "$bundle/Info.plist"
codesign --force --sign - --timestamp=none MAIN.app
codesign --verify --deep --strict MAIN.app
echo "MAIN.app ready"
