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

print_npu_models_table() {
    local filter="${1:-all}" dir configured loaded_list
    dir="$(npu_dir)"
    configured="$(npu_models 2>/dev/null || true)"
    loaded_list="$(served_sidecars 2>/dev/null || true)"

    local -a names=()
    local name
    if [ -n "$configured" ]; then
        IFS=',' read -r -a _cfg <<<"$configured"
        for name in "${_cfg[@]}"; do
            name="${name//[[:space:]]/}"
            [ -n "$name" ] && names+=("$name")
        done
    fi
    if [ -d "$dir" ]; then
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            local seen=0 n
            for n in "${names[@]-}"; do [ "$n" = "$name" ] && seen=1 && break; done
            [ "$seen" -eq 0 ] && names+=("$name")
        done < <(find "$dir" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; 2>/dev/null | sort)
    fi

    [ "${#names[@]}" -gt 0 ] || return 0

    echo ""
    echo "NPU sidecar models:"
    printf '%-28s %-10s %-8s %-11s %-8s %s\n' "MODEL" "INSTALLED" "LOADED" "CONFIGURED" "SIZE" "PATH"
    for name in "${names[@]-}"; do
        [ -n "$name" ] || continue
        local installed="no" loaded="no" is_cfg="no" size="-" path="$dir/$name"
        if [ -d "$path" ] && [ -n "$(ls -A "$path" 2>/dev/null)" ]; then
            installed="yes"
            size="$(du -sh "$path" 2>/dev/null | cut -f1 || true)"
            [ -n "$size" ] || size="-"
        fi
        if printf '%s\n' "$loaded_list" | grep -qx "$name" 2>/dev/null; then
            loaded="yes"
        fi
        if printf '%s' ",$configured," | grep -q ",$name," 2>/dev/null; then
            is_cfg="yes"
        fi
        case "$filter" in
            installed) [ "$installed" = "yes" ] || continue ;;
            available|not-installed) [ "$installed" = "no" ] || continue ;;
            running) [ "$loaded" = "yes" ] || continue ;;
        esac
        printf '%-28s %-10s %-8s %-11s %-8s %s\n' "$name" "$installed" "$loaded" "$is_cfg" "$size" "${path/#$HOME/~}"
    done
}
