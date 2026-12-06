# shellcheck shell=bash

# logs.sh — where a start records itself: machine-level log files,
# pruned to the newest ten, and the liveness check a detached start
# is judged by.

# HFS_LOG_DIR — where the engine's start logs live. Machine level, like the
# config fallback: a plugin update replaces the script folder, and the log that
# explains a failed start has to outlive it.
HFS_LOG_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/halogen-flash/logs"

# start_log_dir — the folder a start writes its log to, created on the way. When
# the state folder cannot be written, the temporary folder takes the log: a start
# with nowhere to record itself is worse than a log in an unusual place.
# Start logs can carry the full API key, so the folder and any new files are
# kept owner-only (0700 / 0600): no other local user can read them.

# start_log_dir — the folder a start writes its log to, created on the way. When
# the state folder cannot be written, the temporary folder takes the log: a start
# with nowhere to record itself is worse than a log in an unusual place.
# Start logs can carry the full API key, so the folder and any new files are
# kept owner-only (0700 / 0600): no other local user can read them.
start_log_dir() {
    local old_umask
    old_umask="$(umask)"
    if mkdir -p "$HFS_LOG_DIR" 2>/dev/null; then
        chmod 700 "$HFS_LOG_DIR" 2>/dev/null || true
        umask 077
        printf '%s' "$HFS_LOG_DIR"
        umask "$old_umask"
        return 0
    fi
    umask "$old_umask"
    printf '%s' "${TMPDIR:-/tmp}"
}

# prune_start_logs — keep the newest ten start logs. One that failed is worth
# reading, a hundred are noise, and nothing else clears this folder. The names
# carry their own timestamp, so sorting the names sorts the time.

# prune_start_logs — keep the newest ten start logs. One that failed is worth
# reading, a hundred are noise, and nothing else clears this folder. The names
# carry their own timestamp, so sorting the names sorts the time.
prune_start_logs() {
    local dir="$1" keep=10 n=0
    local -a logs=()
    [ -d "$dir" ] || return 0
    shopt -s nullglob
    logs=("$dir"/run-*.log "$dir"/serve-*.log "$dir"/start-*.log \
        "$dir"/restart-*.log "$dir"/setup-*.log)
    shopt -u nullglob
    n=$(( ${#logs[@]} - keep ))
    (( n > 0 )) || return 0
    printf '%s\n' "${logs[@]}" | sort | head -n "$n" | while IFS= read -r f; do
        rm -f "$f"
    done
    return 0
}

# new_start_log <prefix> — the file a start records itself in: machine level,
# named with its moment, and the old ones pruned so the newest ten stay.
# Prints the path.

# new_start_log <prefix> — the file a start records itself in: machine level,
# named with its moment, and the old ones pruned so the newest ten stay.
# Prints the path.
new_start_log() {
    local file
    file="$(start_log_dir)/$1-$(date +%Y-%m-%d-%H-%M-%S).log"
    prune_start_logs "$(dirname "$file")"
    printf '%s' "$file"
}

# plugin_gate_record — one enabled Halogen Flash plugin as "<id>\t<gate>", its
# id and the gate script its copy holds. Empty and non-zero when no plugin is
# installed or none is enabled. Claude Code's own two records answer this, read
# as data and never executed. A plugin copy is the snapshot the marketplace last
# served, so it can be older than these scripts; every caller that has to know
# which copy answers reads it through here.

# detached_alive <pid> — a start this script left behind still runs. A process
# that has exited but was never reaped answers a plain kill -0 as a zombie, so
# the state is read too: a dead start has to look dead, or a caller waits
# minutes for a model that is never coming.
detached_alive() {
    kill -0 "$1" 2>/dev/null || return 1
    case "$(ps -o state= -p "$1" 2>/dev/null)" in
        Z*) return 1 ;;
        *)  return 0 ;;
    esac
}

# ── NPU sidecar ──────────────────────────────────────────────────────────────
# The small models that run on the Ryzen AI NPU beside the big one, behind the
# same port. config.env names them; the driver has to have published the
# device first, which needs the IOMMU on. Without the device the server would
# refuse to start at all, so every caller treats "no device" as "no sidecar"
# and the big model keeps serving.

# npu_device — the device node the container gets, empty when there is none.
# HALOGEN_NPU_DEVICE overrides the path: a test seam, and the way to a second
# node on a host that has one.
