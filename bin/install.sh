#!/usr/bin/env bash
# install.sh — Prepare a model for use (without starting it).
#
# Usage: ./bin/install.sh <model>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

TARGET="${1:-}"
if [ -z "$TARGET" ]; then
    echo "Usage: ./bin/install.sh <model>" >&2
    echo "" >&2
    print_models_table all >&2
    exit 1
fi
if ! is_model_key "$TARGET"; then
    echo "Unknown model: $TARGET" >&2
    echo "" >&2
    print_models_table all >&2
    exit 1
fi

declare -n label="MODEL_LABEL_$TARGET"
declare -n image="MODEL_IMAGE_$TARGET"
declare -n create_dir="MODEL_CREATE_DIR_$TARGET"
dir="$(model_dir "$TARGET")"

if model_installed "$TARGET"; then
    echo "$label is already installed."
    echo "Path: ${dir/#$HOME/~}"
    echo "Use: ./bin/use.sh $TARGET"
    exit 0
fi

case "$TARGET" in
    qwen)
        echo "$label is installed by setup.sh (weights download + config)."
        if [ ! -f "$SCRIPT_DIR/../config.env" ] && [ ! -f "$HFS_CONFIG_FALLBACK" ]; then
            echo "Run: ./bin/init.sh   (checks machine and starts setup)"
        else
            echo "Run: ./bin/setup.sh  (or ./bin/init.sh)"
        fi
        echo "After setup: ./bin/use.sh qwen"
        exit 0
        ;;
esac

if [ "${create_dir:-0}" = "1" ]; then
    mkdir -p "$dir"
    echo "Created model directory: ${dir/#$HOME/~}"
else
    echo "Error: $label is not installed and has no automatic download in this command." >&2
    echo "Expected path: ${dir/#$HOME/~}" >&2
    exit 1
fi

img="$image"
if [ -z "$img" ]; then
    img="$(server_setting HALOGEN_IMAGE)"
fi
if [ -n "$img" ]; then
    if ! podman image exists "$img" 2>/dev/null; then
        echo "Pulling image: $img"
        podman pull "$img"
    else
        echo "Image already present: $img"
    fi
fi

if [ -x "$SCRIPT_DIR/../scripts/opencode-config.sh" ]; then
    "$SCRIPT_DIR/../scripts/opencode-config.sh" sync "$TARGET" >/dev/null 2>&1 || true
fi
echo "Installed: $label"
echo "Path: ${dir/#$HOME/~}"
echo "Start: ./bin/use.sh $TARGET"
unset -n label image create_dir
