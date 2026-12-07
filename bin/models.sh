#!/usr/bin/env bash
# models.sh — Show Halogen Flash models and their local status.
#
# Usage:
#   ./bin/models.sh [list|installed|available|running|remote]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

FILTER="${1:-list}"
case "$FILTER" in
    list|all|"") FILTER="all" ;;
    --installed) FILTER="installed" ;;
    --available|--not-installed|not-installed) FILTER="available" ;;
    --running) FILTER="running" ;;
    remote|--remote|installed|available|running) ;;
    *)
        echo "Usage: ./bin/models.sh [list|installed|available|running|remote]" >&2
        exit 1
        ;;
esac

case "$FILTER" in
    remote)
        AUTHOR="${HF_REPO_ID%%/*}"
        API="https://huggingface.co/api/models?author=$AUTHOR"
        data=$(curl -fsS -m 20 "$API") || err "Couldn't reach Hugging Face. Check your internet connection and run ./bin/models.sh remote again."
        printf '%s' "$data" | HF_AUTHOR="$AUTHOR" python3 -c 'import json,os,sys; d=json.load(sys.stdin); print("Models by %s on Hugging Face:" % os.environ["HF_AUTHOR"]); [print(" ", m["modelId"]) for m in d]'
        ;;
    all|installed|available|running)
        case "$FILTER" in
            installed) echo "Installed models:" ;;
            available) echo "Available (not installed) models:" ;;
            running) echo "Running models:" ;;
            all) echo "Models:" ;;
        esac
        echo ""
        print_models_table "$FILTER"
        print_npu_models_table "$FILTER"
        echo ""
        echo "Use:    ./bin/use.sh <model>      start/switch main model"
        echo "NPU:    ./bin/npu.sh list|status|fetch"
        echo "Remote: ./bin/models.sh remote    Hugging Face catalog"
        ;;
esac
