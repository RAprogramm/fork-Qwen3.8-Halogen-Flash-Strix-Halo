# shellcheck shell=bash

# state.sh — small machine-level state (last used model and similar
# selections). Kept separate from config.env so it never mixes with server
# settings and never goes through the strict config.env key whitelist.

HFS_STATE_FILE="$HOME/.config/halogen-flash/state.env"

state_setting() {
    local key="$1" default="${2:-}" v=""
    [ -f "$HFS_STATE_FILE" ] || { printf '%s' "$default"; return 0; }
    v=$(grep -m1 "^${key}=" "$HFS_STATE_FILE" | cut -d= -f2- || true)
    printf '%s' "${v:-$default}"
}

write_state_setting() {
    local key="$1" value="$2" dir tmp
    case "$key" in
        LAST_MODEL) ;;
        *) echo "write_state_setting: unknown key: $key" >&2; return 1 ;;
    esac
    if [[ ! "$value" =~ ^[A-Za-z0-9._-]+$ ]]; then
        echo "write_state_setting: invalid value for $key" >&2
        return 1
    fi
    dir="$(dirname "$HFS_STATE_FILE")"
    mkdir -p "$dir"
    chmod 700 "$dir" 2>/dev/null || true
    tmp="$(mktemp "$dir/.state.env.tmp.XXXXXX")"
    if [ -f "$HFS_STATE_FILE" ]; then
        local replaced=0 line
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in
                "$key="*) printf '%s=%s\n' "$key" "$value"; replaced=1 ;;
                '') ;;
                *) printf '%s\n' "$line" ;;
            esac
        done < "$HFS_STATE_FILE" > "$tmp"
        if [ "$replaced" -eq 0 ]; then
            printf '%s=%s\n' "$key" "$value" >> "$tmp"
        fi
    else
        printf '%s=%s\n' "$key" "$value" > "$tmp"
    fi
    chmod 600 "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$HFS_STATE_FILE"
}

last_used_model() {
    local m
    m="$(state_setting LAST_MODEL)"
    if [ -n "$m" ] && is_model_key "$m"; then
        printf '%s' "$m"
    fi
}

set_last_used_model() {
    local m="$1"
    is_model_key "$m" || return 1
    write_state_setting LAST_MODEL "$m"
}
