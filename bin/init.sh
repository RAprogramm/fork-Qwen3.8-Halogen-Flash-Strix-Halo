#!/usr/bin/env bash
# init.sh — Check this machine for Halogen Flash and name the next step.
#
# For a first-time user: checks the tools, the settings file, the model, and
# the server, then names the one command to run next. The only file it may
# change is Claude Code's own settings, and only to point them at this
# server — everything else it just reports.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$SCRIPT_DIR/../lib/common.sh"

PORT="$(server_setting PORT)"

ready=1
echo "Halogen Flash setup check:"

for tool in podman curl python3; do
    if have "$tool"; then
        echo "OK: $tool is installed."
    else
        echo "Missing: $tool. Install it first (README.md lists the install command)."
        ready=0
    fi
done

if [ -f "$SCRIPT_DIR/../config.env" ]; then
    echo "OK: config.env is present."
else
    echo "No config.env yet. Run ./bin/setup.sh to create it: it asks a few questions and sets the server key."
    ready=0
fi

first_key="${MODEL_KEYS[0]}"
declare -n first_label="MODEL_LABEL_$first_key"
first_dir="$(model_dir "$first_key")"
model_missing=0
if [ -d "$first_dir" ]; then
    echo "OK: $first_label is installed in $first_dir."
else
    echo "No main model installed yet. Run ./bin/setup.sh to download weights, or use /halogen models to choose an installed model."
    model_missing=1
    ready=0
fi

server_up=0
running_model_key >/dev/null && server_up=1
if [ "$server_up" -eq 1 ]; then
    echo "OK: the server answers. Details: /halogen status"
else
    echo "The server is not running. Start it with: /halogen start"
fi

if [ "$server_up" -eq 1 ]; then
    # Pointing Claude Code at the server is part of setup, so init does it:
    # claude-config.sh adds only what is missing, keeps a backup, and says
    # so. With the server down it cannot learn the model name, so the hint
    # waits for a running server.
    "$SCRIPT_DIR/../scripts/claude-config.sh" || true
elif [ -z "${ANTHROPIC_BASE_URL:-}" ] && [ -n "$PORT" ]; then
    echo "To run Claude Code on this server: start it, then run ./scripts/claude-config.sh once — it writes the address and key into Claude Code's settings."
fi

# The plugin answers /halogen commands from its own copy of these scripts, and
# that copy is the snapshot the marketplace last served. When it predates the
# rule that leaves a repo prompt to the repo, a command added since then has no
# answer from the plugin, so the check names the update instead of leaving the
# gap to be found by accident.
if plugin_copy_answers_everything; then
    echo "The plugin's copy of these commands is older than this folder. Update it: claude plugin update $(plugin_gate_id)"
elif [ -n "$(plugin_gate_copy)" ]; then
    echo "OK: the plugin's copy of these commands is current."
fi

if [ -x "$SCRIPT_DIR/../scripts/integrations.sh" ]; then
    "$SCRIPT_DIR/../scripts/integrations.sh" --status || true
    echo "Integrations setup: ./scripts/integrations.sh --ask"
fi

if [ "$ready" -eq 1 ]; then
    echo "Everything is ready. /halogen status shows the server."
    echo "Models: /halogen models"
elif [ "$server_up" -eq 0 ] && have podman && have curl && have python3; then
    # Setup is incomplete and the tools are here: run ./bin/setup.sh detached.
    # It answers its own prompts with their defaults on EOF stdin.
    if setup_running; then
        echo "Setup is already running. Watch: /halogen status"
    else
        # The log lives at machine level, where a plugin update cannot reach it.
        setup_log="$(new_start_log setup)"
        setsid nohup "$SCRIPT_DIR/setup.sh" </dev/null >"$setup_log" 2>&1 &
        if [ "$model_missing" -eq 1 ]; then
            echo "Starting setup in the background (model download may be ~110 GiB)."
        else
            echo "Starting ./bin/setup.sh in the background: it writes config.env with default answers."
        fi
        echo "It keeps running after this answer. Watch: /halogen status"
        echo "Everything it prints: $setup_log"
        echo "When it is done, choose/start a model: /halogen models  then  /halogen use <model>"
    fi
else
    echo "Fix the lines above, then run /halogen init again."
fi
