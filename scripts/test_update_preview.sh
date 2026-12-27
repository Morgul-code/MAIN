#!/bin/bash
# Test only a temporary Git repository and fake build/open/Xcode binaries.
set -euo pipefail
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
source_dir="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$root/fake/Toolchains/XcodeDefault.xctoolchain/usr/bin" "$root/fake/usr/bin"
fake="$root/fake/Toolchains/XcodeDefault.xctoolchain/usr/bin"
printf '#!/bin/sh\necho Xcode-fake\n' > "$root/fake/usr/bin/xcodebuild"
cp "$root/fake/usr/bin/xcodebuild" "$fake/xcodebuild"
printf '#!/bin/sh\nexit 0\n' > "$fake/swift"
printf '#!/bin/sh\nexit 1\n' > "$fake/pgrep"
printf '#!/bin/sh\necho opened > open-marker\n' > "$fake/open"
chmod +x "$root/fake/usr/bin/xcodebuild" "$fake/"*
export DEVELOPER_DIR="$root/fake"
git init -q --bare "$root/remote.git"
git init -q "$root/seed"
cd "$root/seed"
git config user.name Fixture
git config user.email fixture
git switch -c dot/m6-agent >/dev/null
mkdir scripts
cp "$source_dir/update-preview.sh" scripts/
printf '#!/bin/sh\nprintf built > build-marker\n' > scripts/build.sh
chmod +x scripts/build.sh
printf 'build-marker\nopen-marker\n' > .gitignore
git add .
git commit -qm initial
first="$(git rev-parse HEAD)"
git remote add origin "$root/remote.git"
git push -qu origin dot/m6-agent
git push -q origin "$first:refs/heads/dot/validated-preview"
printf 'next' > example
git add example
git commit -qm next
latest="$(git rev-parse HEAD)"
git push -q origin dot/m6-agent
git clone -q --branch dot/m6-agent "$root/remote.git" "$root/client"
cd "$root/client"
if ./scripts/update-preview.sh --stable "$latest" >/dev/null 2>&1; then echo "Unvalidated SHA was accepted" >&2; exit 1; fi
[[ "$(git rev-parse HEAD)" == "$latest" && ! -f build-marker ]]
./scripts/update-preview.sh --stable "$first" >/dev/null
./scripts/update-preview.sh --stable >/dev/null
[[ "$(git rev-parse HEAD)" == "$first" && -f build-marker && -f open-marker ]]
./scripts/update-preview.sh --latest >/dev/null
[[ "$(git rev-parse HEAD)" == "$latest" ]]
printf dirty > example
if ./scripts/update-preview.sh --latest >/dev/null 2>&1; then echo "Dirty tree was accepted" >&2; exit 1; fi
[[ "$(cat example)" == dirty ]]
git restore example
git config user.name Fixture
git config user.email fixture
printf independent > example
git add example
git commit -qm independent
independent="$(git rev-parse HEAD)"
if ./scripts/update-preview.sh --latest >/dev/null 2>&1; then echo "Independent branch was accepted" >&2; exit 1; fi
[[ "$(git rev-parse HEAD)" == "$independent" ]]
echo "PASS: current validated SHA, reject unvalidated SHA, default stable, latest fast-forward, dirty and independent branch refusal"
