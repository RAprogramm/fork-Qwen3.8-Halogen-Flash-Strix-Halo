# shellcheck shell=bash

# update_check.sh — quick, offline-safe update hints for images and weights.

model_image_ref() {
    local model="$1" ref
    declare -n image="MODEL_IMAGE_$model"
    ref="$image"
    if [ -z "$ref" ]; then
        ref="$(server_setting HALOGEN_IMAGE)"
    fi
    if [ -n "$ref" ]; then
        printf '%s' "$ref"
    fi
    unset -n image
}

print_image_update_hint() {
    local model="$1" ref local_v upstream_v
    ref="$(model_image_ref "$model")"
    [ -n "$ref" ] || return 0
    local_v="$(image_version_local "$ref" 2>/dev/null || true)"
    upstream_v="$(image_version_upstream "$ref" 2>/dev/null || true)"
    if [ -n "$local_v" ] && [ -n "$upstream_v" ] && [ "$local_v" != "$upstream_v" ]; then
        echo "Update available: image $ref (local v$local_v, upstream v$upstream_v). Run: ./bin/refresh.sh"
    fi
}

print_weights_update_hint() {
    local model="$1" fresh
    [ "$model" = "qwen" ] || return 0
    fresh="$(weights_fresh 2>/dev/null || true)"
    if [ "$fresh" = "changed" ]; then
        echo "Update available: qwen weights changed upstream. Run: ./bin/refresh.sh --verify"
    fi
}

print_start_update_hints() {
    local model="$1"
    [ "${HFS_SKIP_UPDATE_CHECK:-0}" = "1" ] && return 0
    print_image_update_hint "$model" || true
    print_weights_update_hint "$model" || true
}
