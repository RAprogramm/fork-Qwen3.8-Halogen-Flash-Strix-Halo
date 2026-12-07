# shellcheck shell=bash

# model_ui.sh — model selection display helpers: installed/running state,
# last-used marker, and a stable table for CLI and Claude Code.

model_installed() {
    local dir
    dir="$(model_dir "$1")"
    [ -d "$dir" ] && [ -n "$(ls -A "$dir" 2>/dev/null)" ]
}

model_size_human() {
    local size
    if model_installed "$1"; then
        size="$(du -sh "$(model_dir "$1")" 2>/dev/null | cut -f1 || true)"
        printf '%s' "${size:--}"
    else
        printf '%s' "-"
    fi
}

preferred_start_model() {
    local last running
    last="$(last_used_model 2>/dev/null || true)"
    if [ -n "$last" ] && model_installed "$last"; then
        printf '%s' "$last"
        return 0
    fi
    running="$(running_model_key 2>/dev/null || true)"
    if [ -n "$running" ]; then
        printf '%s' "$running"
        return 0
    fi
    return 1
}

print_models_table() {
    local filter="${1:-all}" current last key
    case "$filter" in
        all|installed|available|not-installed|running|"") ;;
        *) echo "Unknown filter: $filter (use: all, installed, available, running)" >&2; return 1 ;;
    esac
    current="$(running_model_key 2>/dev/null || true)"
    last="$(last_used_model 2>/dev/null || true)"
    printf '%-10s %-10s %-9s %-10s %-8s %s\n' "MODEL" "INSTALLED" "RUNNING" "LAST_USED" "SIZE" "NOTES"
    for key in "${MODEL_KEYS[@]}"; do
        local -n label="MODEL_LABEL_$key"
        local -n image="MODEL_IMAGE_$key"
        local dir installed running lastmark size notes shown
        dir="$(model_dir "$key")"
        installed="no"
        running="no"
        lastmark="no"
        size="-"
        if model_installed "$key"; then
            installed="yes"
            size="$(model_size_human "$key")"
        fi
        if [ -n "$current" ] && [ "$key" = "$current" ]; then
            running="yes"
        fi
        if [ -n "$last" ] && [ "$key" = "$last" ]; then
            lastmark="yes"
        fi
        case "$filter" in
            installed) [ "$installed" = "yes" ] || { unset -n label image; continue; } ;;
            available|not-installed) [ "$installed" = "no" ] || { unset -n label image; continue; } ;;
            running) [ "$running" = "yes" ] || { unset -n label image; continue; } ;;
        esac
        shown="${dir/#$HOME/~}"
        notes="$label"
        if [ -n "$image" ]; then
            notes="$notes · image=$image"
        else
            notes="$notes · image=config"
        fi
        if [ "$installed" = "no" ]; then
            notes="$notes · path=$shown"
        fi
        printf '%-10s %-10s %-9s %-10s %-8s %s\n' "$key" "$installed" "$running" "$lastmark" "$size" "$notes"
        unset -n label image
    done
}
