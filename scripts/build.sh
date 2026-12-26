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
# A persistent local Code Signing / Apple Development identity gives macOS a
# stable designated requirement across builds. Explicit opt-in; never create,
# trust, export, or alter a certificate or Keychain ACL automatically.
identity="${MAIN_SIGN_IDENTITY:-}"
if [[ -z "$identity" && -f private/main-signing-identity ]]; then
    IFS= read -r identity < private/main-signing-identity || true
fi
identity="${identity:--}"
if [[ "$identity" != "-" ]]; then
    if [[ ! "$identity" =~ ^[0-9A-Fa-f]{40}$ ]] || ! security find-identity -v -p codesigning | awk -v id="$identity" 'toupper($2)==toupper(id){found=1} END{exit !found}'; then
        echo "MAIN_SIGN_IDENTITY is not an available valid code-signing identity." >&2
        exit 1
    fi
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
