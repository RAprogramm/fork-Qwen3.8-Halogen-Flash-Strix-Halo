#!/usr/bin/env bash
# use.sh — Make one installed model the one that runs, and wait until it answers.
#
# Usage: ./use.sh <model> [--force]
#   no argument  show which model is running now, without switching
#   --force      restart the model even when it already runs
# The model starts detached: no terminal stays open, and the script exits
# once the model answers. Use stop.sh to stop it. Switching to the model
# that already runs changes nothing unless --force is given.
# Model names, labels, and containers come from the registry in lib/common.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"
READY_TIMEOUT="${READY_TIMEOUT:-600}"

if ! have podman || ! have curl; then
    echo "Error: podman and curl are needed." >&2
    exit 1
fi

TARGET=""
FORCE=0
for arg in "$@"; do
    case "$arg" in
        --force) FORCE=1 ;;
        *)
            if [ -n "$TARGET" ]; then
                echo "Usage: ./use.sh <model> [--force]" >&2
                exit 1
            fi
            TARGET="$arg"
            ;;
    esac
done

if [ -z "$TARGET" ]; then
    if [ "$FORCE" -eq 1 ]; then
        echo "Usage: ./use.sh <model> [--force] — --force needs a model to restart" >&2
        exit 1
    fi
    exec "$SCRIPT_DIR/status.sh"
fi
if ! is_model_key "$TARGET"; then
    list=""
    for key in "${MODEL_KEYS[@]}"; do
        [ -d "$(model_dir "$key")" ] && list="${list:+$list, }$key"
    done
    echo "Unknown model: ${TARGET}. Installed: ${list:-none}. Run ./installed.sh for details." >&2
    exit 1
fi

declare -n label="MODEL_LABEL_$TARGET"
declare -n container="MODEL_CONTAINER_$TARGET"
dir="$(model_dir "$TARGET")"
if [ ! -d "$dir" ]; then
    echo "$label is not installed ($dir). Run ./setup.sh to download it." >&2
    exit 1
fi

# "Already running" means this model answers. One server holds the port in two
# shapes, and the shape without a checkpoint holds the name while the model
# waits on disk — that start is what this call is for, not a reason to stop.
if [ "$FORCE" -eq 0 ] && podman_container_running "$container" \
        && ! server_without_checkpoint "$container"; then
    echo "$label is already running. Nothing changed; add --force to restart it."
    exit 0
fi

# Without a port there is nothing to wait for, and stopping a working server to
# find that out is worse than saying it here. config.env is the only source.
if [ -z "$(server_setting PORT)" ]; then
    echo "Error: no port in config.env, so nothing can be waited for. Run ./setup.sh first." >&2
    exit 1
fi

# The search service borrows the model's network: it must be gone before a
# model stops. run.sh brings it back beside the model it starts.
search_down

for key in "${MODEL_KEYS[@]}"; do
    declare -n other="MODEL_CONTAINER_$key"
    declare -n other_label="MODEL_LABEL_$key"
    if podman_container_running "$other"; then
        if server_without_checkpoint "$other"; then
            echo "Stopping the server that runs without a checkpoint — $label needs its port..."
        else
            echo "Stopping $other_label..."
        fi
        podman stop -t "$HFS_GRACE" "$other"
    elif podman_container_exists "$other"; then
        echo "Removing stopped $other_label..."
        podman rm "$other"
    fi
    unset -n other other_label
done

# run.sh takes the model name from the registry and starts it. The start is
# detached, so nothing is left to read a terminal: everything the engine prints
# goes to a start log instead. The container runs with --rm, so a start that
# dies takes the container with it, and this file is what is left to read.
START_LOG="$(start_log_dir)/start-$(date +%Y-%m-%d-%H-%M-%S).log"
prune_start_logs "$(dirname "$START_LOG")"
setsid nohup "$SCRIPT_DIR/run.sh" "$TARGET" </dev/null >"$START_LOG" 2>&1 &
START_PID=$!

echo "Starting ${TARGET}... waiting for it to answer (a cold start reads the model first, a few minutes)."
echo "Everything the engine prints: $START_LOG"
API_KEY="$(server_setting HALOGEN_API_KEY)"
PORT="$(server_setting PORT)"
deadline=$(( $(date +%s) + READY_TIMEOUT ))
while ! curl -sf -m 3 -H "Authorization: Bearer ${API_KEY:-none}" "http://127.0.0.1:${PORT}/v1/models" >/dev/null 2>&1; do
    # A start that has already given up is not a slow one. Its own last lines
    # name the reason, and reading them now beats waiting ten minutes for an
    # answer that cannot arrive.
    if ! podman_container_running "$container" && ! detached_alive "$START_PID"; then
        echo "Error: the start stopped before the model answered. Its last lines:" >&2
        tail -n 20 "$START_LOG" >&2
        exit 1
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
        echo "Error: ${TARGET} did not answer within $(( READY_TIMEOUT / 60 )) minutes." >&2
        echo "It is still coming up. Watch it: podman logs ${container}" >&2
        exit 1
    fi
    sleep 5
done

echo "Live: $label"
