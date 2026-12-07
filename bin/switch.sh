#!/usr/bin/env bash
# switch.sh — Switch to another installed model.
#
# Usage: ./bin/switch.sh [model]
#   no argument  pick another installed model (if unambiguous) or show choices
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

TARGET="${1:-}"
if [ -z "$TARGET" ]; then
    current="$(running_model_key 2>/dev/null || true)"
    candidates=()
    for key in "${MODEL_KEYS[@]}"; do
        if [ "$key" != "$current" ] && model_installed "$key"; then
            candidates+=("$key")
        fi
    done
    if [ "${#candidates[@]}" -eq 1 ]; then
        TARGET="${candidates[0]}"
    else
        echo "Select a model to run:"
        echo ""
        print_models_table all
        echo ""
        echo "Switch with: ./bin/switch.sh <model>"
        exit 1
    fi
fi

exec "$SCRIPT_DIR/use.sh" "$TARGET"
