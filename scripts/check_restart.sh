#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
run_id="$(uuidgen)"
for phase in create verify; do
    MAIN.app/Contents/MacOS/MAIN --check-restart "$phase" "$run_id"
done
