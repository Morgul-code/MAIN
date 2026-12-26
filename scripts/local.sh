#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
root="$PWD/.local"
export HOME="$root/home" TMPDIR="$root/tmp/" OLLAMA_MODELS="$root/models"
export OLLAMA_HOST=127.0.0.1:11438 OLLAMA_NO_CLOUD=1 OLLAMA_CONTEXT_LENGTH=4096
export OLLAMA_KEEP_ALIVE=2m OLLAMA_NUM_PARALLEL=1 OLLAMA_MAX_LOADED_MODELS=1
export NO_PROXY=127.0.0.1,localhost
mkdir -p "$HOME" "$TMPDIR" "$OLLAMA_MODELS"
if [[ ! -x "$root/bin/ollama" ]]; then echo "Ollama CLI не найден в .local/bin" >&2; exit 1; fi
case "${1:-serve}" in
    serve) exec "$root/bin/ollama" serve ;;
    pull)
        model="${2:-qwen3:1.7b}"
        case "$model" in
            qwen3:1.7b) digest="8f68893c685c3ddff2aa3fffce2aa60a30bb2da65ca488b61fff134a4d1730e7" ;;
            qwen3.5:4b) digest="d8b0f5e9760cd1682034f292d7ef72ec46f432149be0df7574bf2d6e92e38c04" ;;
            qwen3.5:9b) digest="56671c2ab9385f9cfcb404638e32cd62d88e3501d44822208363c010179a3c90" ;;
            *) echo "Выберите одну из разрешённых локальных моделей" >&2; exit 64 ;;
        esac
        manifest="$OLLAMA_MODELS/manifests/registry.ollama.ai/library/${model%%:*}/${model#*:}"
        if [[ -f "$manifest" ]] && [[ "$(shasum -a 256 "$manifest" | awk '{print $1}')" == "$digest" ]]; then
            echo "MAIN: проверенная модель $model уже установлена."; exit 0
        fi
        # The public manifest must match before a large download. Do not
        # replace a previously verified local model or accept an updated tag.
        meta="$(mktemp "$TMPDIR/main-manifest.XXXXXX")"
        trap 'rm -f "$meta"' EXIT
        curl --fail --silent --show-error --proto '=https' --max-time 30 \
            "https://registry.ollama.ai/v2/library/${model%%:*}/manifests/${model#*:}" -o "$meta"
        [[ "$(shasum -a 256 "$meta" | awk '{print $1}')" == "$digest" ]] || {
            echo "Публичный тег изменился. Установка остановлена до проверки новой версии." >&2; exit 1
        }
        "$root/bin/ollama" pull "$model"
        actual="$(shasum -a 256 "$manifest" | awk '{print $1}')"
        if [[ "$actual" != "$digest" ]]; then
            echo "Версия модели отличается от проверенного манифеста; MAIN не будет её использовать." >&2; exit 1
        fi
        echo "MAIN: проверенная модель $model установлена."
        ;;
    list|ps|--version) exec "$root/bin/ollama" "$1" ;;
    *) echo "local.sh [serve|pull [qwen3:1.7b|qwen3.5:4b|qwen3.5:9b]|list|ps|--version]" >&2; exit 1 ;;
esac
