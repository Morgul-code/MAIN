#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/scripts" "$tmp/bin" "$tmp/private"
cp scripts/select-main-signer.sh "$tmp/scripts/"
cat > "$tmp/bin/security" <<'STUB'
#!/bin/bash
printf '%s\n' "$FIXTURE_IDENTITIES"
STUB
chmod +x "$tmp/bin/security"
export PATH="$tmp/bin:$PATH"
unset MAIN_SIGN_IDENTITY
a="$(printf 'A%.0s' {1..40})"
b="$(printf 'B%.0s' {1..40})"
export FIXTURE_IDENTITIES="  1) $a \"MAIN Local Signing\""$'\n'"  2) $b \"Other Signing\""
choose() { bash "$tmp/scripts/select-main-signer.sh"; }
[[ "$(choose)" == "$a" ]]
[[ "$(MAIN_SIGN_IDENTITY="$b" choose)" == "$b" ]]
[[ "$(MAIN_SIGN_IDENTITY=- choose)" == "-" ]]
printf '%s\n' "$b" > "$tmp/private/main-signing-identity"
[[ "$(choose)" == "$b" ]]
printf '%s\n' "invalid" > "$tmp/private/main-signing-identity"
if choose >/dev/null 2>&1; then exit 1; fi
: > "$tmp/private/main-signing-identity"
if choose >/dev/null 2>&1; then exit 1; fi
rm "$tmp/private/main-signing-identity"
export FIXTURE_IDENTITIES="  1) $a \"MAIN Local Signing\""$'\n'"  2) $b \"MAIN Local Signing\""
if choose >/dev/null 2>&1; then exit 1; fi
export FIXTURE_IDENTITIES="  1) $b \"Another Certificate\""
[[ "$(choose)" == "-" ]]
export FIXTURE_IDENTITIES="  0 valid identities found"
[[ "$(choose)" == "-" ]]
echo "PASS: stable signing selection (9 cases)"
