#!/bin/bash
# Choose only an explicit pin, or one existing identity specifically named
# MAIN Local Signing. Never create a key, change its trust or modify ACLs.
set -euo pipefail
cd "$(dirname "$0")/.."
identity="${MAIN_SIGN_IDENTITY:-}"
if [[ -z "$identity" && -f private/main-signing-identity ]]; then
    IFS= read -r identity < private/main-signing-identity || true
    if [[ -z "$identity" ]]; then
        echo "MAIN signing identity file is empty. Repair the pin or explicitly choose ad hoc signing." >&2
        exit 1
    fi
fi
if [[ "$identity" == "-" ]]; then printf '%s\n' '-'; exit 0; fi
identities="$(security find-identity -v -p codesigning)"
if [[ -z "$identity" ]]; then
    candidates="$(printf '%s\n' "$identities" | awk '$1 ~ /^[0-9]+\)$/ && $3 == "\"MAIN" && $4 == "Local" && $5 == "Signing\"" && NF == 5 && length($2) == 40 && $2 !~ /[^0-9A-Fa-f]/ {print $2}')"
    if [[ "$candidates" == *$'\n'* ]]; then
        echo "Multiple MAIN Local Signing identities. Pin the intended certificate in private/main-signing-identity." >&2
        exit 1
    fi
    identity="${candidates:--}"
fi
if [[ "$identity" != "-" ]]; then
    if [[ ! "$identity" =~ ^[0-9A-Fa-f]{40}$ ]] || ! printf '%s\n' "$identities" | awk -v id="$identity" 'toupper($2)==toupper(id){found=1} END{exit !found}'; then
        echo "MAIN_SIGN_IDENTITY is not an available valid code-signing identity." >&2
        exit 1
    fi
fi
printf '%s\n' "$identity"
