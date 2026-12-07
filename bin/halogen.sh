#!/usr/bin/env bash
# halogen.sh — Single command dispatcher for Halogen Flash.
#
# Usage: ./bin/halogen.sh [command] [args...]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

cmd="${1:-status}"
shift || true

case "$cmd" in
    ""|status)
        if [ ! -f "$SCRIPT_DIR/../config.env" ] && [ ! -f "$HFS_CONFIG_FALLBACK" ]; then
            echo "Halogen Flash is not set up on this machine yet. Run ./bin/init.sh to check what is missing."
        else
            "$SCRIPT_DIR/status.sh"
        fi ;;
    start|run)
        target="$(preferred_start_model 2>/dev/null || true)"
        if [ -z "$target" ]; then
            echo "No last used model selected. Choose an installed model first."
            "$SCRIPT_DIR/models.sh"
        else
            "$SCRIPT_DIR/use.sh" "$target"
        fi ;;
    use)      "$SCRIPT_DIR/use.sh" "$@" ;;
    stop)     "$SCRIPT_DIR/stop.sh" ;;
    serve)    "$SCRIPT_DIR/npu.sh" serve ;;
    npu)      "$SCRIPT_DIR/npu.sh" "${@:-status}" ;;
    restart|reload)
        cur="$(running_model_key 2>/dev/null || true)"
        if [ -z "$cur" ]; then
            cur="$(preferred_start_model 2>/dev/null || true)"
        fi
        if [ -z "$cur" ]; then
            echo "No running or last used model to restart. Choose one:"
            "$SCRIPT_DIR/models.sh"
        else
            declare -n cur_label="MODEL_LABEL_$cur"
            restart_log="${HFS_RESTART_LOG:-$(new_start_log restart)}"
            setsid nohup "$SCRIPT_DIR/use.sh" "$cur" --force </dev/null >>"$restart_log" 2>&1 &
            echo "Restarting $cur_label so it picks up the new settings. The model answers again in a few minutes; ./bin/status.sh shows when it is back."
            echo "Everything the restart prints: $restart_log"
            unset -n cur_label
        fi ;;
    models)   "$SCRIPT_DIR/models.sh" "$@" ;;
    installed) "$SCRIPT_DIR/models.sh" installed "$@" ;;
    install)  "$SCRIPT_DIR/install.sh" "$@" ;;
    delete)   "$SCRIPT_DIR/delete.sh" "$@" ;;
    init)     "$SCRIPT_DIR/init.sh" ;;
    help)     "$SCRIPT_DIR/help.sh" ;;
    *)
        echo "Unknown command: $cmd"
        "$SCRIPT_DIR/help.sh"
        exit 1 ;;
esac
