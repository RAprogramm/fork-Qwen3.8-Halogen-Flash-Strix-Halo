#!/usr/bin/env bash
# delete.sh — Delete a downloaded model from this machine.
#
# Usage: ./bin/delete.sh <model> [confirm]
# The first run says what would be deleted and how much; nothing is deleted
# until you run it again with confirm. The model running now can't be deleted.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

TARGET="${1:-}"
CONFIRM="${2:-}"
if ! is_model_key "$TARGET"; then
    echo "Usage: ./bin/delete.sh [$(IFS='|'; printf '%s' "${MODEL_KEYS[*]}")] [confirm]" >&2
    exit 1
fi

declare -n label="MODEL_LABEL_$TARGET"
declare -n container="MODEL_CONTAINER_$TARGET"
dir="$(model_dir "$TARGET")"

# Guard against deleting an arbitrary directory: canonicalize the path and
# allow only a strict subdirectory under $HOME.
canon="$(cd "$dir" 2>/dev/null && pwd -P || true)"
if [[ -z "$canon" || ! -d "$canon" ]]; then
    echo "$label is not installed ($dir)."
    exit 0
fi
case "$canon" in
    /|"$HOME"|/home|/usr|/var|/opt|/tmp|/etc)
        echo "Error: refusing to delete unsafe path: $canon" >&2
        exit 1
        ;;
    "$HOME"/*) ;;
    *)
        echo "Error: model dir '$canon' is not under $HOME. Refusing to delete." >&2
        exit 1
        ;;
esac
if podman_container_running "$container"; then
    echo "$label is running now. Stop it first: ./bin/stop.sh"
    exit 1
fi

size=$(du -sh "$canon" 2>/dev/null | cut -f1)
if [ "$CONFIRM" != "confirm" ]; then
    echo "This deletes the $label model (~$size) from: $canon"
    echo "$label can't run until it is downloaded again."
    echo "To delete, run: ./bin/delete.sh $TARGET confirm (or /halogen delete $TARGET confirm)"
    exit 0
fi
rm -rf -- "$canon"
if [ -x "$SCRIPT_DIR/../scripts/opencode-config.sh" ]; then
    "$SCRIPT_DIR/../scripts/opencode-config.sh" remove "$TARGET" >/dev/null 2>&1 || true
fi
echo "Deleted $label ($size) from $canon."
