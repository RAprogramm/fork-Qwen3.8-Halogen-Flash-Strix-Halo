#!/usr/bin/env bash
# hfs-gate.sh — Answer "/halogen" commands before the model sees them.
#
# Registered as a UserPromptSubmit hook in .claude/settings.json, and again by
# the plugin's hooks file wherever the plugin is installed; which copy answers
# is decided below. Claude Code sends the submitted prompt to this script as
# JSON. A matching prompt runs the
# matching script here and its output is shown to the user without a model
# request, so the commands also work while the server is stopped or swapping.
# Any other prompt exits 0 and reaches the model untouched.
set -uo pipefail

# When installed as a plugin, the scripts run from the plugin's own copy;
# HALOGEN_REPO_DIR (written by ./scripts/claude-config.sh) points at the real repo.
ROOT="${HALOGEN_REPO_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"

input=$(cat)
prompt=$(printf '%s' "$input" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("prompt",""))' 2>/dev/null)
prompt="${prompt#"${prompt%%[![:space:]]*}"}"
prompt="${prompt%"${prompt##*[![:space:]]}"}"
# An ordinary prompt leaves first, before anything is decided about copies: the
# common prompt should cost one read of a small line, not a settings lookup.
case "$prompt" in
    /halogen|/halogen[[:space:]]*) cmd="${prompt#/halogen}" ;;
    /halogen:*)                  cmd="${prompt#/halogen:}" ;;
    *) exit 0 ;;
esac
cmd="${cmd#"${cmd%%[![:space:]]*}"}"

# Only /halogen prompts need the repo scripts. If the recorded folder is missing,
# block only the /halogen command — not an ordinary chat prompt.
if [ ! -f "$ROOT/lib/common.sh" ]; then
    printf '%s' "The recorded Halogen Flash folder is missing: $ROOT. Run /halogen init from the repo folder." | python3 -c 'import json,sys; msg=sys.stdin.read().strip() or "(no output)"; print(json.dumps({"decision":"block","reason":msg,"suppressOriginalPrompt":True}))'
    exit 0
fi
# shellcheck source=../../lib/common.sh
. "$ROOT/lib/common.sh"

# One prompt reaches two copies of this script: the repo registers it in
# .claude/settings.json, and an installed plugin registers a snapshot of its
# own. Answering twice is wrong — a restart would take the model down twice —
# so one copy always leaves the prompt to the other. The marker line tells a
# copy how to leave.
# gate-defers-inside-repo
#
# The plugin copy leaves the prompt when it was sent from the repo folder and
# the repo registers this script: the repo holds the code as it stands now,
# while the plugin holds what the marketplace last served.
if [ -n "${CLAUDE_PLUGIN_ROOT:-}" ]; then
    cwd="$(printf '%s' "$input" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("cwd",""))' 2>/dev/null)"
    case "$cwd/" in
        "$ROOT/"*)
            if grep -q 'hfs-gate.sh' "$ROOT/.claude/settings.json" 2>/dev/null; then
                exit 0
            fi
            ;;
    esac
fi

# The repo copy leaves the prompt to an enabled plugin only while that plugin's
# copy predates the marker and answers everything itself. Once the plugin
# carries the marker it leaves repo prompts here, and this copy answers with
# the newest code.
if [ -z "${CLAUDE_PLUGIN_ROOT:-}" ] && plugin_copy_answers_everything; then
    exit 0
fi

# Word splitting when a command takes arguments is deliberate: "use qwen
# --force" must become three arguments. Globbing stays off so a stray "*"
# reaches the scripts as itself and meets the registry, not the filesystem.
set -f

case "$cmd" in
    ""|status)
        if [ ! -f "$ROOT/config.env" ] && [ ! -f "$HFS_CONFIG_FALLBACK" ]; then
            out="Halogen Flash is not set up on this machine yet. Run /halogen init to check what is missing."
        else
            out=$("$ROOT/bin/status.sh" 2>&1)
        fi ;;
    start|run)
        target="$(preferred_start_model 2>/dev/null || true)"
        if [ -z "$target" ]; then
            out="No last used model selected. Choose an installed model first.
$("$ROOT/bin/models.sh" 2>&1)"
        else
            out=$("$ROOT/bin/use.sh" "$target" 2>&1)
        fi ;;
    use|use[[:space:]]*)
                set -- $cmd; shift; out=$("$ROOT/bin/use.sh" "$@" 2>&1) ;;
    stop)       out=$("$ROOT/bin/stop.sh" 2>&1) ;;
    serve)      out=$("$ROOT/bin/npu.sh" serve 2>&1) ;;
    npu|npu[[:space:]]*)
                set -- $cmd; shift; out=$("$ROOT/bin/npu.sh" "${@:-status}" 2>&1) ;;
    restart|reload)
        cur="$(running_model_key 2>/dev/null || true)"
        if [ -z "$cur" ]; then
            cur="$(preferred_start_model 2>/dev/null || true)"
        fi
        if [ -z "$cur" ]; then
            out="No running or last used model to restart. Choose one:
$("$ROOT/bin/models.sh" 2>&1)"
        else
            declare -n cur_label="MODEL_LABEL_$cur"
            # Detached on purpose: the restart outlives this chat, because the
            # model answering here goes down with it and returns minutes later.
            restart_log="${HFS_RESTART_LOG:-$(new_start_log restart)}"
            setsid nohup "$ROOT/bin/use.sh" "$cur" --force </dev/null >>"$restart_log" 2>&1 &
            out="Restarting $cur_label so it picks up the new settings. The model answers again in a few minutes; /halogen status shows when it is back.
Everything the restart prints: $restart_log"
            unset -n cur_label
        fi
        ;;
    models|models[[:space:]]*)
                set -- $cmd; shift; out=$("$ROOT/bin/models.sh" "$@" 2>&1) ;;
    installed|installed[[:space:]]*)
                set -- $cmd; shift; out=$("$ROOT/bin/models.sh" installed "$@" 2>&1) ;;
    init)       out=$("$ROOT/bin/init.sh" 2>&1) ;;
    install|install[[:space:]]*)
                set -- $cmd; shift; out=$("$ROOT/bin/install.sh" "$@" 2>&1) ;;
    delete|delete[[:space:]]*)
                set -- $cmd; shift; out=$("$ROOT/bin/delete.sh" "$@" 2>&1) ;;
    help)       out=$("$ROOT/bin/help.sh" 2>&1) ;;
    *) out="Unknown command: $cmd
$("$ROOT/bin/help.sh" 2>&1)" ;;
esac
printf '%s' "$out" | python3 -c 'import json,sys; msg=sys.stdin.read().strip() or "(no output)"; print(json.dumps({"decision":"block","reason":msg,"suppressOriginalPrompt":True}))'
