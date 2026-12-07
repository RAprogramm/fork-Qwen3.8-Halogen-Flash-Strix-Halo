#!/usr/bin/env bash
# use.sh — Start/switch to a selected model and wait until it answers.
#
# Usage: ./bin/use.sh [model] [--force]
#   no argument  show running model and the model table
#   --force      restart the selected model even when it already runs
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

TARGET=""
FORCE=false
for arg in "$@"; do
    case "$arg" in
        --force) FORCE=true ;;
        *)
            if [ -z "$TARGET" ]; then
                TARGET="$arg"
            else
                echo "Error: unknown argument: $arg" >&2
                echo "Usage: ./bin/use.sh [model] [--force]" >&2
                exit 1
            fi
            ;;
    esac
done

if [ -z "$TARGET" ]; then
    if [ "$FORCE" = true ]; then
        echo "Usage: ./bin/use.sh <model> [--force] — --force needs a model to restart" >&2
        exit 1
    fi
    current="$(running_model_key 2>/dev/null || true)"
    if [ -n "$current" ]; then
        declare -n current_label="MODEL_LABEL_$current"
        echo "Running now: $current ($current_label)"
        unset -n current_label
    else
        echo "Running now: none"
    fi
    last="$(last_used_model 2>/dev/null || true)"
    if [ -n "$last" ]; then
        echo "Last used:   $last"
    else
        echo "Last used:   none"
    fi
    echo ""
    print_models_table all
    print_npu_models_table all
    echo ""
    echo "Choose: ./bin/use.sh <model>"
    echo "NPU:    ./bin/npu.sh status|fetch|list"
    exit 0
fi

if ! is_model_key "$TARGET"; then
    echo "Unknown model: ${TARGET}" >&2
    echo "" >&2
    print_models_table all >&2
    echo "" >&2
    echo "Choose: ./bin/use.sh <model>" >&2
    exit 1
fi

declare -n label="MODEL_LABEL_$TARGET"
declare -n container="MODEL_CONTAINER_$TARGET"
declare -n create_dir="MODEL_CREATE_DIR_$TARGET"
dir="$(model_dir "$TARGET")"
if [ ! -d "$dir" ] && [ "${create_dir:-0}" != "1" ]; then
    shown="${dir/#$HOME/~}"
    echo "Error: $label is not installed in $shown" >&2
    echo "" >&2
    print_models_table all >&2
    echo "" >&2
    echo "Install/select another model: ./bin/use.sh <installed-model>" >&2
    exit 1
fi
unset -n create_dir

port="$(server_setting PORT)"
if [ -z "$port" ]; then
    echo "Error: no port in config.env. Run ./bin/setup.sh first." >&2
    exit 1
fi

# "Already running" means this model answers.
if [ "$FORCE" = false ] && podman_container_running "$container" && server_without_checkpoint "$container"; then
    echo "The server runs without a checkpoint. Stopping it and starting $label..."
    stop_model "$container"
elif [ "$FORCE" = false ] && podman_container_running "$container" && server_answers "$(server_setting PORT)" "$(server_setting HALOGEN_API_KEY)"; then
    set_last_used_model "$TARGET" || true
    echo "$label is already running (no changes)."
    echo "Restart it: ./bin/use.sh $TARGET --force"
    exit 0
elif [ "$FORCE" = true ] && podman_container_running "$container"; then
    echo "Restarting $label..."
    stop_model "$container"
else
    other="$(running_model_key 2>/dev/null || true)"
    if [ -n "$other" ] && [ "$other" != "$TARGET" ]; then
        declare -n other_container="MODEL_CONTAINER_$other"
        declare -n other_label="MODEL_LABEL_$other"
        echo "Stopping $(model_stop_name "$other_container" "$other_label") — $label needs its port..."
        stop_model "$other_container"
        unset -n other_container other_label
    fi
fi

set_last_used_model "$TARGET" || true
if [ -x "$SCRIPT_DIR/../scripts/opencode-config.sh" ]; then
    "$SCRIPT_DIR/../scripts/opencode-config.sh" sync "$TARGET" >/dev/null 2>&1 || true
fi
print_start_update_hints "$TARGET" || true

echo "Starting ${TARGET}... waiting for it to answer (a cold start may take a few minutes)."
mkdir -p "$HOME/.cache/halogen-flash"
start_log="$(new_start_log start)"
if [ "${HFS_SYNC_START:-0}" = "1" ]; then
    bash "$SCRIPT_DIR/run.sh" "$TARGET" >>"$start_log" 2>&1 &
else
    setsid nohup bash "$SCRIPT_DIR/run.sh" "$TARGET" >>"$start_log" 2>&1 &
fi
starter_pid=$!
log_tail() { tail -n 12 "$start_log" 2>/dev/null | sed 's/^/  | /'; }

deadline=$(( $(date +%s) + ${READY_TIMEOUT:-300} ))
while [ "$(date +%s)" -lt "$deadline" ]; do
    if server_answers "$(server_setting PORT)" "$(server_setting HALOGEN_API_KEY)"; then
        answer="$(server_first_model "$(server_setting PORT)" "$(server_setting HALOGEN_API_KEY)")"
        echo "Live: ${answer:-$TARGET} (switched to $label)"
        exit 0
    fi
    if ! detached_alive "$starter_pid"; then
        echo "Error: the start stopped before the model answered. Its last lines:" >&2
        log_tail >&2
        echo "  Full log: $start_log" >&2
        exit 1
    fi
    sleep 3
done
echo "Error: $label did not answer within ${READY_TIMEOUT:-300}s. It is still coming up. Its last lines:" >&2
log_tail >&2
echo "  Full log: $start_log" >&2
echo "  Status: ./bin/status.sh" >&2
exit 1
