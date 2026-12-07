#!/usr/bin/env bash
# integrations.sh — Detect Claude Code/OpenCode and offer Halogen integrations.
#
# Usage: ./scripts/integrations.sh [--ask|--auto|--status]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

MODE="${1:---ask}"

detect() {
    HAVE_CLAUDE=0; HAVE_OPENCODE=0
    have claude && HAVE_CLAUDE=1
    have opencode && HAVE_OPENCODE=1
}

status() {
    detect
    echo "Integrations:"
    if [ "$HAVE_CLAUDE" -eq 1 ]; then
        echo "  Claude Code: found ($(command -v claude))"
    else
        echo "  Claude Code: not found"
    fi
    if [ "$HAVE_OPENCODE" -eq 1 ]; then
        echo "  OpenCode:    found ($(command -v opencode))"
    else
        echo "  OpenCode:    not found"
    fi
    [ -f "$HOME/.config/opencode/commands/halogen.md" ] && echo "  OpenCode /halogen command: installed (global)" || echo "  OpenCode /halogen command: not installed globally"
    [ -f "$HOME/.claude/settings.json" ] && echo "  Claude settings: present" || echo "  Claude settings: not present"
}

write_repo_pointer() {
    local repo_root pointer
    repo_root="$(cd "$SCRIPT_DIR/.." && pwd)"
    pointer="$HOME/.config/halogen-flash/repo_root"
    mkdir -p "$(dirname "$pointer")"
    printf '%s\n' "$repo_root" > "$pointer"
    echo "Saved Halogen repo pointer: $pointer"
}

install_opencode_command() {
    local repo_root src dst
    repo_root="$(cd "$SCRIPT_DIR/.." && pwd)"
    src="$repo_root/.opencode/commands/halogen.md"
    dst="$HOME/.config/opencode/commands/halogen.md"
    mkdir -p "$(dirname "$dst")"
    ln -sfn "$src" "$dst"
    write_repo_pointer
    echo "Installed OpenCode command (symlink): $dst -> $src"
}

sync_opencode_config() {
    if [ -x "$SCRIPT_DIR/opencode-config.sh" ]; then
        if "$SCRIPT_DIR/opencode-config.sh" sync >/dev/null 2>&1; then
            echo "Synced OpenCode Halogen provider config."
        else
            echo "Warning: could not sync OpenCode Halogen provider config."
        fi
    fi
}

install_claude_plugin() {
    local repo_root
    repo_root="$(cd "$SCRIPT_DIR/.." && pwd)"
    if ! have claude; then
        echo "Claude Code CLI not found."
        return 0
    fi
    # Add local marketplace and install plugin. Non-fatal: user may manage plugins differently.
    local plugin_id
    plugin_id="$(plugin_gate_id 2>/dev/null || echo halogen@RAprogramm)"
    claude plugin marketplace add "$repo_root" >/dev/null 2>&1 || true
    claude plugin install "$plugin_id" >/dev/null 2>&1 || true
    echo "Requested Claude Code marketplace/plugin install ($plugin_id)."
}

configure_claude_server() {
    write_repo_pointer
    if [ -x "$SCRIPT_DIR/claude-config.sh" ]; then
        "$SCRIPT_DIR/claude-config.sh" || true
    fi
}

interactive() {
    detect
    echo ""
    echo "Integrations (optional):"
    [ "$HAVE_CLAUDE" -eq 1 ] && echo "  found: Claude Code ($(command -v claude))" || echo "  missing: Claude Code"
    [ "$HAVE_OPENCODE" -eq 1 ] && echo "  found: OpenCode ($(command -v opencode))" || echo "  missing: OpenCode"
    echo ""
    if [ "$HAVE_CLAUDE" -eq 0 ] && [ "$HAVE_OPENCODE" -eq 0 ]; then
        echo "No supported CLI detected. Install Claude Code or OpenCode, then run: ./scripts/integrations.sh --ask"
        return 0
    fi

    local -a opts=() keys=()
    if [ "$HAVE_CLAUDE" -eq 1 ]; then
        opts+=("Claude Code: configure server + add Halogen plugin/marketplace")
        keys+=("claude")
    fi
    if [ "$HAVE_OPENCODE" -eq 1 ]; then
        opts+=("OpenCode: install global /halogen command + sync Halogen provider/models")
        keys+=("opencode")
    fi

    echo "Select integrations (checkbox):"
    local i
    for i in "${!opts[@]}"; do
        printf '  [x] %d) %s\n' "$((i+1))" "${opts[$i]}"
    done
    echo ""
    echo "Enter numbers to keep (e.g. 1,2), 'all', or 'none'. Press Enter for all."
    local ans=""
    if [ -t 0 ]; then
        read -r -p "> " ans || true
    fi
    ans="${ans:-all}"
    ans="$(printf '%s' "$ans" | tr '[:upper:]' '[:lower:]' | tr -cd '0-9,allnone ')"
    local want_claude=0 want_opencode=0
    if [ "$ans" = "none" ] || [ "$ans" = "0" ]; then
        :
    elif [ "$ans" = "all" ] || [ -z "$ans" ]; then
        want_claude=$HAVE_CLAUDE
        want_opencode=$HAVE_OPENCODE
    else
        [[ "$ans" == *1* ]] && [ "${keys[0]-}" = "claude" ] && want_claude=1
        [[ "$ans" == *1* ]] && [ "${keys[0]-}" = "opencode" ] && want_opencode=1
        [[ "$ans" == *2* ]] && [ "${keys[1]-}" = "opencode" ] && want_opencode=1
        [[ "$ans" == *2* ]] && [ "${keys[1]-}" = "claude" ] && want_claude=1
    fi

    if [ "$want_claude" -eq 1 ]; then
        configure_claude_server
        install_claude_plugin
    fi
    if [ "$want_opencode" -eq 1 ]; then
        install_opencode_command
        sync_opencode_config
    fi
    echo "Integrations done."
}

case "$MODE" in
    --status) status ;;
    --ask) interactive ;;
    --auto)
        detect
        [ "$HAVE_CLAUDE" -eq 1 ] && configure_claude_server && install_claude_plugin
        [ "$HAVE_OPENCODE" -eq 1 ] && install_opencode_command && sync_opencode_config
        ;;
    *) echo "Usage: ./scripts/integrations.sh [--ask|--auto|--status]" >&2; exit 1 ;;
esac
