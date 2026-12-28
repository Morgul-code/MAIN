#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
bin="$(swift build -c release --show-bin-path)"
swift scripts/icon.swift
app="MAIN.app"
identifier="local.main.prototype"
if [[ "${1:-}" == "--m42-preview" ]]; then
    app=".build/m42-preview/MAIN.app"
elif [[ "${1:-}" == "--ux-m5" ]]; then
    app="MAIN UX.app"
    identifier="local.main.uxm5"
fi
bundle="$app/Contents"
# Reuse the pinned owner identity, or an existing uniquely named MAIN
# Local Signing certificate. Keep the designated requirement stable.
identity="$(bash scripts/select-main-signer.sh)"
if [[ "$identity" == "-" ]]; then
    echo "MAIN signing: ad hoc (saved Keychain grants may need reauthorization)." >&2
else
    echo "MAIN signing: persistent local identity."
fi
mkdir -p "$bundle/MacOS" "$bundle/Resources" "$bundle/Helpers"
iconutil -c icns .build/MAIN.iconset -o "$bundle/Resources/MAIN.icns"
cp app/Info.plist "$bundle/Info.plist"
if [[ "$identifier" == "local.main.uxm5" ]]; then
    plutil -replace CFBundleIdentifier -string "$identifier" "$bundle/Info.plist"
    plutil -replace CFBundleDisplayName -string "MAIN UX" "$bundle/Info.plist"
fi
install -m 755 "$bin/MAIN" "$bundle/MacOS/MAIN"
install -m 755 "$bin/MAINServer" "$bundle/Helpers/MAINServer"
plutil -lint "$bundle/Info.plist"
if [[ "$identity" == "-" ]]; then
    codesign --force --sign - --timestamp=none "$bundle/Helpers/MAINServer"
    codesign --force --sign - --timestamp=none "$app"
else
    app_req="identifier \"$identifier\" and certificate leaf = H\"$identity\""
    helper_req="identifier \"local.main.server\" and certificate leaf = H\"$identity\""
    codesign --force --sign "$identity" --timestamp=none --identifier local.main.server -r="designated => $helper_req" "$bundle/Helpers/MAINServer"
    codesign --force --sign "$identity" --timestamp=none -r="designated => $app_req" "$app"
    codesign --verify --strict -R="$app_req" "$app"
    codesign --verify --strict -R="$helper_req" "$bundle/Helpers/MAINServer"
fi
codesign --verify --deep --strict "$app"
echo "$app ready"
