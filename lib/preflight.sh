# shellcheck shell=bash

# preflight.sh — lightweight checks before starting/switching models.

min_free_mem_gib_for_model() {
    case "$1" in
        qwen) printf '16\n' ;;
        inkling) printf '8\n' ;;
        flint) printf '8\n' ;;
        *) printf '8\n' ;;
    esac
}

check_start_preflight() {
    local model="$1" free min
    if [ "${HFS_SKIP_PREFLIGHT:-0}" = "1" ]; then
        return 0
    fi
    min="$(min_free_mem_gib_for_model "$model")"
    free="$(host_memory_gib 2>/dev/null || true)"
    if [ -n "$free" ] && [ "$free" -lt "$min" ] 2>/dev/null; then
        echo "Error: not enough free host memory to start $model (${free} GiB free, need at least ${min} GiB)." >&2
        echo "Free memory and try again. Check: ./bin/status.sh" >&2
        return 1
    fi
    return 0
}
