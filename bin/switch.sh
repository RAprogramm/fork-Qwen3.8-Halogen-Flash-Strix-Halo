#!/usr/bin/env bash
# switch.sh — Start one model in place of the one that runs.
#
# Usage: ./bin/switch.sh [model]
#   no argument  start the model that is not running now
# use.sh does the work: it stops what holds the port, starts the model named,
# and waits until it answers. This script only picks a model when the call
# names none, so both names reach one implementation and one set of messages.
# Model names and containers come from the registry in lib/common.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

TARGET="${1:-}"
if [ -z "$TARGET" ]; then
    current="$(running_model_key)" || current=""
    for key in "${MODEL_KEYS[@]}"; do
        if [ "$key" != "$current" ]; then
            TARGET="$key"
            break
        fi
    done
    # A registry with one model has nothing to switch to: the model that runs
    # is named back, and use.sh says there is nothing to change.
    [ -n "$TARGET" ] || TARGET="$current"
fi

exec "$SCRIPT_DIR/use.sh" "$TARGET"
