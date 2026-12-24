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
    pull) exec "$root/bin/ollama" pull qwen3:1.7b ;;
    list|ps|--version) exec "$root/bin/ollama" "$1" ;;
    *) echo "local.sh [serve|pull|list|ps|--version]" >&2; exit 1 ;;
esac
