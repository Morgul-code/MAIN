#!/bin/bash
# Optional user-invoked setup. MAIN never installs dependencies at launch.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="$PWD/.local/m42-piper"
if [[ -e "$dest" || -L "$dest" ]]; then
    echo "Existing Piper directory. Refusing to replace it." >&2
    exit 1
fi
umask 077
mkdir -p .local
python3 -m venv "$dest"
"$dest/bin/python" -m pip install --only-binary=:all: piper-tts==1.9.2 onnxruntime==1.32.0
cd "$dest"
base="https://huggingface.co/rhasspy/piper-voices/resolve/main/ru/ru_RU/denis/medium"
for file in ru_RU-denis-medium.onnx.json ru_RU-denis-medium.onnx; do
    curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' "$base/$file" -o "$file"
done
shasum -a 256 -c <<'HASHES'
879bc365cb14d1380e3f5ed6044162ccf54c99f6161871569b7f830aec3ce841  ru_RU-denis-medium.onnx
5891b94580ae739a8cdc5d17591db6800333f85164d13599aca893883d99b9eb  ru_RU-denis-medium.onnx.json
HASHES
echo "Piper and Denis installed locally."
