# shellcheck shell=bash

# claude.sh — the installed Halogen Flash plugin's copy of these
# scripts: which copy answers a /halogen prompt is decided here.

# plugin_gate_record — one enabled Halogen Flash plugin as "<id>\t<gate>", its
# id and the gate script its copy holds. Empty and non-zero when no plugin is
# installed or none is enabled. Claude Code's own two records answer this, read
# as data and never executed. A plugin copy is the snapshot the marketplace last
# served, so it can be older than these scripts; every caller that has to know
# which copy answers reads it through here.
plugin_gate_record() {
    python3 - "$HOME/.claude/settings.json" "$HOME/.claude/plugins/installed_plugins.json" <<'PY'
import json, os, sys
def load(path):
    try:
        with open(path) as handle:
            return json.load(handle)
    except Exception:
        sys.exit(1)
enabled = load(sys.argv[1]).get("enabledPlugins") or {}
installed = load(sys.argv[2]).get("plugins") or {}
for name, entries in installed.items():
    if not name.startswith("halogen@") or not enabled.get(name):
        continue
    for entry in entries or []:
        gate = os.path.join(entry.get("installPath", ""), ".claude", "hooks", "hfs-gate.sh")
        if os.access(gate, os.X_OK):
            print(f"{name}\t{gate}")
            sys.exit(0)
sys.exit(1)
PY
}

# plugin_gate_copy — the gate script of that copy, on its own.

# plugin_gate_copy — the gate script of that copy, on its own.
plugin_gate_copy() {
    plugin_gate_record | cut -f2
}

# plugin_gate_id — the plugin's own name, the way "claude plugin update" takes
# it, on its own.

# plugin_gate_id — the plugin's own name, the way "claude plugin update" takes
# it, on its own.
plugin_gate_id() {
    plugin_gate_record | cut -f1
}

# plugin_copy_answers_everything — an enabled plugin's copy of the gate is here and predates
# the rule that leaves a repo prompt to the repo, so it answers every prompt it
# is given. The marker line is how a copy says it knows that rule.

# plugin_copy_answers_everything — an enabled plugin's copy of the gate is here and predates
# the rule that leaves a repo prompt to the repo, so it answers every prompt it
# is given. The marker line is how a copy says it knows that rule.
plugin_copy_answers_everything() {
    local copy
    copy="$(plugin_gate_copy)" || return 1
    [ -n "$copy" ] || return 1
    ! grep -q 'gate-defers-inside-repo' "$copy"
}

# HFS_SEARCH_MIN_VERSION — the first Halogen Flash release that answers
# searches at all (its release notes call it "opt-in web search"). Older
# releases don't know the feature, so search.sh stays quiet about it there.
