#!/bin/bash
# Owner-invoked preview updater. No force/reset/rebase, no installation,
# no account changes, no model downloads and no automatic process killing.
set -euo pipefail
cd "$(dirname "$0")/.."
usage() { echo "Usage: scripts/update-preview.sh --stable [FULL_SHA] | --latest" >&2; exit 2; }
[[ $# -ge 1 ]] || usage
selection="$1"
case "$selection" in
    --stable) [[ $# -le 2 ]] || usage; target="${2:-}"; [[ -z "$target" || "$target" =~ ^[0-9a-f]{40}$ ]] || usage ;;
    --latest) [[ $# -eq 1 ]] || usage; target="" ;;
    *) usage ;;
esac
[[ -z "$(git status --porcelain)" ]] || { echo "Working tree is not clean. Commit or save your changes first; nothing changed." >&2; exit 1; }
if pgrep -f '/MAIN.app/Contents/MacOS/MAIN([[:space:]]|$)' >/dev/null 2>&1; then
    echo "Close MAIN before updating. This script will not terminate it." >&2
    exit 1
fi

# Prefer the current valid full Xcode. A stale DEVELOPER_DIR or Command Line
# Tools entry is not enough for this SwiftUI application.
developer="${DEVELOPER_DIR:-}"
if [[ ! -x "$developer/usr/bin/xcodebuild" || ! -x "$developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift" ]]; then
    developer="$(xcode-select -p 2>/dev/null || true)"
fi
if [[ ! -x "$developer/usr/bin/xcodebuild" || ! -x "$developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift" ]]; then
    candidates=()
    for app in /Applications/Xcode*.app; do
        [[ -x "$app/Contents/Developer/usr/bin/xcodebuild" && -x "$app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift" ]] && candidates+=("$app/Contents/Developer")
    done
    [[ ${#candidates[@]} -eq 1 ]] || { echo "Select full Xcode via DEVELOPER_DIR; expected exactly one installed app." >&2; exit 1; }
    developer="${candidates[0]}"
fi
export DEVELOPER_DIR="$developer"
unset SDKROOT TOOLCHAINS
export PATH="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin:$PATH"
xcodebuild -version

git fetch origin refs/heads/dot/m6-agent:refs/remotes/origin/dot/m6-agent
if [[ "$selection" == --stable ]]; then
    git fetch origin refs/heads/dot/validated-preview:refs/remotes/origin/dot/validated-preview
    verified="$(git rev-parse origin/dot/validated-preview)"
    git merge-base --is-ancestor "$verified" origin/dot/m6-agent || { echo "Validated reference is not in the preview history." >&2; exit 1; }
    if [[ -n "$target" && "$target" != "$verified" ]]; then
        echo "Requested SHA is not the current validated checkpoint ($verified). No build started; use --stable for this checkpoint." >&2
        exit 1
    fi
    target="$verified"
    branch="dot/owner-preview-${target:0:12}"
    if git show-ref --verify --quiet "refs/heads/$branch"; then
        [[ "$(git rev-parse "$branch")" == "$target" ]] || { echo "Existing preview branch differs; refusing to overwrite." >&2; exit 1; }
        git switch "$branch"
    else
        git switch -c "$branch" "$target"
    fi
else
    echo "Latest development candidate may not have passed CI."
    if git show-ref --verify --quiet refs/heads/dot/m6-agent; then
        git merge-base --is-ancestor dot/m6-agent origin/dot/m6-agent || { echo "Your local preview branch has independent commits; refusing to overwrite." >&2; exit 1; }
        git switch dot/m6-agent
        git merge --ff-only origin/dot/m6-agent
    else
        git switch --track -c dot/m6-agent origin/dot/m6-agent
    fi
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/dot/m6-agent)" ]] || { echo "Preview commit mismatch; build stopped." >&2; exit 1; }
fi
git log -1 --oneline
scripts/build.sh
open MAIN.app
