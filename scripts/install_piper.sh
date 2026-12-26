#!/bin/bash
# Optional user-invoked setup. MAIN never installs dependencies at launch.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="$PWD/.local/m42-piper"
umask 077
mkdir -p .local
if [[ -L "$dest" ]]; then echo "Refusing symlink"; exit 1; fi
if [[ ! -e "$dest" ]]; then
    python3 -m venv "$dest"
    "$dest/bin/python" -m pip install --only-binary=:all: piper-tts==1.9.2 onnxruntime==1.32.0
elif [[ ! -x "$dest/bin/python" ]]; then
    echo "Existing Python environment is incomplete."; exit 1
fi
cd "$dest"
install_voice() {
    local voice="$1" ext name hash tmp
    for ext in .onnx.json .onnx; do
        name="ru_RU-$voice-medium$ext"
        hash="$2"
        if [[ "$ext" == .onnx.json ]]; then hash="$3"; fi
        if [[ -e "$name" || -L "$name" ]]; then
            echo "$hash  $name" | shasum -a 256 -c -
            continue
        fi
        tmp="$(mktemp ./voice.XXXXXX)"
        curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' \
            "https://huggingface.co/rhasspy/piper-voices/resolve/main/ru/ru_RU/$voice/medium/$name" -o "$tmp"
        echo "$hash  $tmp" | shasum -a 256 -c -
        mv -n "$tmp" "$name"
    done
}
install_voice denis 879bc365cb14d1380e3f5ed6044162ccf54c99f6161871569b7f830aec3ce841 5891b94580ae739a8cdc5d17591db6800333f85164d13599aca893883d99b9eb
install_voice dmitri 9ed9941bac7373f2ec1be36627e0e71a349a59ca5522d4363fd50701db05193a c3741c9c1558fc38e902fd80d39155c32a7d019d7d17e3a43eac66b7bd3fbe09
if [[ "${1:-}" == "--ruslan-noncommercial" ]]; then
    echo "Ruslan corpus · CC BY-NC-SA 4.0 · https://ruslan-corpus.github.io/"
    install_voice ruslan 0e1ca670683224328d07a6b28d45295dd00de18f50d4b94b62882b8e39681ffa 430d08ebafe33b6d187a7d7918517b9ab410534230d426db94452b32ebb13de1
fi
echo "Piper ready. Optional Ruslan for noncommercial use: --ruslan-noncommercial"
